package life.mygig.clauderc.ui.screens

import androidx.lifecycle.compose.collectAsStateWithLifecycle
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.activity.result.PickVisualMediaRequest
import life.mygig.clauderc.ui.vm.AttachQueue
import life.mygig.clauderc.ui.vm.parsePromptMenu
import life.mygig.clauderc.ui.vm.PHOTO_PICK_MAX
import life.mygig.clauderc.ui.components.FoldedRow
import life.mygig.clauderc.ui.components.Hub
import life.mygig.clauderc.ui.components.Tune
import android.content.Context
import androidx.compose.ui.platform.LocalContext
import androidx.compose.foundation.clickable
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Star
import life.mygig.clauderc.ui.components.Stop
import androidx.compose.material3.Button
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.TextButton
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import life.mygig.clauderc.api.ChatMessage
import life.mygig.clauderc.api.queueLine
import life.mygig.clauderc.ui.LayoutKind
import life.mygig.clauderc.ui.MainViewModel
import life.mygig.clauderc.ui.plural
import life.mygig.clauderc.ui.currentLayoutKind
import life.mygig.clauderc.ui.components.Health
import life.mygig.clauderc.ui.components.StatusDot
import life.mygig.clauderc.ui.components.claudeHealth
import life.mygig.clauderc.ui.theme.Term
import life.mygig.clauderc.ui.theme.statusColors

