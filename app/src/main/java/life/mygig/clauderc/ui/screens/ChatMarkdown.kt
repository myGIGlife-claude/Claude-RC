package life.mygig.clauderc.ui.screens

import android.content.ClipData
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CollectionInfo
import androidx.compose.ui.semantics.CollectionItemInfo
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.collectionInfo
import androidx.compose.ui.semantics.collectionItemInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.Hyphens
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

// ---------------------------------------------------------------------------------------------------------------------
// Pure parser: a reply's text cut into blocks (prose, headings, code, tables). Nothing is ever dropped or reordered: every block
// keeps the exact source lines it came from (Segment.raw), and the raws joined give back the input (line ends as \n).
// ---------------------------------------------------------------------------------------------------------------------

/** One piece of a chat message. */
sealed interface Block {
    /** Code or commands: [code] is exactly what Copy puts on the clipboard (no fences, no "$ " prompts, no trailing blank lines). */
    data class Code(val lang: String, val code: String) : Block
    /** Anything else; inline marks (**bold**, `code`, links) are left for [linkify]. */
    data class Text(val text: String) : Block
    /** A "# ", "## " or "### " line. */
    data class Heading(val level: Int, val text: String) : Block
    /** A pipe table; one entry in [aligns] per column. [rows] hold every cell as written: use [cells] to show a row. */
    data class Table(val header: List<String>, val aligns: List<CellAlign>, val rows: List<List<String>>) : Block {
        /** [row] with exactly one cell per column: missing cells empty, extra ones left out. */
        fun cells(row: List<String>): List<String> = List(aligns.size) { row.getOrElse(it) { "" } }
    }
}

enum class CellAlign { Start, Center, End }

/** A block plus the exact source lines it was made from. */
internal data class Segment(val block: Block, val raw: String)

fun parseBlocks(text: String): List<Block> = parseSegments(text).map { it.block }

/** \r\n and lone \r become \n: the parser (and the property that raws rejoin to the input) works on this form. */
internal fun normalizeNewlines(text: String): String = text.replace("\r\n", "\n").replace('\r', '\n')

private val FENCE_OPEN = Regex("""^([ \t]*)(`{3,}|~{3,})(.*)$""")
private val HEADING = Regex("""^(#{1,3}) +(\S.*)$""")
private val LIST_ITEM = Regex("""^[ \t]*([-*+•]|\d{1,3}[.)])[ \t]+\S.*$""")
private val PROMPT = Regex("""^[ \t]*\$ """)
// "! command": what the user types into a Claude session to run a command there. Copy keeps the "! " (that is what gets pasted).
private val BANG = Regex("""^[ \t]*! \S""")
private val BANG_TICK = Regex("""^[ \t]*(?:[-*+•][ \t]+)?`(! [^`\n]+)`[ \t]*$""")
private fun bangText(line: String): String? = BANG_TICK.matchEntire(line)?.groupValues?.get(1) ?: if (BANG.containsMatchIn(line)) line.trim() else null
private val SHELLS = setOf("shell", "sh", "bash", "zsh", "console", "terminal", "shell-session", "fish", "powershell", "ps", "cmd", "bat")

