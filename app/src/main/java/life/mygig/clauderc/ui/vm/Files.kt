package life.mygig.clauderc.ui.vm

import java.time.Instant
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import life.mygig.clauderc.api.ApiException
import life.mygig.clauderc.api.ChatHit
import life.mygig.clauderc.api.ChatHits
import life.mygig.clauderc.api.Codes
import life.mygig.clauderc.api.FILE_CHANGED
import life.mygig.clauderc.api.FileHits
import life.mygig.clauderc.api.FileList
import life.mygig.clauderc.api.FileText
import life.mygig.clauderc.api.LauncherApi
import life.mygig.clauderc.api.SEARCH_MAX
import life.mygig.clauderc.ui.friendly

/** The Files screen: a folder, maybe a search over it, maybe an open file over both. */
data class FilesUi(
    val project: String,
    val path: String = "",
    /** Null while it loads, or when [error] says why it didn't. */
    val list: FileList? = null,
    val error: String? = null,
    val search: FileSearch? = null,
    val file: OpenFile? = null,
)

data class FileSearch(val q: String = "", val byText: Boolean = false, val loading: Boolean = false, val hits: FileHits? = null, val error: String? = null)

/** [line] = where to open (0 = the top). [busy] = a save or reload is running. The text being typed is in [FilesController.draft]. */
data class OpenFile(
    val path: String,
    val line: Int = 0,
    val content: FileText? = null,
    val view: CodeView? = null,
    val error: String? = null,
    val editing: Boolean = false,
    val busy: Boolean = false,
    /** The server's file is no longer the one that was opened: ask what to do. */
    val changed: Boolean = false,
    /** Leaving would lose the typed text: ask first. */
    val askLeave: Boolean = false,
) {
    val editable: Boolean get() = content != null && !content.binary && !content.cut && content.sha.isNotEmpty()
}

/** The project file browser: folders, search, viewer and editor. File text lives only here, never in saved instance state. */
class FilesController(private val api: LauncherApi, tools: VmTools) {
    private val _ui = MutableStateFlow<FilesUi?>(null)
    /** Null = closed. */
    val ui = _ui.asStateFlow()
    private val _dirty = MutableStateFlow(false)
    /** The editor holds text that isn't saved. */
    val dirty = _dirty.asStateFlow()

    /** The editor's text and cursor, kept here so rotating or unfolding loses nothing. */
    var draft = ""
        private set
    var cursor = 0
    private var base = ""        // the draft as it was when the editor opened
    private var crlf = false

    private val listCall = NewestCall(tools.scope)
    private val searchCall = NewestCall(tools.scope)
    private val fileCall = NewestCall(tools.scope)   // read, save and reload of the open file

    fun open(project: String) {
        close()
        _ui.value = FilesUi(project)
        openFolder("")
    }

    fun openFolder(path: String) {
        val project = _ui.value?.project ?: return
        edit { it.copy(path = path, list = null, error = null) }
        listCall.run(
            { withContext(Dispatchers.Default) { api.filesList(project, path) } },
            onError = { e -> edit { it.copy(error = filesError(e)) } },
        ) { list -> edit { it.copy(list = list) } }
    }

    fun openSearch() = edit { it.copy(search = FileSearch()) }

    fun search(text: String, byText: Boolean) {
        val project = _ui.value?.project ?: return
        val q = cleanSearch(text, 1)
        if (q == null) {
            searchCall.cancel()
            edit { it.copy(search = FileSearch(byText = byText)) }
            return
        }
        edit { it.copy(search = FileSearch(q, byText, loading = true)) }
        searchCall.run(
            { withContext(Dispatchers.Default) { api.filesSearch(project, q, byText) } },
            onError = { e -> edit { it.copy(search = FileSearch(q, byText, error = filesError(e))) } },
        ) { hits -> edit { it.copy(search = FileSearch(q, byText, hits = hits)) } }
    }

    fun openFile(path: String, line: Int = 0) {
        val project = _ui.value?.project ?: return
        edit { it.copy(file = OpenFile(path, line)) }
        fileCall.run({ read(project, path) }, onError = { e -> editFile { it.copy(error = filesError(e)) } }) { (content, view) ->
            editFile { it.copy(content = content, view = view) }
        }
    }

    private suspend fun read(project: String, path: String): Pair<FileText, CodeView> = withContext(Dispatchers.Default) {
        val f = api.filesRead(project, path)
        f to codeView(f.text)
    }

    /** Opens the editor with the cursor at the start of [line]. */
    fun startEdit(line: Int) {
        val f = _ui.value?.file ?: return
        val content = f.content ?: return
        if (!f.editable) return
        crlf = usesCrlf(content.text)
        base = toEditor(content.text)
        draft = base
        cursor = lineStart(base, line)
        _dirty.value = false
        editFile { it.copy(editing = true, error = null) }
    }

    fun onTyped(text: String) {
        draft = text
        _dirty.value = text != base
    }