/** Chat with a Claude session inside the app. Behind App lock. */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
fun ChatScreen(vm: MainViewModel, session: String) {
    val chat by vm.chats.chat.collectAsStateWithLifecycle()
    val error by vm.chats.chatError.collectAsStateWithLifecycle()
    val busy by vm.busy.collectAsStateWithLifecycle()
    val pending by vm.chats.chatPending.collectAsStateWithLifecycle()
    val context = LocalContext.current
    // The pickers live at this level so they survive the composer being rebuilt while a picker is open.
    // Picked files start uploading at once and wait in vm.chats.attachments (the strip above the text box).
    // The application's resolver: the controller keeps it for retries, and it must not hold the activity.
    val resolver = context.applicationContext.contentResolver
    val pickFiles = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) vm.chats.attachFiles(resolver, uris)
    }
    val pickPhotos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(PHOTO_PICK_MAX)) { uris ->
        if (uris.isNotEmpty()) vm.chats.attachFiles(resolver, uris)
    }
    // The photo picker (or its document-picker fallback on old phones); if it refuses to start, the document picker for images.
    fun launchPhotos() {
        try { pickPhotos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
        catch (_: Exception) { pickFiles.launch(arrayOf("image/*")) }
    }
    // Camera: the photo goes to a cache file (path kept across a recreated activity) and then uploads like a picked one.
    var cameraFile by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf<String?>(null) }
    val takePhoto = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
        val f = cameraFile?.let { java.io.File(it) }
        if (ok && f != null && f.length() > 0) vm.chats.attachFiles(resolver, listOf(CameraPhotos.uri(context, f)))
        else { f?.delete(); cameraFile = null }
    }
    val uploads by vm.chats.attachments.collectAsStateWithLifecycle()
    LaunchedEffect(uploads) {
        val keep = uploads.filter { it.state != life.mygig.clauderc.ui.vm.AttachState.Ready }.map { it.uri }
        cameraFile?.let { p -> if (uploads.any { java.io.File(p).name == android.net.Uri.parse(it.uri).lastPathSegment }) cameraFile = null }
        CameraPhotos.cleanUp(context, keep, cameraFile)
    }
    val hasCamera = remember { CameraPhotos.available(context) }
    val onCamera: (() -> Unit)? = if (hasCamera) ({
        try {
            val f = CameraPhotos.newFile(context)
            cameraFile = f.absolutePath
            takePhoto.launch(CameraPhotos.uri(context, f))
        } catch (_: Exception) { cameraFile = null; vm.say("Couldn't open the camera.") }
    }) else null
    // The speaker switch stays as the owner left it: across chats and app restarts, until tapped again.
    val voicePrefs = remember { vm.chats.voicePrefs }
    var speak by remember { mutableStateOf(voicePrefs.getBoolean("speak", false)) }
    var showControls by remember { mutableStateOf(false) }
    // Search in this chat: the query, whether the bar is open, and which match (index into the matches) is shown.
    var searching by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var matchAt by remember { mutableStateOf(0) }
    // Opened from Search all chats: the same words are searched here.
    LaunchedEffect(session) { vm.chatsSearch.takeWords(session)?.let { query = it; searching = true } }
    val matches = remember(chat?.messages, query, searching) { if (searching) findMatches(chat?.messages.orEmpty(), query) else emptyList() }
    val shownMatch = if (matches.isEmpty()) 0 else matchAt.coerceIn(0, matches.size - 1)
    // Opening a chat, and every change while it is on screen, counts as seen (the list's dot).
    val seen = remember { ChatSeen.of(context) }
    val listed = vm.sessions.collectAsStateWithLifecycle().value.firstOrNull { it.name == session }
    val listedGeneral = vm.general.chats.collectAsStateWithLifecycle().value.firstOrNull { it.session == session }
    val seenToken = when { listed != null -> unreadToken(listed.preview); listedGeneral != null -> unreadToken(listedGeneral.preview, listedGeneral.updatedAt); else -> null }
    LaunchedEffect(session, seenToken) { seenToken?.let { seen.mark(session, it) } }
    val voice = remember { ChatVoice(context, voicePrefs) { vm.say(it) } }
    DisposableEffect(voice) { onDispose { voice.shutdown() } }
    // The history poll runs only while this screen is shown (App lock's screen replaces it, so it stops there too).
    DisposableEffect(Unit) { vm.chats.setOnScreen(true); onDispose { vm.chats.setOnScreen(false) } }
    LaunchedEffect(speak) { voicePrefs.edit().putBoolean("speak", speak).apply(); if (!speak) voice.pause() else voice.warmUp() }
    // With the speaker on, read Claude's new replies aloud (not the ones already there when the chat opened).
    val spoken = remember { mutableSetOf<String>() }
    var primed by remember { mutableStateOf(false) }
    LaunchedEffect(chat?.messages, voice.ready, speak) {
        if (!voice.ready || chat == null) return@LaunchedEffect   // still loading: wait, so old replies aren't read out
        val replies = chat?.messages.orEmpty().filter { it.role == "assistant" }.map { (it.id + it.text.hashCode()) to it.text }
        if (!primed) { spoken += replies.map { it.first }; primed = true; return@LaunchedEffect }
        if (!speak) { spoken += replies.map { it.first }; return@LaunchedEffect }   // heard by reading; Play still works
        replies.filter { it.first !in spoken }.forEach { (k, t) -> spoken += k; voice.speak(k, forSpeech(t), flush = false) }
    }
    Dialog(onDismissRequest = { vm.chats.closeChat() }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        DialogKeyboardFix()
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
          // One column, capped so lines don't stretch across a tablet or a foldable's inner screen.
          Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
            Column(Modifier.widthIn(max = 720.dp).fillMaxSize().statusBarsPadding().navigationBarsPadding().imePadding()) {
                Row(
                    Modifier.fillMaxWidth().padding(start = 4.dp, end = 12.dp, top = 6.dp, bottom = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    IconButton(onClick = { vm.chats.closeChat() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") }
                    // The top-bar state line needs the queue state and whether this chat is starred.
                    val queueStatus by vm.queue.status.collectAsStateWithLifecycle()
                    val starredChat = vm.sessions.collectAsStateWithLifecycle().value.any { it.name == session && it.starred }
                    LaunchedEffect(session, starredChat) { if (starredChat) vm.queue.refresh() }
                    Column(Modifier.weight(1f)) {
                        Text(session, fontWeight = FontWeight.SemiBold, fontSize = 18.sp)
                        val c = chat
                        FlowRow(itemVerticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            val health = claudeHealth(c?.busy == true, c?.waiting == true)
                            StatusDot(if (c == null) Health.OFF else health)
                            Text(
                                when { c == null -> "loading…"; c.waiting -> "needs an answer"; c.busy -> "working…"; else -> "idle" },
                                style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            if (starredChat) {
                                val q = queueStatus
                                Text(
                                    "· " + queueLine(q?.enabled == true, q?.chats?.firstOrNull { it.session == session }, q?.limitedUntil ?: 0),
                                    style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            if (c != null) {
                                // Model and mode in one quiet line; tap for everything about this chat.
                                Surface(
                                    shape = RoundedCornerShape(8.dp),
                                    color = if (c.mode == "bypass") MaterialTheme.colorScheme.errorContainer else MaterialTheme.colorScheme.surfaceContainerHighest,
                                    modifier = Modifier.minimumInteractiveComponentSize().clip(RoundedCornerShape(8.dp)).clickable(onClickLabel = "Open chat controls", role = Role.Button) { showControls = true },
                                ) {
                                    Text(
                                        modelName(c.model) + " · " + modeLabel(c.mode), style = MaterialTheme.typography.labelSmall,
                                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp), maxLines = 1,
                                    )
                                }
                            }
                        }
                    }
                    val st by vm.status.collectAsStateWithLifecycle()
                    var showCluster by remember { mutableStateOf(false) }
                    // Workers and hosts belong to a project: a general chat has none.
                    val sessionList by vm.sessions.collectAsStateWithLifecycle()
                    val generalChats by vm.general.chats.collectAsStateWithLifecycle()
                    val general = session.startsWith("chat-") &&
                        (sessionList.any { it.name == session && it.general } || generalChats.any { it.session == session })
                    val showQueue = !general && vm.queue.supported()
                    if (showQueue) IconButton(onClick = { vm.queue.setStar(session, !starredChat) }) {
                        Icon(
                            Icons.Filled.Star,
                            contentDescription = if (starredChat) "Remove from queue" else "Add to auto-continue queue",
                            tint = if (starredChat) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f),
                        )
                    }
                    IconButton(onClick = { searching = !searching; if (!searching) query = "" }) {
                        Icon(Icons.Filled.Search, contentDescription = "Search this chat", tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    val showWorkers = !general && (st?.scriptApi ?: 0) >= life.mygig.clauderc.api.Updates.MIN_SCRIPT_API
                    chat?.let { c ->
                        if (showWorkers) IconButton(onClick = { showCluster = true; vm.team.loadChatWorkers(); vm.webHosts.loadChatHosts() }) {
                            Icon(Icons.Filled.Hub, contentDescription = "Workers and servers for this chat", tint = MaterialTheme.colorScheme.primary)
                        }
                        IconButton(onClick = { showControls = true }) { Icon(Icons.Filled.Tune, contentDescription = "Chat controls: model, mode, voice, permissions", tint = MaterialTheme.colorScheme.primary) }
                        if (showControls) {
                            ChatControlsSheet(
                                vm, c, canChange = busy == null, speak = speak, onSpeak = { speak = it },
                                showWorkers = showWorkers, onWorkers = { showCluster = true; vm.team.loadChatWorkers(); vm.webHosts.loadChatHosts() },
                                onNotifyOnce = if ((st?.scriptApi ?: 0) >= life.mygig.clauderc.api.PUSH_CATEGORIES_MIN_SCRIPT_API) ({ vm.push.notifyOnce(session) }) else null,
                                onClose = { showControls = false },
                                onFork = if (!general && (st?.scriptApi ?: 0) >= life.mygig.clauderc.api.FORK_MIN_SCRIPT_API) ({ vm.forkChat(session) }) else null,
                                showChanges = (st?.scriptApi ?: 0) >= life.mygig.clauderc.api.CHANGES_MIN_SCRIPT_API,
                            )
                        }
                    }
                    QueueDialogs(vm)
                    if (showCluster) ChatClusterSheet(vm, onClose = { showCluster = false })
                    val permsOpen by vm.chats.permissionsOpen.collectAsStateWithLifecycle()
                    if (permsOpen) PermissionsSheet(vm, onClose = { vm.chats.clearPermissions() })
                    val changesOpen by vm.chats.changesOpen.collectAsStateWithLifecycle()
                    if (changesOpen) ChangesSheet(vm, onClose = { vm.chats.closeChanges() })
                }
                if (searching) ChatSearchBar(
                    query, { query = it; matchAt = 0 }, matches.size, shownMatch,
                    onStep = { d -> if (matches.isNotEmpty()) matchAt = (shownMatch + d + matches.size) % matches.size },
                    onClose = { searching = false; query = "" },
                )
                val notice by vm.chatNotice.collectAsStateWithLifecycle()
                notice?.let { n ->
                    Surface(color = MaterialTheme.colorScheme.inverseSurface, modifier = Modifier.fillMaxWidth().minimumInteractiveComponentSize().clickable(onClickLabel = "Dismiss", role = Role.Button) { vm.clearChatNotice() }) {
                        Text(n, color = MaterialTheme.colorScheme.inverseOnSurface, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp))
                    }
                }
                chat?.todos?.takeIf { it.isNotEmpty() }?.let { todos ->
                    var showTodos by rememberSaveable { mutableStateOf(false) }
                    TodoChip(todos) { showTodos = true }
                    if (showTodos) TodoSheet(todos, onClose = { showTodos = false })
                }
                androidx.compose.runtime.key(vm.chats.chatSession.collectAsStateWithLifecycle().value) { Messages(vm, voice, chat?.messages.orEmpty(), pending, Modifier.weight(1f), matches, shownMatch) }
                chat?.takeIf { it.waiting }?.let { c -> c.ask?.takeIf { it.isNotEmpty() }?.let { AskCard(vm, it, busy == null) } ?: PromptCard(vm, c.screen.orEmpty(), busy == null) }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 16.dp)) }
                Composer(
                    vm, working = chat?.busy == true, enabled = busy == null && chat != null,
                    onPhotos = { launchPhotos() }, onFiles = { pickFiles.launch(arrayOf("*/*")) }, onCamera = onCamera,
                )
            }
          }
        }
    }
}

