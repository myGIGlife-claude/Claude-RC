package life.mygig.clauderc.ui.vm

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import life.mygig.clauderc.api.ToolInfo

/*
 * Tool cards and diffs (docs/activity-design.md, parity P4): the pure part (no Android), unit-tested on the JVM.
 * The cards themselves are drawn by the chat screen; this file only decides what they say.
 */

/**
 * What a collapsed tool card shows. [icon] is a key the UI maps to an icon:
 * terminal, file, edit, search, web, agent, todo or tool. [failed] = the tool's result was an error.
 */
data class ToolSummary(val icon: String, val title: String, val subtitle: String, val failed: Boolean)

/** One diff line: [kind] is ' ' (same), '-' (removed), '+' (added) or [HUNK_BREAK] between the edits of a MultiEdit. */
data class DiffLine(val kind: Char, val text: String)

/** [DiffLine.kind] of the empty line [editHunks] puts between two edits of a MultiEdit. */
const val HUNK_BREAK = '@'

/** Above this many lines on either side, [lineDiff] skips the LCS (n*m memory) and shows all old then all new. */
const val DIFF_MAX_LINES = 400

private fun JsonObject.str(key: String): String? = (this[key] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() }

/** First non-blank line, trimmed: a card title is one line. */
private fun oneLine(s: String?): String = s?.lineSequence()?.map { it.trim() }?.firstOrNull { it.isNotEmpty() } ?: ""

private fun baseName(path: String): String = path.trimEnd('/').substringAfterLast('/').ifEmpty { path }

fun toolSummary(tool: ToolInfo): ToolSummary {
    val input = tool.input
    val failed = tool.result?.error == true
    val path = input.str("file_path") ?: input.str("notebook_path") ?: input.str("path")
    fun s(icon: String, title: String, subtitle: String?) = ToolSummary(icon, oneLine(title), oneLine(subtitle), failed)
    fun fileTitle(verb: String) = if (path == null) verb else "$verb ${baseName(path)}"
    return when (tool.name) {
        "Bash" -> s("terminal", input.str("description") ?: "Run command", input.str("command"))
        "BashOutput", "KillShell", "KillBash" -> s("terminal", tool.name, input.str("description"))
        "Read" -> s("file", fileTitle("Read"), path)
        "Edit", "MultiEdit" -> s("edit", fileTitle("Edit"), path)
        "Write" -> s("edit", fileTitle("Write"), path)
        "NotebookEdit" -> s("edit", fileTitle("Edit notebook"), path)
        "Grep" -> s("search", "Search", listOfNotNull(input.str("pattern"), input.str("path")?.let { "in $it" }, input.str("glob")).joinToString(" "))
        "Glob" -> s("search", "Find files", listOfNotNull(input.str("pattern"), input.str("path")?.let { "in $it" }).joinToString(" "))
        "WebFetch" -> s("web", "Fetch", input.str("url"))
        "WebSearch" -> s("web", "Web search", input.str("query"))
        "Task", "Agent" -> s("agent", input.str("description") ?: input.str("subagent_type") ?: "Agent", input.str("subagent_type"))
        "TodoWrite" -> s("todo", "Update tasks", null)
        else -> if (tool.name.startsWith("mcp__")) {
            // mcp__<server>__<tool>
            val rest = tool.name.removePrefix("mcp__")
            val server = rest.substringBefore("__")
            val name = rest.substringAfter("__", rest)
            s("tool", name.ifEmpty { tool.name }, server)
        } else {
            s("tool", tool.name.ifEmpty { "Tool" }, path ?: input.str("description"))
        }
    }
}

/** Lines of a text block; "" is no lines and one trailing newline doesn't make an extra empty line. */
private fun splitLines(s: String): List<String> {
    if (s.isEmpty()) return emptyList()
    val parts = s.split('\n').map { it.removeSuffix("\r") }
    return if (parts.size > 1 && parts.last().isEmpty()) parts.dropLast(1) else parts
}

/**
 * Line diff of [old] to [new] by longest common subsequence; within a change the removed lines come before the added ones.
 * Over [DIFF_MAX_LINES] lines on either side: every old line as '-', then every new line as '+'.
 */
