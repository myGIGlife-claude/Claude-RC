package life.mygig.clauderc.ui.screens

import android.content.ClipData
import android.graphics.Typeface
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Gravity
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.DisableSelection
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import life.mygig.clauderc.api.FileEntry
import life.mygig.clauderc.api.FileHit
import life.mygig.clauderc.ui.MainViewModel
import life.mygig.clauderc.ui.components.CalmDivider
import life.mygig.clauderc.ui.components.Folder
import life.mygig.clauderc.ui.components.InsertDriveFile
import life.mygig.clauderc.ui.components.PillTabs
import life.mygig.clauderc.ui.components.RowChevron
import life.mygig.clauderc.ui.components.groupedShape
import life.mygig.clauderc.ui.plural
import life.mygig.clauderc.ui.vm.CodeView
import life.mygig.clauderc.ui.vm.FileSearch
import life.mygig.clauderc.ui.vm.FilesUi
import life.mygig.clauderc.ui.vm.OpenFile
import life.mygig.clauderc.ui.vm.childPath
import life.mygig.clauderc.ui.vm.crumbs
import life.mygig.clauderc.ui.vm.fileSize
import life.mygig.clauderc.ui.vm.highlightRanges
import life.mygig.clauderc.ui.vm.parentPath
import life.mygig.clauderc.ui.vm.relativeTime

/** A project's files: folders, search, a viewer and a plain text editor. Back goes one step at a time. */
@Composable
fun FilesScreen(vm: MainViewModel) {
    val state by vm.files.ui.collectAsStateWithLifecycle()
    val u = state ?: return
    val file = u.file
    val places = rememberSaveableStateHolder()
    Dialog(onDismissRequest = { vm.files.back() }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        DialogKeyboardFix()
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding().imePadding(), horizontalAlignment = Alignment.CenterHorizontally) {
                if (file != null) {
                    // The whole width: code is what a wide screen is good for.
                    key(file.path, file.line) { FileView(vm, file, Modifier.weight(1f)) }
                } else {
                    TopRow(if (u.search != null) "Search files" else "Files", u.project, onBack = { vm.files.back() }) {
                        if (u.search == null) {
                            IconButton(onClick = { vm.files.openFolder(u.path) }) { Icon(Icons.Filled.Refresh, contentDescription = "Refresh this folder") }
                            IconButton(onClick = { vm.files.openSearch() }) { Icon(Icons.Filled.Search, contentDescription = "Search in this project") }
                        }
                        IconButton(onClick = { vm.files.close() }) { Icon(Icons.Filled.Close, contentDescription = "Close files") }
                    }
                    val body = Modifier.weight(1f).widthIn(max = 720.dp).fillMaxWidth()
                    val search = u.search
                    // Each folder and the results keep their scroll position while a file or another folder is open.
                    places.SaveableStateProvider(if (search != null) "search" else "folder/" + u.path) {
                        if (search != null) SearchPane(vm, search, body) else FolderPane(vm, u, body)
                    }
                }
            }
        }
    }
}