/** What the list shows: a message, or a run of tool steps folded into one line. */
private sealed interface Row0 {
    data class Msg(val m: ChatMessage, val pending: Boolean = false) : Row0
    data class Steps(val key: String, val items: List<ChatMessage>) : Row0
}

private fun rows(messages: List<ChatMessage>, pending: List<String>): List<Row0> {
    val out = mutableListOf<Row0>()
    val run = mutableListOf<ChatMessage>()
    fun flush() { if (run.isNotEmpty()) { out += Row0.Steps(run.first().id, run.toList()); run.clear() } }
    messages.forEach { m -> if (m.role == "tool") run += m else { flush(); out += Row0.Msg(m) } }
    flush()
    pending.forEachIndexed { i, t -> out += Row0.Msg(ChatMessage(id = "pending-$i", role = "user", text = t), pending = true) }
    return out
}

@Composable
private fun Messages(vm: MainViewModel, voice: ChatVoice, messages: List<ChatMessage>, pending: List<String>, modifier: Modifier, matches: List<Int> = emptyList(), shownMatch: Int = 0) {
    val state = rememberLazyListState()
    val list = remember(messages, pending) { rows(messages, pending) }
    // Search: row of each matching message; the shown one is scrolled to and tinted stronger, the others lightly.
    val matchRows = remember(list, matches) { matches.map { i -> list.indexOfFirst { it is Row0.Msg && it.m === messages[i] } } }
    LaunchedEffect(matches, shownMatch) { matchRows.getOrNull(shownMatch)?.takeIf { it >= 0 }?.let { state.animateScrollToItem(it) } }
    var open by remember { mutableStateOf(setOf<String>()) }
    var landed by remember { mutableStateOf(false) }   // first load jumps to the bottom; later messages scroll
    LaunchedEffect(list.size) {
        if (list.isEmpty()) return@LaunchedEffect
        // Opened on a search (Search all chats): the match above is where to land, not the bottom.
        if (landed) state.animateScrollToItem(list.size - 1) else { if (matches.isEmpty()) state.scrollToItem(list.size - 1); landed = true }
    }
    // Bubbles may grow on a wide window (foldable inner screen, tablet) so code boxes get room; the chat column stops at 720dp.
    val wide = currentLayoutKind() != LayoutKind.COMPACT
    val userMax = if (wide) 560.dp else 320.dp
    val replyMax = if (wide) 560.dp else 340.dp
    LazyColumn(modifier.fillMaxWidth(), state = state, contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (list.isEmpty()) item { Text("No messages yet in this conversation.", color = MaterialTheme.colorScheme.onSurfaceVariant) }
        itemsIndexed(list, key = { _, r -> when (r) { is Row0.Msg -> "m-" + r.m.id + r.m.text.hashCode(); is Row0.Steps -> "s-" + r.key } }) { at, r ->
          val hit = matchRows.indexOf(at)
          Box(if (hit < 0) Modifier else Modifier.background(MaterialTheme.colorScheme.primary.copy(alpha = if (hit == shownMatch) 0.22f else 0.08f), RoundedCornerShape(16.dp))) {
            when (r) {
                is Row0.Steps -> {
                    val expanded = r.key in open
                    val names = r.items.map { it.text.substringBefore(":").substringAfterLast("__") }.distinct().take(4).joinToString(", ")
                    Column(
                        Modifier.fillMaxWidth().minimumInteractiveComponentSize().clip(RoundedCornerShape(10.dp))
                            .clickable(onClickLabel = if (expanded) "Hide steps" else "Show steps", role = Role.Button) { open = if (expanded) open - r.key else open + r.key }
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        Text(
                            (if (expanded) "▾ " else "› ") + plural(r.items.size, "step", "steps") + ": $names",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1,
                        )
                        if (expanded) r.items.forEach { t ->
                            if (t.tool != null) ToolCard(t.id, t.tool) else
                            Text(t.text, fontFamily = FontFamily.Monospace, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 3, modifier = Modifier.padding(start = 12.dp))
                        }
                    }
                }
                is Row0.Msg -> if (r.m.role == "file") {
                    FileCard(vm, r.m)
                } else if (foldKind(r.m.role, r.m.text) != null) {
                    val kind = foldKind(r.m.role, r.m.text)!!
                    val fk = "f-" + r.m.id
                    FoldedRow(kind.label, remember(r.m.text) { foldPreview(kind, r.m.text) }, r.m.text, fk in open, onToggle = { open = if (fk in open) open - fk else open + fk })
                } else if (r.m.role == "user") {
                    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.End) {
                        // "[attached: path]" tokens show as file-name chips; the message itself (sent, copied) is unchanged.
                        val (att, blocks) = remember(r.m.text) { splitAttachments(r.m.text).let { it to parseBlocks(it.text) } }
                        Surface(shape = RoundedCornerShape(22.dp, 22.dp, 6.dp, 22.dp), color = MaterialTheme.colorScheme.secondaryContainer, modifier = Modifier.widthIn(max = userMax)) {
                            Column {
                                if (blocks.isNotEmpty()) MessageBlocks(blocks)
                                if (att.names.isNotEmpty()) AttachmentChips(att.names, Modifier.padding(start = 12.dp, end = 12.dp, bottom = 10.dp, top = if (blocks.isEmpty()) 10.dp else 0.dp))
                            }
                        }
                        if (r.pending) Text("queued · tap here to remove", modifier = Modifier.minimumInteractiveComponentSize().clickable(onClickLabel = "Remove queued message", role = Role.Button) { vm.chats.dismissPending(r.m.text) }.padding(vertical = 4.dp), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                } else {
                    val key = r.m.id + r.m.text.hashCode()
                    val isPlaying = voice.playing == key
                    // Parsed once per text (a streaming reply's text changes, and so does its item key).
                    val blocks = remember(r.m.text) { parseBlocks(r.m.text) }
                    Column {
                        Surface(shape = RoundedCornerShape(22.dp, 22.dp, 22.dp, 6.dp), color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.widthIn(max = replyMax)) {
                            MessageBlocks(blocks)
                        }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            // Listen to this reply (or carry on where Pause stopped it) without asking Claude again.
                            TextButton(onClick = { if (isPlaying) voice.pause() else voice.speak(key, forSpeech(r.m.text), flush = true) }, enabled = voice.ready) {
                                Text(if (isPlaying) "⏸ Pause" else "▶ Play", style = MaterialTheme.typography.labelLarge)
                            }
                            CopyButton(r.m.text, what = "reply", tonal = false)
                        }
                    }
                }
            }
          }
        }
    }
}