internal fun parseSegments(input: String): List<Segment> {
    val text = normalizeNewlines(input)
    if (text.isEmpty()) return emptyList()
    val lines = text.split("\n")
    val n = lines.size
    val out = mutableListOf<Segment>()
    // Source of lines [a, b): the newline after line b-1 belongs to this segment unless b-1 is the last line.
    fun raw(a: Int, b: Int) = lines.subList(a, b).joinToString("\n") + if (b < n) "\n" else ""
    var textStart = -1
    fun flushText(upTo: Int) {
        if (textStart >= 0 && textStart < upTo) out += Segment(Block.Text(lines.subList(textStart, upTo).joinToString("\n")), raw(textStart, upTo))
        textStart = -1
    }
    var i = 0
    while (i < n) {
        val line = lines[i]
        // Fenced code (``` or ~~~, any indent so fences inside list items count). Unclosed = code until the end.
        val open = FENCE_OPEN.matchEntire(line)
        if (open != null && !(open.groupValues[2][0] == '`' && open.groupValues[3].contains('`'))) {
            val indent = indentWidth(open.groupValues[1])
            val fence = open.groupValues[2]
            val close = Regex("^[ \\t]*" + fence[0] + "{" + fence.length + ",}[ \\t]*$")
            var j = i + 1
            while (j < n && !close.matches(lines[j])) j++
            val body = lines.subList(i + 1, j).map { stripIndent(it, indent) }
            val end = if (j < n) j + 1 else n
            flushText(i)
            out += Segment(Block.Code(fenceLang(open.groupValues[3]), trimCode(body)), raw(i, end))
            i = end
            continue
        }
        // A run of "! command" lines (or a line that is just `! command` in backticks).
        if (bangText(line) != null) {
            var j = i
            while (j < n && bangText(lines[j]) != null) j++
            flushText(i)
            out += Segment(Block.Code("shell", trimCode((i until j).map { bangText(lines[it])!! })), raw(i, j))
            i = j
            continue
        }
        // A run of "$ command" lines.
        if (PROMPT.containsMatchIn(line)) {
            var j = i
            while (j < n && PROMPT.containsMatchIn(lines[j])) j++
            flushText(i)
            out += Segment(Block.Code("shell", trimCode(lines.subList(i, j).map { it.replaceFirst(PROMPT, "") })), raw(i, j))
            i = j
            continue
        }
        val h = HEADING.matchEntire(line)
        if (h != null) {
            flushText(i)
            out += Segment(Block.Heading(h.groupValues[1].length, h.groupValues[2].trimEnd()), raw(i, i + 1))
            i++
            continue
        }
        val indented = indentedCodeEnd(lines, i)
        if (indented > i) {
            val body = lines.subList(i, indented)
            val strip = body.filter { it.isNotBlank() }.minOf { indentWidth(it.takeWhile { c -> c == ' ' || c == '\t' }) }
            flushText(i)
            out += Segment(Block.Code("", trimCode(body.map { stripIndent(it, strip) })), raw(i, indented))
            i = indented
            continue
        }
        val table = tableAt(lines, i)
        if (table != null) {
            val end = i + 2 + table.rows.size   // header, delimiter row, body
            flushText(i)
            out += Segment(table, raw(i, end))
            i = end
            continue
        }
        if (textStart < 0) textStart = i
        i++
    }
    flushText(n)
    return out
}

/**
 * Where an indented (4+ spaces) code block starting at [i] ends, or [i] when it isn't one. Conservative: it needs a blank line
 * before it, the paragraph before must not be a list (that would be a list continuation), no line in it may look like a
 * list item, and it must end at a blank line or the end of the message (else it is a wrapped paragraph).
 */
private fun indentedCodeEnd(lines: List<String>, i: Int): Int {
    fun isIndented(l: String) = l.isNotBlank() && indentWidth(l.takeWhile { it == ' ' || it == '\t' }) >= 4
    if (!isIndented(lines[i]) || i == 0 || lines[i - 1].isNotBlank()) return i
    // The paragraph before the blank line(s): any list item or indented line in it means we're inside a list.
    var p = i - 1
    while (p >= 0 && lines[p].isBlank()) p--
    while (p >= 0 && lines[p].isNotBlank()) {
        if (LIST_ITEM.matches(lines[p]) || isIndented(lines[p])) return i
        p--
    }
    var j = i
    var lastCode = i
    while (j < lines.size && (lines[j].isBlank() || isIndented(lines[j]))) {
        if (lines[j].isNotBlank()) {
            if (LIST_ITEM.matches(lines[j])) return i
            lastCode = j
        }
        j++
    }
    // Followed straight by a non-indented line: not code.
    if (lastCode + 1 < lines.size && lines[lastCode + 1].isNotBlank()) return i
    return lastCode + 1
}

/** More columns than this stay text: nobody reads such a table on a phone, and its width could overflow the layout. */
private const val MAX_TABLE_COLUMNS = 50

/**
 * The table whose header is line [i], or null. It needs a delimiter row (|---|:-:|) right below with as many cells as the header.
 * The body runs to the first line without a pipe or that starts something else (code, a command, a heading, a list item).
 */
private fun tableAt(lines: List<String>, i: Int): Block.Table? {
    if (i + 1 >= lines.size || '|' !in lines[i]) return null
    val aligns = delimiterAligns(lines[i + 1]) ?: return null
    val header = splitRow(lines[i])
    if (header.size != aligns.size || header.size > MAX_TABLE_COLUMNS) return null
    val rows = lines.subList(i + 2, lines.size).takeWhile { isTableRow(it) }.map { splitRow(it) }
    return Block.Table(header, aligns, rows)
}

private fun isTableRow(line: String): Boolean = '|' in line && !FENCE_OPEN.matches(line) && !HEADING.matches(line) &&
    bangText(line) == null && !PROMPT.containsMatchIn(line) && !LIST_ITEM.matches(line)