@Composable
private fun TopRow(title: String, subtitle: String, onBack: () -> Unit, actions: @Composable () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(start = 4.dp, end = 8.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") }
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (subtitle.isNotEmpty()) Text(subtitle, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        actions()
    }
}

/** What a pane shows instead of its content. */
@Composable
internal fun PaneNote(text: String, error: Boolean = false, onRetry: (() -> Unit)? = null) {
    Column(Modifier.fillMaxWidth().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(text, style = MaterialTheme.typography.bodyMedium, textAlign = TextAlign.Center, color = if (error) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
        if (onRetry != null) OutlinedButton(onClick = onRetry) { Text("Try again") }
    }
}

@Composable
internal fun PaneLoading(text: String) {
    Row(Modifier.fillMaxWidth().padding(24.dp), horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically) {
        CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
        Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** [text] with every occurrence of [words] marked. */
@Composable
internal fun highlighted(text: String, words: String, ignoreCase: Boolean): AnnotatedString {
    val mark = SpanStyle(background = MaterialTheme.colorScheme.primaryContainer, color = MaterialTheme.colorScheme.onPrimaryContainer, fontWeight = FontWeight.SemiBold)
    return remember(text, words, ignoreCase, mark) {
        buildAnnotatedString {
            append(text)
            highlightRanges(text, words, ignoreCase).forEach { addStyle(mark, it.first, it.last + 1) }
        }
    }
}

// ---- Folder ----

@Composable
private fun FolderPane(vm: MainViewModel, u: FilesUi, modifier: Modifier) {
    Column(modifier) {
        val trail = rememberScrollState()
        LaunchedEffect(u.path, trail.maxValue) { trail.scrollTo(trail.maxValue) }   // the folder you are in stays in sight
        Row(Modifier.fillMaxWidth().horizontalScroll(trail).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            val all = remember(u.project, u.path) { crumbs(u.project, u.path) }
            all.forEachIndexed { i, (name, path) ->
                if (i > 0) Text("/", color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton(onClick = { vm.files.openFolder(path) }, enabled = i < all.lastIndex) { Text(name, maxLines = 1) }
            }
        }
        val list = u.list
        when {
            u.error != null -> PaneNote(u.error, error = true, onRetry = { vm.files.openFolder(u.path) })
            list == null -> PaneLoading("Loading…")
            else -> key(u.path) {
                val now = System.currentTimeMillis() / 1000
                val up = if (u.path.isEmpty()) 0 else 1
                val count = list.entries.size + up
                LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp)) {
                    if (up == 1) item(key = "/up") {
                        EntryRow(0, count, "Up", "", EntryKind.UP, onClick = { vm.files.openFolder(parentPath(u.path)) })
                    }
                    itemsIndexed(list.entries, key = { _, e -> e.name }) { i, e ->
                        EntryRow(i + up, count, e.name, entryLine(e, now), if (e.dir) EntryKind.FOLDER else if (e.secret) EntryKind.SECRET else EntryKind.FILE) {
                            val path = childPath(u.path, e.name)
                            if (e.dir) vm.files.openFolder(path) else vm.files.openFile(path)
                        }
                    }
                    if (list.entries.isEmpty()) item(key = "/empty") { PaneNote("This folder is empty.") }
                    if (list.cut) item(key = "/cut") { PaneNote("Only the first ${list.entries.size} are listed. Search finds the others.") }
                }
            }
        }
    }
}

private enum class EntryKind(val spoken: String) { UP("Go to the parent folder"), FOLDER("Open folder"), FILE("Open file"), SECRET("") }

private fun entryLine(e: FileEntry, now: Long): String = when {
    e.secret && !e.dir -> "Not shown: it may hold secrets"
    else -> listOf(if (e.dir) "" else fileSize(e.size), relativeTime(e.mtime, now)).filter { it.isNotEmpty() }.joinToString(" · ")
}

@Composable
private fun EntryRow(index: Int, count: Int, name: String, line: String, kind: EntryKind, onClick: () -> Unit) {
    Surface(Modifier.fillMaxWidth(), shape = groupedShape(index, count), color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Column {
            if (index > 0) CalmDivider()
            Row(
                Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}
                    .then(if (kind == EntryKind.SECRET) Modifier else Modifier.clickable(onClickLabel = kind.spoken, role = Role.Button, onClick = onClick))
                    .heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                val (icon, tint) = when (kind) {
                    EntryKind.UP, EntryKind.FOLDER -> Icons.Filled.Folder to MaterialTheme.colorScheme.primary
                    EntryKind.FILE -> Icons.Filled.InsertDriveFile to MaterialTheme.colorScheme.onSurfaceVariant
                    EntryKind.SECRET -> Icons.Filled.Lock to MaterialTheme.colorScheme.onSurfaceVariant
                }
                Icon(icon, contentDescription = null, tint = tint)
                Column(Modifier.weight(1f)) {
                    Text(
                        name, style = MaterialTheme.typography.bodyLarge, maxLines = 2, overflow = TextOverflow.Ellipsis,
                        color = if (kind == EntryKind.SECRET) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
                    )
                    if (line.isNotEmpty()) Text(line, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                if (kind == EntryKind.FOLDER) RowChevron()
            }
        }
    }
}

// ---- Search ----

/** One search field for this screen and Search all chats: searches when the keyboard's search key is pressed. */
@Composable
internal fun SearchField(text: String, onText: (String) -> Unit, placeholder: String, takeFocus: Boolean, onSearch: () -> Unit) {
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(Unit) { if (takeFocus) focus.requestFocus() }
    val go = { keyboard?.hide(); onSearch() }   // the results need the room
    OutlinedTextField(
        value = text, onValueChange = onText, singleLine = true, placeholder = { Text(placeholder) },
        keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Search),
        keyboardActions = KeyboardActions(onSearch = { go() }),
        trailingIcon = { IconButton(onClick = go, enabled = text.isNotBlank()) { Icon(Icons.Filled.Search, contentDescription = "Search") } },
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).focusRequester(focus),
    )
}

@Composable
private fun SearchPane(vm: MainViewModel, s: FileSearch, modifier: Modifier) {
    var text by rememberSaveable { mutableStateOf(s.q) }
    var kind by rememberSaveable { mutableIntStateOf(if (s.byText) 1 else 0) }
    Column(modifier) {
        SearchField(text, { text = it }, if (kind == 0) "File name" else "Text in files", takeFocus = s.q.isEmpty()) { vm.files.search(text, kind == 1) }
        PillTabs(listOf("Names", "Text"), kind, { kind = it; vm.files.search(text, it == 1) }, Modifier.padding(horizontal = 16.dp))
        val found = s.hits
        when {
            s.error != null -> PaneNote(s.error, error = true, onRetry = { vm.files.search(text, kind == 1) })
            s.loading -> PaneLoading("Searching…")
            found == null -> PaneNote("Upper and lower case matter. Secret files and build folders are skipped.")
            found.hits.isEmpty() -> PaneNote(if (found.cut) "Nothing found in the time allowed. Try other words." else "Nothing found for “${s.q}”. Upper and lower case matter.")
            else -> LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp)) {
                itemsIndexed(found.hits) { i, h -> HitRow(i, found.hits.size, h, s.q) { vm.files.openFile(h.path, h.line) } }
                if (found.cut) item { PaneNote("There may be more: only the first ${found.hits.size} are shown.") }
            }
        }
    }
}