/** claude-opus-5-5 -> Opus 5.5; empty until Claude has replied. */
internal fun modelName(id: String): String {
    val parts = id.removePrefix("claude-").split("-").filter { it.isNotEmpty() && !(it.length >= 8 && it.all(Char::isDigit)) }
    val name = parts.firstOrNull { it.all(Char::isLetter) } ?: return "Model"
    val version = parts.filter { it.all(Char::isDigit) }.joinToString(".")
    return name.replaceFirstChar { it.uppercase() } + if (version.isEmpty()) "" else " $version"
}

/** Reply text made listenable: no code blocks, links or markdown marks; tables as sentences. */
internal fun forSpeech(t: String) = tablesForSpeech(t)
    .replace(Regex("```[\\s\\S]*?```"), " (code) ")
    .replace(COMMAND_RUN_RE, " (code) ")   // "$ command" lines show as a code box: not read out either
    .replace(URL_RE, " link ")
    .replace(Regex("[*#_`>|]"), "")

private val URL_RE = Regex("""https?://[^\s<>"'`*)\]’”]+""")

/** The text with its web addresses tappable (opens the browser), **bold** and `code` shown as such instead of with their marks. */
@Composable
fun linkify(text: String): AnnotatedString {
    val style = TextLinkStyles(SpanStyle(color = MaterialTheme.colorScheme.primary, textDecoration = TextDecoration.Underline))
    val codeBg = MaterialTheme.colorScheme.surfaceContainerHighest
    return remember(text, style, codeBg) {
        buildAnnotatedString {
            var pos = 0
            for (m in INLINE_RE.findAll(text)) {
                appendLinked(text.substring(pos, m.range.first), style)
                val bold = m.groups[1]?.value
                if (bold != null) withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { appendLinked(bold, style) }
                else withStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = codeBg)) { appendLinked(m.groups[2]?.value.orEmpty(), style) }
                pos = m.range.last + 1
            }
            appendLinked(text.substring(pos), style)
        }
    }
}