/** The columns' alignment when [line] is a delimiter row ("| --- | :-: |"), else null. */
private fun delimiterAligns(line: String): List<CellAlign>? {
    if ('|' !in line || line.any { it !in "|:- \t" }) return null
    return splitRow(line).map { cell ->
        val dashes = cell.removePrefix(":").removeSuffix(":")
        if (dashes.isEmpty() || dashes.any { it != '-' }) return null
        when {
            !cell.endsWith(':') -> CellAlign.Start
            cell.startsWith(':') -> CellAlign.Center
            else -> CellAlign.End
        }
    }
}

/** A table line's cells, trimmed. The outer pipes are optional; "\|" is a plain pipe, and pipes inside `code` don't split. */
internal fun splitRow(line: String): List<String> {
    val s = line.trim()
    val cells = mutableListOf<String>()
    val cell = StringBuilder()
    val unclosed = mutableSetOf<Int>()   // backtick runs of these lengths have no partner further on: don't search again
    var open = false   // is there a cell after the last pipe?
    var i = if (s.startsWith('|')) 1 else 0
    while (i < s.length) {
        if (s[i] == '|') {
            cells.add(cell.toString().trim())
            cell.setLength(0)
            open = false
            i++
            continue
        }
        open = true
        if (s.startsWith("\\|", i)) {
            cell.append('|')
            i += 2
        } else if (s[i] == '`') {
            val run = tickRunEnd(s, i)
            val ticks = run - i
            val close = if (ticks in unclosed) -1 else codeSpanEnd(s, run, ticks)
            if (close < 0) unclosed.add(ticks)
            val end = if (close < 0) run else close
            cell.append(s.substring(i, end).replace("\\|", "|"))
            i = end
        } else {
            cell.append(s[i])
            i++
        }
    }
    if (open) cells.add(cell.toString().trim())
    return cells
}

private fun tickRunEnd(s: String, from: Int): Int {
    var e = from
    while (e < s.length && s[e] == '`') e++
    return e
}

/** Just after the next run of exactly [ticks] backticks, or -1. */
private fun codeSpanEnd(s: String, from: Int, ticks: Int): Int {
    var i = s.indexOf('`', from)
    while (i >= 0) {
        val e = tickRunEnd(s, i)
        if (e - i == ticks) return e
        i = s.indexOf('`', e)
    }
    return -1
}

/** The text with each table as spoken sentences: one per row, cells separated by commas (a pause instead of run-together words). */
internal fun tablesForSpeech(text: String): String {
    if ('|' !in text) return text
    return parseSegments(text).joinToString("") { seg ->
        val t = seg.block
        if (t is Block.Table) (listOf(t.header) + t.rows).joinToString("") { spokenRow(t.cells(it)) } else seg.raw
    }
}

private fun spokenRow(cells: List<String>): String {
    val said = cells.filter { it.isNotEmpty() }.joinToString(", ")
    return if (said.isEmpty() || said.last() in ".!?") said + "\n" else "$said.\n"
}

/** Columns of leading whitespace (a tab counts as 4). */
private fun indentWidth(ws: String) = ws.sumOf { if (it == '\t') 4L else 1L }.toInt()

/** Removes up to [cols] columns of leading whitespace. */
private fun stripIndent(line: String, cols: Int): String {
    var w = 0
    var k = 0
    while (k < line.length && w < cols && (line[k] == ' ' || line[k] == '\t')) { w += if (line[k] == '\t') 4 else 1; k++ }
    return line.substring(k)
}

/** Lines joined, trailing blank lines (and trailing spaces of the last line) dropped. */
private fun trimCode(lines: List<String>): String = lines.dropLastWhile { it.isBlank() }.joinToString("\n").trimEnd()

/** "kotlin", "bash title=x" -> "bash", "{.python}" -> "python". */
private fun fenceLang(info: String): String = info.trim().split(Regex("\\s+")).first().trim('{', '}', '.').lowercase()

/** The header label of a code box: a single short shell line is a "Command"; a named language shows its name. */
fun codeLabel(lang: String, code: String): String {
    val shellish = lang.isEmpty() || lang in SHELLS
    return when {
        shellish && !code.contains('\n') && code.length <= 200 -> "Command"
        lang.isEmpty() -> "Code"
        else -> lang
    }
}

/** "- item" / "* item" lines shown with a bullet (display only). */
internal fun bulletize(text: String): String = text.lines().joinToString("\n") { l ->
    val m = Regex("""^([ \t]*)[-*+] (.*)$""").matchEntire(l)
    if (m != null) m.groupValues[1] + "• " + m.groupValues[2] else l
}