@Composable
private fun HitRow(index: Int, count: Int, h: FileHit, words: String, onClick: () -> Unit) {
    Surface(Modifier.fillMaxWidth(), shape = groupedShape(index, count), color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Column {
            if (index > 0) CalmDivider()
            Column(
                Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.clickable(onClickLabel = "Open file", role = Role.Button, onClick = onClick)
                    .heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
            ) {
                val name = h.path.substringAfterLast('/')
                Text(
                    if (h.line == 0) highlighted(name, words, ignoreCase = false) else AnnotatedString(name),
                    style = MaterialTheme.typography.bodyLarge, maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
                val place = listOf(parentPath(h.path), if (h.line > 0) "line ${h.line}" else "").filter { it.isNotEmpty() }.joinToString(" · ")
                if (place.isNotEmpty()) Text(place, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (h.text.isNotEmpty()) Text(highlighted(h.text, words, ignoreCase = false), fontFamily = FontFamily.Monospace, fontSize = 12.sp, maxLines = 3, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

// ---- One file ----

@Composable
private fun FileView(vm: MainViewModel, f: OpenFile, modifier: Modifier) {
    val dirty by vm.files.dirty.collectAsStateWithLifecycle()
    val content = f.content
    val view = f.view
    // Opens a little above the line asked for, so it has some context.
    val list = rememberLazyListState()
    var landed by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(view != null) {
        if (view == null || landed) return@LaunchedEffect
        landed = true
        val at = if (f.line > 0) view.rows.indexOfFirst { it.line == f.line } else -1
        if (at > 3) list.scrollToItem(at - 3)
    }
    val size = content?.let { fileSize(it.size) + if (!it.binary && view != null && !it.cut) " · " + plural(view.lines, "line", "lines") else "" }
    TopRow(f.path.substringAfterLast('/'), listOfNotNull(parentPath(f.path).ifEmpty { null }, size).joinToString(" · "), onBack = { vm.files.back() }) {
        if (f.editing) Button(onClick = { vm.files.save() }, enabled = dirty && !f.busy) { Text(if (f.busy) "Working…" else "Save") }
        else if (f.editable) TextButton(onClick = { vm.files.startEdit(view?.rows?.getOrNull(list.firstVisibleItemIndex)?.line ?: 1) }) { Text("Edit") }
    }
    if (content != null && f.error != null) Text(
        f.error, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.error,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
    )
    if (content?.cut == true && !content.binary) Text(
        "Too long to show in full: this is the first 512 KB. It can't be edited here.",
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
    )
    Box(modifier.fillMaxWidth()) {
        when {
            content == null || view == null ->
                if (f.error != null) PaneNote(f.error, error = true, onRetry = { vm.files.openFile(f.path, f.line) }) else PaneLoading("Loading…")
            f.editing -> Editor(vm, enabled = !f.busy)
            content.binary -> PaneNote("This isn't a text file, so it can't be shown here.")
            content.text.isEmpty() -> PaneNote("This file is empty.")
            else -> CodeRows(view, list, f.line)
        }
    }
    if (f.changed) ChangedDialog(vm)
    if (f.askLeave) AlertDialog(
        onDismissRequest = { vm.files.keepEditing() },
        title = { Text("Discard your changes?") },
        text = { Text("What you typed isn't saved on the server.") },
        confirmButton = { TextButton(onClick = { vm.files.discard() }) { Text("Discard", color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(onClick = { vm.files.keepEditing() }) { Text("Keep editing") } },
    )
}

/** Somebody (Claude, most likely) saved the file after it was opened. The typed text stays until the owner says otherwise. */
@Composable
private fun ChangedDialog(vm: MainViewModel) {
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    var note by remember { mutableStateOf<String?>(null) }
    AlertDialog(
        onDismissRequest = { vm.files.keepEditing() },
        title = { Text("The file changed on the server") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("It was saved there after you opened it, so your version wasn't saved. Reload shows the server's version and drops yours: copy your text first if you need it.")
                TextButton(onClick = {
                    scope.launch {
                        note = try {
                            clipboard.setClipEntry(ClipEntry(ClipData.newPlainText("file text", vm.files.draft)))
                            "Copied"
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {   // Android's clipboard holds about 1 MB
                            "Too long for the clipboard. Tap Keep editing and copy it in parts."
                        }
                    }
                }) { Text("Copy my text") }
                note?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
        },
        confirmButton = { TextButton(onClick = { vm.files.reload() }) { Text("Reload") } },
        dismissButton = { TextButton(onClick = { vm.files.keepEditing() }) { Text("Keep editing") } },
    )
}

/** The text row by row, so only what is on screen is laid out; the rows scroll sideways together. */
@Composable
private fun CodeRows(view: CodeView, list: androidx.compose.foundation.lazy.LazyListState, target: Int) {
    val style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace, fontSize = 13.sp, lineHeight = 19.sp)
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val cell = remember(measurer, style, density) { with(density) { (measurer.measure("0".repeat(50), style).size.width / 50f).toDp() } }
    val gutter = cell * view.lines.toString().length
    BoxWithConstraints(Modifier.fillMaxSize()) {
        // 12 dp on both sides and between the number and the text.
        val width = maxOf(maxWidth, gutter + cell * (view.columns + 1) + 36.dp)
        Box(Modifier.fillMaxSize().horizontalScroll(rememberScrollState())) {
            SelectionContainer {
                LazyColumn(Modifier.width(width).fillMaxHeight(), state = list, contentPadding = PaddingValues(vertical = 8.dp)) {
                    itemsIndexed(view.rows) { _, row ->
                        Row(
                            Modifier.fillMaxWidth().background(if (target > 0 && row.line == target) MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.5f) else Color.Transparent)
                                .padding(horizontal = 12.dp),
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            DisableSelection {
                                Text(if (row.first) row.line.toString() else "", Modifier.width(gutter + 1.dp), style = style, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.End, maxLines = 1, softWrap = false)
                            }
                            Text(row.text.ifEmpty { " " }, style = style, color = MaterialTheme.colorScheme.onSurface, maxLines = 1, softWrap = false)
                        }
                    }
                }
            }
        }
    }
}

/**
 * Android's own EditText: it lays out only the paragraph being typed, where a Compose text field would lay out all
 * 512 KB on every key. It never saves its text into the instance state (that has a size limit): [FilesController.draft]
 * has it, so a rotated or unfolded screen starts from there.
 */
@Composable
private fun Editor(vm: MainViewModel, enabled: Boolean) {
    val textColor = MaterialTheme.colorScheme.onSurface.toArgb()
    val padding = with(LocalDensity.current) { 12.dp.roundToPx() }
    AndroidView(
        factory = { context ->
            EditText(context).apply {
                isSaveEnabled = false
                background = null
                gravity = Gravity.TOP or Gravity.START
                typeface = Typeface.MONOSPACE
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                setPadding(padding, padding, padding, padding)
                inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
                typeface = Typeface.MONOSPACE   // setting the input type may reset it
                imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
                importantForAutofill = android.view.View.IMPORTANT_FOR_AUTOFILL_NO
                setHorizontallyScrolling(true)
                isVerticalScrollBarEnabled = true
                setText(vm.files.draft)
                setSelection(vm.files.cursor.coerceIn(0, text.length))
                addTextChangedListener(object : TextWatcher {
                    override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                    override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                    override fun afterTextChanged(s: Editable?) { vm.files.onTyped(s?.toString().orEmpty()) }
                })
                requestFocus()
            }
        },
        modifier = Modifier.fillMaxSize(),
        onRelease = { vm.files.cursor = it.selectionStart.coerceAtLeast(0) },
        update = { it.setTextColor(textColor); it.isEnabled = enabled },
    )
}
