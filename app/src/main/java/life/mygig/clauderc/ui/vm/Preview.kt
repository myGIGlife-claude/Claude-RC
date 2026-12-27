package life.mygig.clauderc.ui.vm

import java.io.Closeable
import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import life.mygig.clauderc.api.ApiException
import life.mygig.clauderc.api.Codes
import life.mygig.clauderc.api.PreviewGroups
import life.mygig.clauderc.api.PreviewPort
import life.mygig.clauderc.api.TOOLS_MIN_SCRIPT_API
import life.mygig.clauderc.api.groupPreviewPorts
import life.mygig.clauderc.ssh.PreviewTunnel
import life.mygig.clauderc.ssh.SshFailure
import life.mygig.clauderc.ui.friendly

/** What the preview screen shows. None of these may print the tunnel's address (it holds the token). */
sealed interface PreviewState {
    data object Closed : PreviewState

    /** Picking a dev server; [groups] is null until the first answer. */
    data class Ports(val project: String, val groups: PreviewGroups? = null, val loading: Boolean = false, val error: String? = null) : PreviewState

    /** One dev server was picked. */
    sealed interface OnPort : PreviewState {
        val project: String
        val port: Int
    }
    data class Opening(override val project: String, override val port: Int) : OnPort
    data class Page(override val project: String, override val port: Int, val tunnel: PreviewTunnel) : OnPort
    data class Paused(override val project: String, override val port: Int) : OnPort
    data class Failed(override val project: String, override val port: Int, val message: String) : OnPort
}

/**
 * Web preview (docs/tools-design.md): lists the dev servers and owns the open tunnel and its page. Every way out goes
 * through [move], which closes the page (the WebView) first and the tunnel after it: once the tunnel's port is free
 * another app could take it, and the page would hand it the token.
 *
 * Call it on the main thread, except that [openTunnel] runs on [io] and its result is handed over there too: a result
 * that had to travel back to a cancelled scope would be dropped with its tunnel still open.
 */
class PreviewController(
    private val scope: CoroutineScope,
    private val scriptApi: () -> Int,
    private val listPorts: suspend () -> List<PreviewPort>,
    private val io: CoroutineContext = Dispatchers.IO,
    private val keepMs: Long = 5 * 60_000L,
    private val openTunnel: suspend (Int) -> PreviewTunnel,
) {
    private val _state = MutableStateFlow<PreviewState>(PreviewState.Closed)
    val state = _state.asStateFlow()

    private val lock = Any()
    private var turn = 0                       // guarded by lock: an answer to an earlier turn is stale
    private var tunnel: PreviewTunnel? = null  // guarded by lock
    private var page: Closeable? = null        // main thread only
    private var background: Job? = null

    /** False on servers older than preview-ports (and until the server's status is in): the entries stay hidden. */
    fun supported(): Boolean = scriptApi() >= TOOLS_MIN_SCRIPT_API

    /** Shows the dev servers of [project]; with exactly one there, opens it straight away (unless [pick]). */
    fun show(project: String, pick: Boolean = false) {
        if (!supported()) return
        val known = (_state.value as? PreviewState.Ports)?.takeIf { it.project == project }?.groups
        val mine = move(PreviewState.Ports(project, known, loading = true))
        scope.launch {
            val groups = try {
                groupPreviewPorts(listPorts(), project)
            } catch (e: ApiException) {
                arrive(mine, PreviewState.Ports(project, known, error = friendly(e).first))
                return@launch
            }
            val only = groups.own.singleOrNull()
            if (!arrive(mine, PreviewState.Ports(project, groups))) return@launch
            if (only != null && !pick) open(project, only.port)
        }
    }

    fun open(project: String, port: Int) {
        val mine = move(PreviewState.Opening(project, port))
        scope.launch(io) {
            val opened = try {
                openTunnel(port)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                arrive(mine, PreviewState.Failed(project, port, previewFailure(e)))
                return@launch
            }
            // The user left, or switched servers, while it was connecting.
            if (!arrive(mine, PreviewState.Page(project, port, opened), opened)) opened.close()
        }
    }

    /** A new tunnel (and page) to the same dev server, after [PreviewState.Paused] or [PreviewState.Failed]. */
    fun reconnect() { (_state.value as? PreviewState.OnPort)?.let { open(it.project, it.port) } }

    /**
     * The page showing [of]: the one that is there (the screen was rebuilt: rotation, fold), else a new one from [make].
     * Null when [of] is no longer the open tunnel.
     */
    fun page(of: PreviewTunnel, make: () -> Closeable): Closeable? {
        if (synchronized(lock) { tunnel } !== of) return null
        return page ?: make().also { page = it }
    }

    /** The page can't go on (its process died, or there is no WebView). */
    fun fail(message: String) { onPort()?.let { move(PreviewState.Failed(it.project, it.port, message)) } }

    /** Ends the connection but remembers what was open, for "Preview paused" with its reconnect button. */
    fun pause() { onPort()?.let { move(PreviewState.Paused(it.project, it.port)) } }

    /** In the background the preview stays for [keepMs], then pauses. */
    fun setForeground(on: Boolean) {
        background?.cancel()
        background = if (on) null else scope.launch { delay(keepMs); pause() }
    }

    fun close() { move(PreviewState.Closed) }

    /** Another server: nothing of the old one stays open. */
    fun clearServerState() = close()

    /** The dev server being opened or shown. */
    private fun onPort(): PreviewState.OnPort? = when (val s = _state.value) {
        is PreviewState.Opening, is PreviewState.Page -> s as PreviewState.OnPort
        is PreviewState.Paused, is PreviewState.Failed, is PreviewState.Ports, PreviewState.Closed -> null
    }

    /** Starts a new turn showing [next] and closes what the last one had open. */
    private fun move(next: PreviewState): Int {
        val oldPage = page
        page = null
        val (mine, oldTunnel) = synchronized(lock) {
            val old = tunnel
            tunnel = null
            _state.value = next
            ++turn to old
        }
        try { oldPage?.close() } finally { oldTunnel?.close() }
        return mine
    }

    /** Shows the result of turn [mine]; false when something else was started, or closed, since. */
    private fun arrive(mine: Int, next: PreviewState, opened: PreviewTunnel? = null): Boolean = synchronized(lock) {
        if (mine != turn) return@synchronized false
        tunnel = opened
        _state.value = next
        true
    }
}

/** Why the tunnel didn't open, in the app's usual words. */
internal fun previewFailure(e: Exception): String {
    val code = when ((e as? SshFailure)?.kind) {
        SshFailure.Kind.HOST_KEY_CHANGED -> Codes.HOST_KEY_CHANGED
        SshFailure.Kind.AUTH_FAILED -> Codes.AUTH_FAILED
        SshFailure.Kind.TIMEOUT -> Codes.TIMEOUT
        SshFailure.Kind.NOT_CONFIGURED -> Codes.NOT_CONFIGURED
        SshFailure.Kind.NETWORK -> Codes.NETWORK
        null -> return "Couldn't open the preview (${e.javaClass.simpleName})."
    }
    return friendly(ApiException(code, e.message ?: "Connection failed")).first
}