// ---------------------------------------------------------------------------------------------------------------------
// Attached files: the composer adds " [attached: /path/name.png]" to a message. Shown as chips with the file name only.
// ---------------------------------------------------------------------------------------------------------------------

private val ATTACHED = Regex("""[ \t]*\[attached: ([^\]\n]+)\]""")

/** The message text without its attachment tokens, and the attached files' names in order. */
data class Attachments(val text: String, val names: List<String>)

fun splitAttachments(text: String): Attachments {
    val names = ATTACHED.findAll(text).map { m ->
        val path = m.groupValues[1].trim()
        path.trimEnd('/').substringAfterLast('/').ifEmpty { path }
    }.toList()
    if (names.isEmpty()) return Attachments(text, emptyList())
    return Attachments(ATTACHED.replace(text, "").trim(), names)
}

/** Consecutive "$ command" or "! command" lines (after fences are gone), spoken as "(code)". */
internal val COMMAND_RUN_RE = Regex("""(?m)^[ \t]*(?:\$|!) .*(?:\n[ \t]*(?:\$|!) .*)*""")

// ---------------------------------------------------------------------------------------------------------------------
// Rendering
// ---------------------------------------------------------------------------------------------------------------------

/** A message's blocks, one under the other. Prose is selectable and keeps links/bold via [linkify]. */
@Composable
fun MessageBlocks(blocks: List<Block>, modifier: Modifier = Modifier) {
    Column(modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        blocks.forEach { b ->
            when (b) {
                is Block.Code -> CodeBlock(b.lang, b.code)
                is Block.Table -> TableBlock(b)
                is Block.Heading -> SelectionContainer {
                    Text(
                        linkify(b.text), modifier = Modifier.semantics { heading() }, fontWeight = FontWeight.SemiBold,
                        style = when (b.level) { 1 -> MaterialTheme.typography.titleLarge; 2 -> MaterialTheme.typography.titleMedium; else -> MaterialTheme.typography.titleSmall },
                    )
                }
                is Block.Text -> {
                    val shown = remember(b.text) { bulletize(b.text.trim('\n')) }
                    if (shown.isNotBlank()) SelectionContainer { Text(linkify(shown), style = MaterialTheme.typography.bodyLarge) }
                }
            }
        }
    }
}

/**
 * A table that scrolls sideways. Each column is as wide as its longest cell up to a limit, then its text wraps; the limit grows
 * with the font size but stays narrower than a phone's chat bubble, so any one column can be read without scrolling.
 */
@Composable
private fun TableBlock(table: Block.Table) {
    val scheme = MaterialTheme.colorScheme
    val cols = table.aligns.size
    val lines = remember(table) { listOf(table.header) + table.rows.map { table.cells(it) } }
    val maxColumn = (200f * LocalDensity.current.fontScale).coerceIn(200f, 260f).dp
    Surface(shape = RoundedCornerShape(14.dp), color = scheme.surfaceContainerLow, contentColor = scheme.onSurface, border = BorderStroke(1.dp, scheme.outlineVariant)) {
        SelectionContainer {
            Layout(
                content = {
                    lines.forEachIndexed { r, row ->
                        row.forEachIndexed { c, cell ->
                            Text(
                                linkify(cell),
                                // TalkBack: says the row and column, and header cells are headings.
                                modifier = Modifier.semantics {
                                    collectionItemInfo = CollectionItemInfo(r, 1, c, 1)
                                    if (r == 0) heading()
                                }.padding(horizontal = 12.dp, vertical = 8.dp),
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = if (r == 0) FontWeight.Bold else null,
                                textAlign = when (table.aligns[c]) {
                                    CellAlign.Start -> TextAlign.Start
                                    CellAlign.Center -> TextAlign.Center
                                    CellAlign.End -> TextAlign.End
                                },
                            )
                        }
                    }
                    // The lines between rows; the one under the header is stronger.
                    for (r in 1 until lines.size) Box(Modifier.background(if (r == 1) scheme.outline else scheme.outlineVariant))
                },
                modifier = Modifier.horizontalScroll(rememberScrollState()).semantics { collectionInfo = CollectionInfo(lines.size, cols) },
            ) { measurables, _ ->
                val widths = List(cols) { c ->
                    lines.indices.maxOf { r -> measurables[r * cols + c].maxIntrinsicWidth(Constraints.Infinity) }.coerceIn(48.dp.roundToPx(), maxColumn.roundToPx())
                }
                val total = widths.sum()
                val rule = 1.dp.roundToPx().coerceAtLeast(1)
                val cells = List(lines.size * cols) { measurables[it].measure(Constraints.fixedWidth(widths[it % cols])) }
                val rules = List(lines.size - 1) { measurables[cells.size + it].measure(Constraints.fixed(total, rule)) }
                val heights = lines.indices.map { r -> (0 until cols).maxOf { c -> cells[r * cols + c].height } }
                layout(total, heights.sum() + rule * rules.size) {
                    var y = 0
                    heights.forEachIndexed { r, height ->
                        var x = 0
                        for (c in 0 until cols) {
                            cells[r * cols + c].placeRelative(x, y)
                            x += widths[c]
                        }
                        y += height
                        if (r < rules.size) {
                            rules[r].placeRelative(0, y)
                            y += rule
                        }
                    }
                }
            }
        }
    }
}