    fun save() {
        val u = _ui.value ?: return
        val f = u.file ?: return
        val old = f.content ?: return
        if (!f.editing || f.busy || !_dirty.value) return
        val text = fromEditor(draft, crlf)
        editFile { it.copy(busy = true, error = null) }
        fileCall.run(
            { withContext(Dispatchers.Default) { api.filesWrite(u.project, f.path, old.sha, text) to codeView(text) } },
            onError = { e ->
                val changed = e.code == FILE_CHANGED
                editFile { it.copy(busy = false, changed = changed, error = if (changed) null else filesError(e)) }
            },
        ) { (saved, view) ->
            editFile { it.copy(busy = false, content = old.copy(text = text, size = saved.size, sha = saved.sha), view = view) }
            stopEditing()
        }
    }

    /** Drops the typed text for the server's version; it stays if that can't be read. */
    fun reload() {
        val u = _ui.value ?: return
        val f = u.file ?: return
        if (f.busy) return
        editFile { it.copy(busy = true, changed = false, error = null) }
        fileCall.run({ read(u.project, f.path) }, onError = { e -> editFile { it.copy(busy = false, error = filesError(e)) } }) { (content, view) ->
            editFile { it.copy(busy = false, content = content, view = view) }
            stopEditing()
        }
    }

    fun keepEditing() = editFile { it.copy(changed = false, askLeave = false) }

    fun discard() = stopEditing()

    private fun stopEditing() {
        draft = ""
        base = ""
        cursor = 0
        _dirty.value = false
        editFile { it.copy(editing = false, askLeave = false, changed = false, error = null) }
    }

    /** One step back: editor, file, search, parent folder, closed. */
    fun back() {
        val u = _ui.value ?: return
        val f = u.file
        when {
            f != null && f.busy -> {}   // a save is on its way: its answer decides
            f != null && f.editing -> if (_dirty.value) editFile { it.copy(askLeave = true) } else stopEditing()
            f != null -> { fileCall.cancel(); edit { it.copy(file = null) } }
            u.search != null -> { searchCall.cancel(); edit { it.copy(search = null) } }
            u.path.isNotEmpty() -> openFolder(parentPath(u.path))
            else -> close()
        }
    }

    fun close() {
        listCall.cancel()
        searchCall.cancel()
        fileCall.cancel()
        stopEditing()
        _ui.value = null
    }

    /** Something else wants the screen (a widget tap, a share): unsaved text is never dropped for it. */
    fun closeUnlessEdited() { if (!_dirty.value) close() }

    /** Another server: nothing of this one's files may stay. */
    fun clearServerState() = close()

    private fun edit(change: (FilesUi) -> FilesUi) { _ui.value = _ui.value?.let(change) }
    private fun editFile(change: (OpenFile) -> OpenFile) = edit { u -> u.copy(file = u.file?.let(change)) }
}

/** Search across all chats. [hits] is null until an answer is in. */
data class ChatsSearchUi(val q: String = "", val loading: Boolean = false, val hits: ChatHits? = null, val error: String? = null)

class ChatsSearchController(
    private val api: LauncherApi,
    tools: VmTools,
    /** Starts a general chat on the server, then opens it. */
    private val openGeneral: (id: String, onError: (ApiException) -> Unit) -> Unit,
    private val openChat: (String) -> Unit,
) {
    private val _ui = MutableStateFlow<ChatsSearchUi?>(null)
    /** Null = closed. */
    val ui = _ui.asStateFlow()
    private val call = NewestCall(tools.scope)
    private var wordsFor: Pair<String, String>? = null

    fun open() { _ui.value = ChatsSearchUi() }

    fun search(text: String) {
        if (_ui.value == null) return
        val q = cleanSearch(text, 2)
        if (q == null) {
            call.cancel()
            _ui.value = ChatsSearchUi(error = "Type 2 to $SEARCH_MAX characters.")
            return
        }
        _ui.value = ChatsSearchUi(q, loading = true)
        call.run(
            { withContext(Dispatchers.Default) { api.chatsSearch(q) } },
            onError = { e -> _ui.value = ChatsSearchUi(q, error = filesError(e)) },
        ) { hits -> _ui.value = ChatsSearchUi(q, hits = hits) }
    }

    /** Opens the hit's chat over the results, so closing it comes back to them. */
    fun openHit(hit: ChatHit) {
        val u = _ui.value ?: return
        _ui.value = u.copy(error = null)
        val id = hit.general
        if (id != null) {
            wordsFor = chatSession(id) to u.q
            openGeneral(id) { e -> _ui.value = _ui.value?.copy(error = filesError(e)) }
        } else if (hit.session.isNotEmpty()) {
            wordsFor = hit.session to u.q
            openChat(hit.session)
        }
    }

    /** The words that led to [session], once: they go in that chat's own search. */
    fun takeWords(session: String): String? {
        val w = wordsFor ?: return null
        wordsFor = null
        return w.second.takeIf { w.first == session }
    }

    fun close() {
        call.cancel()
        wordsFor = null
        _ui.value = null
    }

    fun clearServerState() = close()
}

/** One call at a time: a newer one (or [cancel]) drops the one before, so only the newest answer or error lands. */
internal class NewestCall(private val scope: CoroutineScope) {
    private var job: Job? = null

