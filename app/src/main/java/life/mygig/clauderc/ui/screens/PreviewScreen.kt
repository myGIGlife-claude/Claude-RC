package life.mygig.clauderc.ui.screens

import android.annotation.SuppressLint
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.MutableContextWrapper
import android.graphics.Bitmap
import android.net.Uri
import android.net.http.SslError
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.GeolocationPermissions
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.ServiceWorkerController
import android.webkit.SslErrorHandler
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.lifecycle.compose.LifecycleStartEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import java.io.ByteArrayInputStream
import java.io.Closeable
import kotlinx.coroutines.delay
import life.mygig.clauderc.api.PreviewAddress
import life.mygig.clauderc.api.PreviewGroups
import life.mygig.clauderc.api.PreviewPort
import life.mygig.clauderc.ssh.PreviewTunnel
import life.mygig.clauderc.ui.MainViewModel
import life.mygig.clauderc.ui.components.CalmDivider
import life.mygig.clauderc.ui.components.CalmGroup
import life.mygig.clauderc.ui.components.RowChevron
import life.mygig.clauderc.ui.components.SectionLabel
import life.mygig.clauderc.ui.vm.PreviewState

/** Web preview: pick a dev server running in a project, then see its page (docs/tools-design.md). Shows nothing while closed. */
@Composable
fun PreviewScreen(vm: MainViewModel) {
    val state by vm.preview.state.collectAsStateWithLifecycle()
    if (state == PreviewState.Closed) return
    val context = LocalContext.current
    val activity = LocalActivity.current
    // Rotating or folding rebuilds this screen and keeps the page. Anything else that takes the screen away while a
    // page is open (the lock screen) ends the connection.
    DisposableEffect(activity) {
        onDispose { if (activity?.isChangingConfigurations != true) vm.preview.pause() }
    }
    val tunnel = (state as? PreviewState.Page)?.tunnel
    var page by remember(tunnel) { mutableStateOf<PreviewPage?>(null) }
    LaunchedEffect(tunnel) {
        if (tunnel == null) return@LaunchedEffect
        try {
            page = vm.preview.page(tunnel) { PreviewPage(context, tunnel) { vm.preview.fail("The page crashed.") } } as? PreviewPage
        } catch (e: Exception) {   // WebView is being updated, or is switched off
            vm.preview.fail("Android System WebView isn't available. Check it in the Play Store, then try again.")
        }
    }
    Dialog(
        // System back: first back in the page, then out.
        onDismissRequest = { if (page?.back() != true) vm.preview.close() },
        properties = DialogProperties(dismissOnClickOutside = false, usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        DialogKeyboardFix()
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
                PreviewBar(vm, state, page)
                when (val s = state) {
                    PreviewState.Closed -> {}
                    is PreviewState.Ports -> PortPicker(vm, s)
                    is PreviewState.Opening -> PreviewNote("Connecting to localhost:${s.port}…", busy = true)
                    is PreviewState.Page -> page?.let { PageBody(vm, s, it) }
                    is PreviewState.Paused -> PreviewNote(
                        "Preview paused", "The connection was closed while you were away.",
                        action = "Reconnect", onAction = { vm.preview.reconnect() }, onOther = { vm.preview.show(s.project, pick = true) },
                    )
                    is PreviewState.Failed -> PreviewNote(
                        "Couldn't show the preview", s.message,
                        action = "Try again", onAction = { vm.preview.reconnect() }, onOther = { vm.preview.show(s.project, pick = true) },
                    )
                }
            }
        }
    }
}

/** Close, back, the page's address (never the real one: it holds the token) and reload. */
@Composable
private fun PreviewBar(vm: MainViewModel, state: PreviewState, page: PreviewPage?) {
    Row(
        Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainer).padding(horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        IconButton(onClick = { vm.preview.close() }) { Icon(Icons.Filled.Close, contentDescription = "Close preview") }
        if (page != null) {
            IconButton(onClick = { page.back() }, enabled = page.canGoBack) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back in the page")
            }
        }
        Text(
            page?.shown ?: when (state) {
                is PreviewState.OnPort -> "localhost:${state.port}"
                is PreviewState.Ports, PreviewState.Closed -> "Preview"
            },
            Modifier.weight(1f).padding(horizontal = 8.dp),
            style = if (page != null) MaterialTheme.typography.bodyMedium else MaterialTheme.typography.titleMedium,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
        if (page != null) {
            IconButton(onClick = { page.reload() }) { Icon(Icons.Filled.Refresh, contentDescription = "Reload page") }
        } else if (state is PreviewState.Ports) {
            IconButton(onClick = { vm.preview.show(state.project) }, enabled = !state.loading) {
                Icon(Icons.Filled.Refresh, contentDescription = "Refresh the list")
            }
        }
    }
}