/** [code] with its colors; the text itself is untouched. */
private fun coloredCode(code: String, lang: String, dark: Boolean): AnnotatedString = buildAnnotatedString {
    append(code)
    codeSpans(code, lang).forEach { addStyle(SpanStyle(color = Color(codeColor(it.kind, dark))), it.start, it.end) }
}

/** Code or a command in its own box with a "Copy" button that copies exactly the code. */
@Composable
fun CodeBlock(lang: String, code: String, modifier: Modifier = Modifier) {
    val scheme = MaterialTheme.colorScheme
    val dark = scheme.surface.luminance() < 0.5f
    val shape = RoundedCornerShape(14.dp)
    val label = remember(lang, code) { codeLabel(lang, code) }
    val colored = remember(code, lang, dark) { coloredCode(code, lang, dark) }
    Surface(
        shape = shape, color = scheme.surfaceContainerHighest, modifier = modifier.fillMaxWidth(),
        border = if (dark) BorderStroke(1.dp, scheme.outlineVariant) else null,   // a thin edge so the box reads on a dark bubble
    ) {
        Column {
            Row(Modifier.fillMaxWidth().padding(start = 14.dp, end = 6.dp, top = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    label.uppercase(), modifier = Modifier.weight(1f),
                    style = MaterialTheme.typography.labelSmall.copy(letterSpacing = 1.1.sp, fontWeight = FontWeight.SemiBold),
                    color = scheme.onSurfaceVariant, maxLines = 1,
                )
                CopyButton(code, what = label.lowercase(), tonal = true)
            }
            SelectionContainer {
                Text(
                    colored,
                    modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 14.dp, bottom = 14.dp, top = 2.dp),
                    style = MaterialTheme.typography.bodyMedium.copy(
                        fontFamily = FontFamily.Monospace, fontSize = 13.sp, lineHeight = 19.sp,
                        lineBreak = LineBreak.Simple, hyphens = Hyphens.None,   // wrap anywhere a long path or URL must break; never hyphenate code
                    ),
                    color = scheme.onSurface, softWrap = true,
                )
            }
        }
    }
}

/** A word button "Copy" that becomes "Copied" for 1.5 s; [tonal] = filled tonal pill, else a plain text button. */
@Composable
fun CopyButton(text: String, what: String, tonal: Boolean, modifier: Modifier = Modifier) {
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) { if (copied) { delay(1500); copied = false } }
    val onClick: () -> Unit = {
        scope.launch {
            clipboard.setClipEntry(ClipEntry(ClipData.newPlainText(what, text)))
            copied = true
        }
    }
    val a11y = Modifier.semantics {
        contentDescription = if (copied) "Copied $what" else "Copy $what"
        if (copied) stateDescription = "Copied"
        liveRegion = LiveRegionMode.Polite
    }
    val label = if (copied) "Copied" else "Copy"
    if (tonal) {
        FilledTonalButton(onClick = onClick, modifier = modifier.then(a11y), contentPadding = PaddingValues(horizontal = 16.dp)) { Text(label, style = MaterialTheme.typography.labelLarge) }
    } else {
        TextButton(onClick = onClick, modifier = modifier.then(a11y)) { Text(label, style = MaterialTheme.typography.labelLarge) }
    }
}

/** Attached files as small muted pills ("📎 name.png"). */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
fun AttachmentChips(names: List<String>, modifier: Modifier = Modifier) {
    FlowRow(modifier, horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        names.forEach { name ->
            Surface(shape = RoundedCornerShape(50), color = MaterialTheme.colorScheme.surfaceContainerHighest) {
                Text(
                    "📎 $name", maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp).semantics { contentDescription = "Attached file $name" },
                )
            }
        }
    }
}