private val INLINE_RE = Regex("""\*\*(.+?)\*\*|`([^`\n]+)`""")

private fun AnnotatedString.Builder.appendLinked(segment: String, style: TextLinkStyles) {
    var at = 0
    for (m in URL_RE.findAll(segment)) {
        // Sentence punctuation or a closing quote right after a link isn't part of it.
        val url = m.value.trimEnd('.', ',', ';', ':', '!', '?', '\'', '"', '_')
        append(segment.substring(at, m.range.first))
        withLink(LinkAnnotation.Url(url, style)) { append(url) }
        at = m.range.first + url.length
    }
    append(segment.substring(at))
}

/** Claude is asking something (permission, MCP approval): its screen and the answer keys. */
@Composable
private fun PromptCard(vm: MainViewModel, screen: String, enabled: Boolean) {
    val menu = remember(screen) { parsePromptMenu(screen) }
    Surface(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), shape = RoundedCornerShape(20.dp), color = MaterialTheme.statusColors.warnContainer, contentColor = MaterialTheme.statusColors.onWarnContainer) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Claude is asking", color = MaterialTheme.statusColors.warnText,fontWeight = FontWeight.SemiBold)
            if (menu != null) {
                // A recognised menu (plan approval, permission, trust): real labeled buttons. The digit
                // key both picks and confirms the option, same as the AskUserQuestion card does.
                if (menu.question.isNotBlank()) Text(menu.question, fontWeight = FontWeight.Medium)
                val selectedIdx = menu.options.indexOfFirst { it.selected }.coerceAtLeast(0)
                menu.options.forEachIndexed { i, o ->
                    val onClick = { vm.chats.chatMenuPick(selectedIdx, i) }
                    if (o.selected) Button(onClick = onClick, enabled = enabled, modifier = Modifier.fillMaxWidth()) { Text(o.label) }
                    else OutlinedButton(onClick = onClick, enabled = enabled, modifier = Modifier.fillMaxWidth()) { Text(o.label) }
                }
                TextButton(onClick = { vm.chats.chatKey("Escape") }, enabled = enabled) { Text("Cancel (Esc)") }
            } else {
                // Not a numbered menu (free-text question, arrow-only picker): raw screen + keys.
                Box(Modifier.fillMaxWidth().background(Term.Bg, RoundedCornerShape(10.dp)).padding(10.dp)) {
                    Text(screen.lines().takeLast(10).joinToString("\n"), color = Term.Fg, fontFamily = FontFamily.Monospace, fontSize = 11.sp)
                }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    listOf("1" to "1", "2" to "2", "3" to "3", "Up" to "↑", "Down" to "↓", "Escape" to "Esc").forEach { (k, l) ->
                        OutlinedButton(onClick = { vm.chats.chatKey(k) }, enabled = enabled, contentPadding = PaddingValues(horizontal = 10.dp), modifier = Modifier.weight(1f)) { Text(l, maxLines = 1) }
                    }
                }
                Button(onClick = { vm.chats.chatKey("Enter") }, enabled = enabled, modifier = Modifier.fillMaxWidth()) { Text("Enter ⏎") }
            }
        }
    }
}

