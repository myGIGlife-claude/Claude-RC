package life.mygig.clauderc

import kotlinx.serialization.json.Json
import life.mygig.clauderc.api.ToolInfo
import life.mygig.clauderc.ui.vm.DIFF_MAX_LINES
import life.mygig.clauderc.ui.vm.DiffLine
import life.mygig.clauderc.ui.vm.HUNK_BREAK
import life.mygig.clauderc.ui.vm.PatchLine
import life.mygig.clauderc.ui.vm.classifyPatch
import life.mygig.clauderc.ui.vm.editHunks
import life.mygig.clauderc.ui.vm.lineDiff
import life.mygig.clauderc.ui.vm.patchLineKind
import life.mygig.clauderc.ui.vm.toolSummary
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ToolCardsTest {
    private val json = Json { ignoreUnknownKeys = true; coerceInputValues = true }
    private fun tool(s: String): ToolInfo = json.decodeFromString<ToolInfo>(s)

    // --- summaries

    @Test fun bashUsesDescriptionAndFirstCommandLine() {
        val t = toolSummary(tool("""{"name":"Bash","input":{"command":"cd x\nls -la","description":"List files"}}"""))
        assertEquals("terminal", t.icon)
        assertEquals("List files", t.title)
        assertEquals("cd x", t.subtitle)
        assertFalse(t.failed)
    }

    @Test fun bashWithoutDescription() {
        val t = toolSummary(tool("""{"name":"Bash","input":{"command":"make"},"result":{"text":"boom","error":true}}"""))
        assertEquals("Run command", t.title)
        assertEquals("make", t.subtitle)
        assertTrue(t.failed)
    }

    @Test fun fileTools() {
        val read = toolSummary(tool("""{"name":"Read","input":{"file_path":"/a/b/Main.kt"},"result":{"lines":40}}"""))
        assertEquals("file", read.icon)
        assertEquals("Read Main.kt", read.title)
        assertEquals("/a/b/Main.kt", read.subtitle)
        val edit = toolSummary(tool("""{"name":"Edit","input":{"file_path":"/a/x.txt","old_string":"a","new_string":"b"}}"""))
        assertEquals("edit", edit.icon)
        assertEquals("Edit x.txt", edit.title)
        assertEquals("Edit y.txt", toolSummary(tool("""{"name":"MultiEdit","input":{"file_path":"y.txt"}}""")).title)
        assertEquals("Write z.md", toolSummary(tool("""{"name":"Write","input":{"file_path":"/z.md","content":"hi"}}""")).title)
        assertEquals("edit", toolSummary(tool("""{"name":"NotebookEdit","input":{"notebook_path":"/n.ipynb"}}""")).icon)
    }

    @Test fun searchWebAgentTodoMcpAndUnknown() {
        val grep = toolSummary(tool("""{"name":"Grep","input":{"pattern":"foo","path":"src"}}"""))
        assertEquals("search", grep.icon)
        assertEquals("foo in src", grep.subtitle)
        val glob = toolSummary(tool("""{"name":"Glob","input":{"pattern":"**/*.kt"}}"""))
        assertEquals("search", glob.icon)
        assertEquals("**/*.kt", glob.subtitle)
        val fetch = toolSummary(tool("""{"name":"WebFetch","input":{"url":"https://example.com"}}"""))
        assertEquals("web", fetch.icon)
        assertEquals("https://example.com", fetch.subtitle)
        assertEquals("web", toolSummary(tool("""{"name":"WebSearch","input":{"query":"q"}}""")).icon)
        val agent = toolSummary(tool("""{"name":"Task","input":{"description":"Find bugs","subagent_type":"Explore","prompt":"..."}}"""))
        assertEquals("agent", agent.icon)
        assertEquals("Find bugs", agent.title)
        assertEquals("Explore", agent.subtitle)
        assertEquals("agent", toolSummary(tool("""{"name":"Agent","input":{}}""")).icon)
        assertEquals("todo", toolSummary(tool("""{"name":"TodoWrite","input":{}}""")).icon)
        val mcp = toolSummary(tool("""{"name":"mcp__ovh__ovh_request","input":{}}"""))
        assertEquals("tool", mcp.icon)
        assertEquals("ovh_request", mcp.title)
        assertEquals("ovh", mcp.subtitle)
        val other = toolSummary(tool("""{"name":"Mystery"}"""))
        assertEquals("tool", other.icon)
        assertEquals("Mystery", other.title)
        assertEquals("", other.subtitle)
    }

    @Test fun nonStringInputValuesDoNotCrash() {
        val t = toolSummary(tool("""{"name":"Bash","input":{"command":null,"description":42,"edits":[1,2]}}"""))
        assertEquals("42", t.title)
        assertEquals("", t.subtitle)
        assertTrue(editHunks(tool("""{"name":"MultiEdit","input":{"edits":"nope"}}""")).isEmpty())
        assertTrue(editHunks(tool("""{"name":"MultiEdit","input":{"edits":[1,null,"x"]}}""")).isEmpty())
    }

    // --- line diff

    @Test fun insertDeleteChange() {
        assertEquals(listOf(DiffLine(' ', "a"), DiffLine('+', "x"), DiffLine(' ', "b")), lineDiff("a\nb", "a\nx\nb"))
        assertEquals(listOf(DiffLine(' ', "a"), DiffLine('-', "b"), DiffLine(' ', "c")), lineDiff("a\nb\nc", "a\nc"))
        assertEquals(
            listOf(DiffLine(' ', "a"), DiffLine('-', "b"), DiffLine('+', "B"), DiffLine(' ', "c")),
            lineDiff("a\nb\nc", "a\nB\nc"),
        )
    }

    @Test fun emptySidesAndTrailingNewline() {
        assertTrue(lineDiff("", "").isEmpty())
        assertEquals(listOf(DiffLine('+', "x")), lineDiff("", "x\n"))
        assertEquals(listOf(DiffLine('-', "x")), lineDiff("x", ""))
        assertEquals(listOf(DiffLine(' ', "same")), lineDiff("same\n", "same"))
        assertEquals(listOf(DiffLine(' ', "a")), lineDiff("a\r\n", "a\n"))
    }

    @Test fun diffKeepsEveryLineOfBothSides() {
        val old = "1\n2\n3\n4\n5\n6"
        val new = "0\n2\n3\nx\n5\n6\n7"
        val d = lineDiff(old, new)
        assertEquals(old.split('\n'), d.filter { it.kind != '+' }.map { it.text })
        assertEquals(new.split('\n'), d.filter { it.kind != '-' }.map { it.text })
        assertEquals(4, d.count { it.kind == ' ' })
    }

    @Test fun overTheLimitFallsBackToAllOldThenAllNew() {
        val big = (1..DIFF_MAX_LINES + 1).joinToString("\n") { "l$it" }
        val d = lineDiff(big, "l1\nnew")
        assertEquals(DIFF_MAX_LINES + 3, d.size)
        assertTrue(d.take(DIFF_MAX_LINES + 1).all { it.kind == '-' })
        assertEquals(listOf(DiffLine('+', "l1"), DiffLine('+', "new")), d.takeLast(2))
        // At the limit the LCS still runs: l1 is kept as context.
        val atLimit = (1..DIFF_MAX_LINES).joinToString("\n") { "l$it" }
        assertEquals(DiffLine(' ', "l1"), lineDiff(atLimit, "l1\nnew").first())
    }

    // --- edit hunks

    @Test fun editIsOldToNew() {
        val h = editHunks(tool("""{"name":"Edit","input":{"file_path":"f","old_string":"a\nb","new_string":"a\nc"}}"""))
        assertEquals(listOf(DiffLine(' ', "a"), DiffLine('-', "b"), DiffLine('+', "c")), h)
    }

    @Test fun multiEditSeparatesEdits() {
        val h = editHunks(tool("""{"name":"MultiEdit","input":{"edits":[{"old_string":"a","new_string":"b"},{"old_string":"c","new_string":"d"}]}}"""))
        assertEquals(
            listOf(DiffLine('-', "a"), DiffLine('+', "b"), DiffLine(HUNK_BREAK, ""), DiffLine('-', "c"), DiffLine('+', "d")),
            h,
        )
    }

    @Test fun writeIsAllAdded() {
        val h = editHunks(tool("""{"name":"Write","input":{"file_path":"f","content":"one\ntwo\n"}}"""))
        assertEquals(listOf(DiffLine('+', "one"), DiffLine('+', "two")), h)
        assertTrue(editHunks(tool("""{"name":"Bash","input":{"command":"ls"}}""")).isEmpty())
    }

    // --- patch lines

    @Test fun patchLineKinds() {
        assertEquals(PatchLine.Header, patchLineKind("diff --git a/x b/x"))
        assertEquals(PatchLine.Header, patchLineKind("index 1234..5678 100644"))
        assertEquals(PatchLine.Header, patchLineKind("--- a/x"))
        assertEquals(PatchLine.Header, patchLineKind("+++ b/x"))
        assertEquals(PatchLine.Header, patchLineKind("--- /dev/null"))
        assertEquals(PatchLine.Hunk, patchLineKind("@@ -1,2 +1,3 @@ fun x()"))
        assertEquals(PatchLine.Added, patchLineKind("+new", inHunk = true))
        assertEquals(PatchLine.Removed, patchLineKind("-old", inHunk = true))
        assertEquals(PatchLine.Context, patchLineKind(" same", inHunk = true))
        assertEquals(PatchLine.Context, patchLineKind("", inHunk = true))
        assertEquals(PatchLine.Header, patchLineKind("\\ No newline at end of file", inHunk = true))
        // Inside a hunk these are real lines whose text starts with ++ / --.
        assertEquals(PatchLine.Added, patchLineKind("+++counter", inHunk = true))
        assertEquals(PatchLine.Removed, patchLineKind("--- a SQL comment", inHunk = true))
    }

    @Test fun classifyPatchDoesNotCountHeadersAsChanges() {
        val patch = """
            diff --git a/a.txt b/a.txt
            index 1111111..2222222 100644
            --- a/a.txt
            +++ b/a.txt
            @@ -1,3 +1,3 @@
             keep
            --- removed line
            +++ added line
             end
            diff --git a/b.txt b/b.txt
            new file mode 100644
            --- /dev/null
            +++ b/b.txt
            @@ -0,0 +1 @@
            +hello
        """.trimIndent()
        val kinds = classifyPatch(patch).map { it.first }
        assertEquals(2, kinds.count { it == PatchLine.Added })
        assertEquals(1, kinds.count { it == PatchLine.Removed })
        assertEquals(2, kinds.count { it == PatchLine.Hunk })
        assertEquals(2, kinds.count { it == PatchLine.Context })
        assertEquals(8, kinds.count { it == PatchLine.Header })
    }
}
