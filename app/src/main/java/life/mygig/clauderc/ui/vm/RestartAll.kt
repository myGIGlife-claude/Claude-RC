package life.mygig.clauderc.ui.vm

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import life.mygig.clauderc.api.ApiException
import life.mygig.clauderc.api.LauncherApi
import life.mygig.clauderc.api.RestartAllStatus
import life.mygig.clauderc.api.SAVE_RESTART_MIN_SCRIPT_API

/** "Save and restart": the server messages every Code chat, waits and restarts them; this only starts it and shows how far it is. */
class RestartAllController(private val api: LauncherApi, private val tools: VmTools, private val scriptApi: () -> Int) {
    private val _status = MutableStateFlow<RestartAllStatus?>(null)
    /** The job to show; null when there is none or its result was dismissed. */
    val status = _status.asStateFlow()
    private var dismissed = 0L

    fun supported(): Boolean = scriptApi() >= SAVE_RESTART_MIN_SCRIPT_API

    fun start() = tools.action("Telling the chats…") { show(api.restartAllStart()) }

    /** Quiet: this runs on a timer, so a failed read just keeps the old state. */
    fun refresh() {
        if (!supported()) return
        tools.scope.launch { try { show(api.restartAllStatus()) } catch (_: ApiException) {} }
    }

    fun dismiss() {
        dismissed = _status.value?.started ?: return
        _status.value = null
    }

    fun clearServerState() {
        _status.value = null
        dismissed = 0L
    }

    private fun show(s: RestartAllStatus) {
        // A result from an earlier day is old news.
        val fresh = s.running || System.currentTimeMillis() / 1000 - s.started < 6 * 3600
        _status.value = s.takeIf { it.sessions.isNotEmpty() && it.started != dismissed && fresh }
    }
}