@Composable
private fun Composer(vm: MainViewModel, working: Boolean, enabled: Boolean, onPhotos: () -> Unit, onFiles: () -> Unit, onCamera: (() -> Unit)?) {
    val session = vm.chats.chatSession.value.orEmpty()
    var field by remember(session) { vm.chats.draft(session).let { mutableStateOf(androidx.compose.ui.text.input.TextFieldValue(it, androidx.compose.ui.text.TextRange(it.length))) } }
    val text = field.text
    // Programmatic changes (chips, attach, clear) put the cursor at the end; a plain String field would keep the old position.
    fun setText(s: String) { field = androidx.compose.ui.text.input.TextFieldValue(s, androidx.compose.ui.text.TextRange(s.length)) }
    LaunchedEffect(session, text) { if (session.isNotEmpty()) vm.chats.setDraft(session, text) }
    // Files picked in the chat (see ChatScreen) upload in the background and show in the strip; Send adds them as [attached: path].
    val attachments by vm.chats.attachments.collectAsStateWithLifecycle()
    // Typing "/" suggests commands: the best match shows as faded text in the box, all matches as chips above it.
    val extra by vm.chats.chatCommands.collectAsStateWithLifecycle()
    val matches = if (text.startsWith("/") && !text.contains(' ')) {
        (SLASH_COMMANDS + extra.map { it.name to it.hint }).distinctBy { it.first }.filter { it.first.startsWith(text.lowercase()) }
    } else emptyList()
    val ghost = matches.firstOrNull()?.first?.removePrefix(text.lowercase()).orEmpty()
    val ghostColor = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f)
    Column {
        if (matches.isNotEmpty() && !(matches.size == 1 && ghost.isEmpty())) {
            androidx.compose.foundation.lazy.LazyRow(Modifier.fillMaxWidth().padding(horizontal = 10.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                items(matches) { (cmd, hint) ->
                    androidx.compose.material3.AssistChip(onClick = { setText("$cmd ") }, label = { Text(cmd) }, modifier = Modifier.semantics { contentDescription = "$cmd: $hint" })
                }
            }
        }
        var askOpen by remember { mutableStateOf(false) }
        Row(Modifier.padding(horizontal = 10.dp)) {
            androidx.compose.material3.AssistChip(onClick = { askOpen = true }, label = { Text("Ask…") }, modifier = Modifier.semantics { contentDescription = "Ask another session a question" })
        }
        if (askOpen) AskSessionSheet(vm, onClose = { askOpen = false })
        AttachmentStrip(attachments, onRemove = { vm.chats.removeAttachment(it) }, onRetry = { vm.chats.retryAttachment(it) })
        Surface(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp), shape = RoundedCornerShape(28.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
            Row(Modifier.padding(start = 4.dp, end = 5.dp, top = 5.dp, bottom = 5.dp), verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                AttachButton(enabled, onPhotos = onPhotos, onFiles = onFiles, onCamera = onCamera)
                OutlinedTextField(
                    value = field, onValueChange = { field = it }, visualTransformation = GhostText(ghost, ghostColor), placeholder = { Text("Message Claude") },
                    modifier = Modifier.weight(1f), maxLines = 6, shape = RoundedCornerShape(22.dp),
                    colors = androidx.compose.material3.OutlinedTextFieldDefaults.colors(
                        focusedBorderColor = Color.Transparent, unfocusedBorderColor = Color.Transparent, disabledBorderColor = Color.Transparent,
                    ),
                )
                if (working) {
                    FilledIconButton(onClick = { vm.chats.interruptChat() }, modifier = Modifier.size(44.dp)) { Icon(Icons.Filled.Stop, contentDescription = "Stop Claude") }
                }
                FilledIconButton(
                    onClick = { val t = text; vm.chats.sendChat(t, onSent = { setText("") }, onFail = { if (text.isBlank()) setText(t) }) },
                    // Text or a ready attachment, and nothing still uploading (the strip says "Uploading 2 of 5…").
                    enabled = enabled && AttachQueue.canSend(text, attachments), modifier = Modifier.size(44.dp),
                ) { Icon(Icons.AutoMirrored.Filled.Send, contentDescription = if (AttachQueue.active(attachments) > 0) "Send (waiting for uploads)" else "Send") }
            }
        }
    }
}