fun lineDiff(old: String, new: String): List<DiffLine> {
    val a = splitLines(old)
    val b = splitLines(new)
    if (a.size > DIFF_MAX_LINES || b.size > DIFF_MAX_LINES) {
        return a.map { DiffLine('-', it) } + b.map { DiffLine('+', it) }
    }
    val n = a.size
    val m = b.size
    // lcs[i * (m + 1) + j] = LCS length of a[i..] and b[j..].
    val lcs = IntArray((n + 1) * (m + 1))
    for (i in n - 1 downTo 0) for (j in m - 1 downTo 0) {
        lcs[i * (m + 1) + j] = if (a[i] == b[j]) lcs[(i + 1) * (m + 1) + j + 1] + 1
        else maxOf(lcs[(i + 1) * (m + 1) + j], lcs[i * (m + 1) + j + 1])
    }
    val out = ArrayList<DiffLine>(n + m)
    var i = 0
    var j = 0
    while (i < n && j < m) {
        when {
            a[i] == b[j] -> { out += DiffLine(' ', a[i]); i++; j++ }
            lcs[(i + 1) * (m + 1) + j] >= lcs[i * (m + 1) + j + 1] -> { out += DiffLine('-', a[i]); i++ }
            else -> { out += DiffLine('+', b[j]); j++ }
        }
    }
    while (i < n) out += DiffLine('-', a[i++])
    while (j < m) out += DiffLine('+', b[j++])
    return out
}

/**
 * The change a tool call made, as Claude asked for it (its input, not the file now): Edit = old_string to new_string;
 * MultiEdit = each edit, with a [HUNK_BREAK] line between them; Write = all of content as '+'. Other tools: empty.
 */
fun editHunks(tool: ToolInfo): List<DiffLine> {
    val input = tool.input
    return when (tool.name) {
        "Edit" -> lineDiff(input.str("old_string") ?: "", input.str("new_string") ?: "")
        "MultiEdit" -> {
            val edits = (input["edits"] as? JsonArray).orEmpty().mapNotNull { it as? JsonObject }
            val out = ArrayList<DiffLine>()
            for (e in edits) {
                val hunk = lineDiff(e.str("old_string") ?: "", e.str("new_string") ?: "")
                if (hunk.isEmpty()) continue
                if (out.isNotEmpty()) out += DiffLine(HUNK_BREAK, "")
                out += hunk
            }
            out
        }
        "Write" -> splitLines(input.str("content") ?: "").map { DiffLine('+', it) }
        else -> emptyList()
    }
}

/** What a line of a unified (git) patch is. */
enum class PatchLine { Added, Removed, Hunk, Header, Context }

private val HEADER_PREFIXES = listOf(
    "diff --git", "index ", "--- ", "+++ ", "---\t", "+++\t", "new file mode", "deleted file mode", "old mode", "new mode",
    "similarity index", "dissimilarity index", "rename from", "rename to", "copy from", "copy to", "Binary files",
)

/**
 * Classifies one patch line. Before the first `@@` of a file ([inHunk] false) the `diff --git`, `index`, `---` and
 * `+++` lines are [PatchLine.Header], never counted as removed/added. Inside a hunk a line starting with `+++` or
 * `---` is a real added/removed line (its text starts with `++` or `--`). `\ No newline at end of file` is a header.
 */
fun patchLineKind(line: String, inHunk: Boolean = false): PatchLine = when {
    line.startsWith("@@") -> PatchLine.Hunk
    line.startsWith("diff --git") -> PatchLine.Header
    line.startsWith("\\") -> PatchLine.Header
    !inHunk && (line == "---" || line == "+++" || HEADER_PREFIXES.any { line.startsWith(it) }) -> PatchLine.Header
    line.startsWith("+") -> PatchLine.Added
    line.startsWith("-") -> PatchLine.Removed
    !inHunk && line.isNotEmpty() && !line.startsWith(" ") -> PatchLine.Header
    else -> PatchLine.Context
}

/** Every line of [patch] with its kind; tracks whether it is inside a hunk (a new `diff --git` ends one). */
fun classifyPatch(patch: String): List<Pair<PatchLine, String>> {
    var inHunk = false
    return splitLines(patch).map { line ->
        if (line.startsWith("diff --git")) inHunk = false
        val kind = patchLineKind(line, inHunk)
        if (kind == PatchLine.Hunk) inHunk = true
        kind to line
    }
}