@Composable
private fun PortPicker(vm: MainViewModel, s: PreviewState.Ports) {
    if (s.loading) LinearProgressIndicator(Modifier.fillMaxWidth())
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Column(Modifier.widthIn(max = 640.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            s.error?.let { message ->
                Text(message, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.error)
                Button(onClick = { vm.preview.show(s.project) }) { Text("Try again") }
            }
            val groups = s.groups
            if (groups != null) PortGroups(s.project, groups) { vm.preview.open(s.project, it.port) }
            else if (s.loading) Text("Looking for dev servers…", style = MaterialTheme.typography.bodyMedium)
        }
    }
}

@Composable
private fun PortGroups(project: String, groups: PreviewGroups, onOpen: (PreviewPort) -> Unit) {
    SectionLabel(project)
    if (groups.own.isEmpty()) {
        Text("No dev server is running in this project", style = MaterialTheme.typography.titleMedium)
        Text(
            "Ask Claude to start one in the background, for example with npm run dev, then refresh. " +
                "It has to run from the project's folder and use port 1024 or higher.",
            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    } else {
        PortGroup(groups.own, showProject = false, onOpen = onOpen)
    }
    if (groups.other.isNotEmpty()) {
        SectionLabel("Other projects")
        PortGroup(groups.other, showProject = true, onOpen = onOpen)
    }
}

@Composable
private fun PortGroup(ports: List<PreviewPort>, showProject: Boolean, onOpen: (PreviewPort) -> Unit) {
    CalmGroup {
        ports.forEachIndexed { i, p ->
            if (i > 0) CalmDivider()
            Row(
                Modifier.fillMaxWidth().heightIn(min = 56.dp)
                    .clickable(onClickLabel = "Open the preview", role = Role.Button) { onOpen(p) }
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text("localhost:${p.port}", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Medium)
                    val detail = listOf(if (showProject) p.project else "", p.process).filter { it.isNotBlank() }.joinToString(" · ")
                    if (detail.isNotEmpty()) Text(
                        detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                RowChevron()
            }
        }
    }
}

/** A message in the middle of the screen, with what can be done about it. */
@Composable
private fun PreviewNote(
    title: String,
    detail: String? = null,
    busy: Boolean = false,
    action: String? = null,
    onAction: () -> Unit = {},
    onOther: (() -> Unit)? = null,
) {
    Column(
        Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).verticalScroll(rememberScrollState()).padding(32.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (busy) CircularProgressIndicator()
        Text(title, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
        if (detail != null) Text(detail, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        if (action != null) Button(onClick = onAction) { Text(action) }
        if (onOther != null) TextButton(onClick = onOther) { Text("Choose another dev server") }
    }
}

@Composable
private fun PageBody(vm: MainViewModel, s: PreviewState.Page, page: PreviewPage) {
    val context = LocalContext.current
    LifecycleStartEffect(page) {
        page.setActive(true)
        onStopOrDispose { page.setActive(false) }
    }
    Box(Modifier.fillMaxSize()) {
        AndroidView(
            factory = { ctx -> FrameLayout(ctx).also { page.attach(it, ctx) } },
            modifier = Modifier.fillMaxSize(),
            onRelease = { page.detach(it) },
        )
        page.error?.let { message ->
            PreviewNote(
                "The page can't be loaded", message,
                action = "Try again", onAction = { page.reload() }, onOther = { vm.preview.show(s.project, pick = true) },
            )
        }
        if (page.progress < 100 && page.error == null) {
            LinearProgressIndicator(progress = { page.progress / 100f }, modifier = Modifier.fillMaxWidth().align(Alignment.TopCenter))
        }
        page.notice?.let { text ->
            LaunchedEffect(text) { delay(4_000); page.notice = null }
            Surface(
                Modifier.align(Alignment.BottomCenter).padding(16.dp).semantics { liveRegion = LiveRegionMode.Polite },
                shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.inverseSurface, contentColor = MaterialTheme.colorScheme.inverseOnSurface,
            ) { Text(text, Modifier.padding(horizontal = 16.dp, vertical = 12.dp), style = MaterialTheme.typography.bodyMedium) }
        }
    }
    page.leave?.let { target ->
        AlertDialog(
            onDismissRequest = { page.leave = null },
            title = { Text("Open ${target.host} in your browser?") },
            text = { Text("This link leaves the preview.") },
            confirmButton = { TextButton(onClick = { page.leave = null; openInBrowser(context, target.url) }) { Text("Open") } },
            dismissButton = { TextButton(onClick = { page.leave = null }) { Text("Cancel") } },
        )
    }
    page.question?.let { q -> PageQuestionDialog("localhost:${s.port} says", q) { ok, text -> page.answer(q, ok, text) } }
}

/** The page's alert(), confirm() or prompt(). */
@Composable
private fun PageQuestionDialog(title: String, q: PageQuestion, onAnswer: (Boolean, String) -> Unit) {
    var typed by remember(q) { mutableStateOf(q.typed.orEmpty()) }
    AlertDialog(
        onDismissRequest = { onAnswer(false, "") },
        title = { Text(title) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(q.message)
                if (q.typed != null) OutlinedTextField(value = typed, onValueChange = { typed = it }, modifier = Modifier.fillMaxWidth())
            }
        },
        confirmButton = { TextButton(onClick = { onAnswer(true, typed) }) { Text("OK") } },
        dismissButton = if (q.cancellable) { { TextButton(onClick = { onAnswer(false, "") }) { Text("Cancel") } } } else null,
    )
}

/** [url] was checked by [PreviewAddress.externalHost]: http or https, and without the token. */
private fun openInBrowser(context: Context, url: String) {
    try {
        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (_: ActivityNotFoundException) {
    }
}

/** A link out of the preview, waiting for a yes. */
private class LeaveTarget(val url: String, val host: String)

/** What the page asks; [typed] is the default text of a prompt(), null for the others. */
private class PageQuestion(val message: String, val typed: String?, val cancellable: Boolean, val result: JsResult)

/** No cookies, storage or worker files go from one preview to the next. [then] runs once the cookies are gone. */
private fun clearPreviewData(then: () -> Unit = {}) {
    WebStorage.getInstance().deleteAllData()
    CookieManager.getInstance().removeAllCookies { then() }
}

/**
 * The WebView of one preview. What it shows is untrusted. The view model keeps it (through [Closeable]) while the screen
 * is rebuilt, so it lives in a [MutableContextWrapper] that holds the activity only while it is on screen.
 */
@Suppress("DEPRECATION")   // the two file-URL settings: off by default, said again here
@SuppressLint("SetJavaScriptEnabled")   // a dev server's page is nothing without it; there is no JavascriptInterface
private class PreviewPage(context: Context, tunnel: PreviewTunnel, private val onCrash: () -> Unit) : Closeable {
    private val app = context.applicationContext
    private val holder = MutableContextWrapper(context)
    private val web = WebView(holder)
    private val start = tunnel.url
    private val address = PreviewAddress(start, tunnel.remotePort)
    private var closed = false
    private var crashed = false

    var shown by mutableStateOf(address.shown(start)); private set
    var canGoBack by mutableStateOf(false); private set
    var progress by mutableIntStateOf(0); private set
    var error by mutableStateOf<String?>(null); private set
    var question by mutableStateOf<PageQuestion?>(null); private set
    var leave by mutableStateOf<LeaveTarget?>(null)
    var notice by mutableStateOf<String?>(null)

    init {
        WebView.setWebContentsDebuggingEnabled(false)
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            allowFileAccessFromFileURLs = false
            allowUniversalAccessFromFileURLs = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)   // target=_blank stays in this view and meets the same checks
            setGeolocationEnabled(false)
            // The page's own viewport, as in a browser; pinch to zoom.
            useWideViewPort = true
            loadWithOverviewMode = true
            builtInZoomControls = true
            displayZoomControls = false
        }
        // Requests a service worker makes don't pass through the client below.
        ServiceWorkerController.getInstance().serviceWorkerWebSettings.apply {
            allowFileAccess = false
            allowContentAccess = false
        }
        CookieManager.getInstance().setAcceptThirdPartyCookies(web, false)
        web.webViewClient = Client()
        web.webChromeClient = Chrome()
        web.setDownloadListener { _, _, _, _, _ -> notice = "Downloads aren't supported here." }
        // The screen already makes room for the bars and the keyboard: the WebView must not do it a second time.
        ViewCompat.setOnApplyWindowInsetsListener(web) { _, _ -> WindowInsetsCompat.CONSUMED }
        // An autofill service (another app) would be told the host name, and with it the token.
        web.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        web.clearCache(true)
        web.clearFormData()
        clearPreviewData { if (!closed) web.loadUrl(start) }
    }

    fun attach(frame: FrameLayout, context: Context) {
        if (closed) return
        holder.baseContext = context
        (web.parent as? ViewGroup)?.removeView(web)
        frame.addView(web, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    fun detach(frame: FrameLayout) {
        frame.removeView(web)
        if (web.parent == null) holder.baseContext = app
    }

    /** Off while the app isn't in front: no sound or animation from there. */
    fun setActive(on: Boolean) {
        if (closed) return
        if (on) web.onResume() else web.onPause()
    }

    /** One page back; false when there is none. */
    fun back(): Boolean {
        if (closed || !web.canGoBack()) return false
        error = null
        web.goBack()
        return true
    }

    /** Also "Try again". After an error the view stays hidden until a page is there (see [failed]). */
    fun reload() {
        if (closed) return
        error = null
        progress = 0
        if (web.url == null) web.loadUrl(start) else web.reload()
    }

    fun answer(q: PageQuestion, ok: Boolean, text: String) {
        if (question !== q) return
        question = null
        when {
            !ok -> q.result.cancel()
            q.result is JsPromptResult -> q.result.confirm(text)
            else -> q.result.confirm()
        }
    }

    /** Main thread, before the tunnel closes. */
    override fun close() {
        if (closed) return
        closed = true
        question?.result?.cancel()
        question = null
        leave = null
        if (!crashed) {
            web.stopLoading()
            web.loadUrl("about:blank")
            web.clearCache(true)
            web.clearFormData()
            web.clearHistory()
        }
        (web.parent as? ViewGroup)?.removeView(web)
        web.destroy()
        holder.baseContext = app
        clearPreviewData()
    }

    /** Hides the WebView too: its own error page prints the address, token included. */
    private fun failed(message: String) {
        error = message
        web.visibility = View.INVISIBLE
    }

    private fun askToLeave(target: String) {
        val host = address.externalHost(target)
        if (host != null) leave = LeaveTarget(target, host) else notice = "That link can't be opened from the preview."
    }

    private inner class Client : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            val target = request.url.toString()
            if (closed) return true
            if (!request.isForMainFrame || address.inside(target)) return false
            val mapped = address.viaTunnel(target)
            if (mapped != target) view.loadUrl(mapped) else askToLeave(target)
            return true
        }

        // The method above isn't asked about a form sent with POST. Runs on a background thread.
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            if (!request.isForMainFrame || address.inside(request.url.toString())) return null
            return WebResourceResponse("text/plain", "utf-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(ByteArray(0)))
        }

        override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
            // Only what the two above could not stop gets here: a form sent elsewhere, or a redirect of one.
            if (closed || address.inside(url) || !url.startsWith("http", ignoreCase = true)) return
            view.stopLoading()
            view.loadUrl(start)
            askToLeave(url)
        }

        override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) {
            if (closed) return
            shown = address.shown(url)
            canGoBack = view.canGoBack()
        }

        override fun onPageFinished(view: WebView, url: String) {
            if (!closed && error == null) view.visibility = View.VISIBLE
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (closed || !request.isForMainFrame) return
            failed("The connection to the dev server was lost. Check that the phone is online and the dev server is still running.")
        }

        override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, errorResponse: WebResourceResponse) {
            // The tunnel's own answer (plainAnswer), not an error page of the dev server: that one is shown as it is.
            if (closed || !request.isForMainFrame || errorResponse.statusCode != 502 || errorResponse.reasonPhrase != "Preview") return
            failed("The dev server isn't answering. Check that it is still running.")
        }

        override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) = handler.cancel()

        // True = handled: without it the whole app would be ended with the page.
        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            crashed = true
            if (!closed) onCrash()
            return true
        }
    }

    private inner class Chrome : WebChromeClient() {
        override fun onProgressChanged(view: WebView, newProgress: Int) { progress = newProgress }

        override fun onPermissionRequest(request: PermissionRequest) = request.deny()

        override fun onGeolocationPermissionsShowPrompt(origin: String, callback: GeolocationPermissions.Callback) =
            callback.invoke(origin, false, false)

        override fun onShowFileChooser(view: WebView, filePathCallback: ValueCallback<Array<Uri>>, params: WebChromeClient.FileChooserParams): Boolean {
            filePathCallback.onReceiveValue(null)
            notice = "Choosing files isn't supported here."
            return true
        }

        override fun onJsAlert(view: WebView, url: String, message: String, result: JsResult) = ask(message, null, false, result)
        override fun onJsConfirm(view: WebView, url: String, message: String, result: JsResult) = ask(message, null, true, result)
        override fun onJsPrompt(view: WebView, url: String, message: String, defaultValue: String?, result: JsPromptResult) =
            ask(message, defaultValue.orEmpty(), true, result)

        // "Leave this page?" would only stand in the way of a live reload.
        override fun onJsBeforeUnload(view: WebView, url: String, message: String, result: JsResult): Boolean {
            result.confirm()
            return true
        }

        /** Always answered in the end, or the page's script would wait forever. */
        private fun ask(message: String, typed: String?, cancellable: Boolean, result: JsResult): Boolean {
            if (closed || question != null) result.cancel()
            else question = PageQuestion(address.hide(message).take(2_000), typed?.let { address.hide(it) }, cancellable, result)
            return true
        }
    }
}