    fun <T> run(call: suspend () -> T, onError: (ApiException) -> Unit, onResult: (T) -> Unit) {
        job?.cancel()
        job = scope.launch {
            val r = try {
                call()
            } catch (e: ApiException) {
                ensureActive()   // a dropped call's failure is nobody's business
                onError(e)
                return@launch
            }
            ensureActive()
            onResult(r)
        }
    }

    fun cancel() { job?.cancel() }
}

/** The server says why it refuses a path; the app's usual text for that code is about old server scripts. */
internal fun filesError(e: ApiException): String = if (e.code == Codes.FORBIDDEN) e.message else friendly(e).first

// ---- Paths (relative to the project, "" = the project folder) ----

fun childPath(dir: String, name: String): String = if (dir.isEmpty()) name else "$dir/$name"
fun parentPath(path: String): String = path.substringBeforeLast('/', "")

/** The breadcrumb: each folder's name and path, starting with the project itself. */
fun crumbs(project: String, path: String): List<Pair<String, String>> {
    val out = mutableListOf(project to "")
    if (path.isNotEmpty()) path.split('/').forEach { out += it to childPath(out.last().second, it) }
    return out
}

fun fileSize(bytes: Long): String = when {
    bytes < 1024 -> "$bytes B"
    bytes < 1024 * 1024 -> "${bytes / 1024} KB"
    else -> "${bytes / (1024 * 1024)} MB"
}

// ---- Text ----

/** Every line without its "\n" (a "\r" stays): joining them with "\n" gives [text] back. */
fun fileLines(text: String): List<String> = text.split('\n')

/** Windows line ends all through the file: the editor shows plain ones and saving puts them back. A mix is left as it is. */
fun usesCrlf(text: String): Boolean {
    if ('\n' !in text) return false
    for (i in text.indices) {
        if (text[i] == '\n' && (i == 0 || text[i - 1] != '\r')) return false
        if (text[i] == '\r' && (i == text.lastIndex || text[i + 1] != '\n')) return false
    }
    return true
}

fun toEditor(text: String): String = if (usesCrlf(text)) text.replace("\r\n", "\n") else text
fun fromEditor(text: String, crlf: Boolean): String = if (crlf) text.replace("\r\n", "\n").replace("\n", "\r\n") else text

/** Where line [line] (from 1) starts in [text]; the last line's start when there are fewer. */
fun lineStart(text: String, line: Int): Int {
    var at = 0
    repeat(line - 1) {
        val next = text.indexOf('\n', at)
        if (next < 0) return at
        at = next + 1
    }
    return at
}

/** One row of the viewer; a very long line takes several, and only the [first] shows its number. */
data class CodeRow(val line: Int, val text: String, val first: Boolean)

/** A file ready to show row by row. [columns] = the widest row in monospace cells (an estimate). */
class CodeView(val rows: List<CodeRow>, val columns: Int, val lines: Int)

/** Longest row in characters: a layout can't be wider than some 260,000 pixels, and minified files are one line. */
internal const val ROW_MAX = 1000

fun codeView(text: String): CodeView {
    val all = fileLines(text)
    val lines = if (all.size > 1 && all.last().isEmpty()) all.dropLast(1) else all   // the final newline isn't a line of its own
    val rows = ArrayList<CodeRow>(lines.size)
    var columns = 0
    lines.forEachIndexed { i, raw ->
        val s = raw.removeSuffix("\r").replace("\t", "    ")   // Android draws a tab only a few pixels wide
        var at = 0
        do {
            var end = minOf(at + ROW_MAX, s.length)
            if (end < s.length && s[end - 1].isHighSurrogate()) end--   // don't cut an emoji in half
            val part = s.substring(at, end)
            columns = maxOf(columns, part.length + part.count { it.code >= 0x1100 })   // wide scripts take two cells
            rows += CodeRow(i + 1, part, at == 0)
            at = end
        } while (at < s.length)
    }
    return CodeView(rows, columns, lines.size)
}

// ---- Search ----

/** What the server accepts as a search: one trimmed line of [min] to [SEARCH_MAX] characters, else null. */
fun cleanSearch(text: String, min: Int): String? {
    val q = text.map { if (it.code < 32 || it.code == 127) ' ' else it }.joinToString("").trim()
    return q.takeIf { it.codePointCount(0, it.length) in min..SEARCH_MAX }
}

/** Where [words] occur in [text], left to right and not overlapping. */
fun highlightRanges(text: String, words: String, ignoreCase: Boolean): List<IntRange> {
    if (words.isEmpty()) return emptyList()
    val out = mutableListOf<IntRange>()
    var at = text.indexOf(words, 0, ignoreCase)
    while (at >= 0) {
        out += at until at + words.length
        at = text.indexOf(words, at + words.length, ignoreCase)
    }
    return out
}

/** A transcript's ISO time in epoch seconds; 0 = unknown. */
fun isoSeconds(ts: String): Long = runCatching { Instant.parse(ts).epochSecond }.getOrDefault(0L)