private val SLASH_COMMANDS = listOf(
    "/add-dir" to "add a working folder", "/agents" to "manage agents", "/clear" to "start a fresh conversation", "/compact" to "shrink the conversation",
    "/config" to "settings", "/context" to "context usage", "/cost" to "token cost", "/doctor" to "check the install", "/export" to "export the conversation",
    "/help" to "help", "/hooks" to "hooks", "/init" to "create CLAUDE.md", "/login" to "sign in", "/logout" to "sign out", "/mcp" to "MCP servers",
    "/memory" to "edit memory", "/model" to "switch model", "/permissions" to "permissions", "/plugin" to "plugins", "/resume" to "resume a conversation",
    "/review" to "review a PR", "/rewind" to "go back", "/status" to "status", "/usage" to "plan usage",
)

/** Shows [ghost] faded after the typed text; it isn't part of the text. */
private class GhostText(val ghost: String, val color: androidx.compose.ui.graphics.Color) : androidx.compose.ui.text.input.VisualTransformation {
    override fun filter(text: androidx.compose.ui.text.AnnotatedString): androidx.compose.ui.text.input.TransformedText {
        if (ghost.isEmpty()) return androidx.compose.ui.text.input.TransformedText(text, androidx.compose.ui.text.input.OffsetMapping.Identity)
        val out = androidx.compose.ui.text.buildAnnotatedString { append(text); pushStyle(androidx.compose.ui.text.SpanStyle(color = color)); append(ghost); pop() }
        val n = text.length
        return androidx.compose.ui.text.input.TransformedText(out, object : androidx.compose.ui.text.input.OffsetMapping {
            override fun originalToTransformed(offset: Int) = offset
            override fun transformedToOriginal(offset: Int) = minOf(offset, n)
        })
    }
}

