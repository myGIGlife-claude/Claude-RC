package life.mygig.clauderc

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import life.mygig.clauderc.api.ApiException
import life.mygig.clauderc.api.ChatHits
import life.mygig.clauderc.api.Codes
import life.mygig.clauderc.api.FILE_CHANGED
import life.mygig.clauderc.api.FileHits
import life.mygig.clauderc.api.FileList
import life.mygig.clauderc.api.FileSaved
import life.mygig.clauderc.api.FileText
import life.mygig.clauderc.api.chatsSearchInput
import life.mygig.clauderc.api.coalescable
import life.mygig.clauderc.api.fileSearchInput
import life.mygig.clauderc.api.pathInput
import life.mygig.clauderc.api.writeInput
import life.mygig.clauderc.ui.vm.NewestCall
import life.mygig.clauderc.ui.vm.ROW_MAX
import life.mygig.clauderc.ui.vm.childPath
import life.mygig.clauderc.ui.vm.cleanSearch
import life.mygig.clauderc.ui.vm.codeView
import life.mygig.clauderc.ui.vm.crumbs
import life.mygig.clauderc.ui.vm.fileLines
import life.mygig.clauderc.ui.vm.fileSize
import life.mygig.clauderc.ui.vm.filesError
import life.mygig.clauderc.ui.vm.fromEditor
import life.mygig.clauderc.ui.vm.highlightRanges
import life.mygig.clauderc.ui.vm.isoSeconds
import life.mygig.clauderc.ui.vm.lineStart
import life.mygig.clauderc.ui.vm.parentPath
import life.mygig.clauderc.ui.vm.toEditor
import life.mygig.clauderc.ui.vm.usesCrlf
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FilesTest {
    private val json = Json { ignoreUnknownKeys = true; coerceInputValues = true }

    // ---- Answers ----

    @Test fun parsesAFolder() {
        val l = json.decodeFromString<FileList>(
            """{"path":"src","entries":[{"name":"main","dir":true,"size":0,"mtime":10,"secret":false},{"name":".env","dir":false,"size":12,"mtime":20,"secret":true}],"cut":true}""",
        )
        assertEquals("src", l.path)
        assertTrue(l.entries[0].dir)
        assertTrue(l.entries[1].secret)
        assertTrue(l.cut)
    }

    @Test fun parsesAFileASaveAndHits() {
        val f = json.decodeFromString<FileText>("""{"path":"a.txt","size":5,"sha":"ab","text":"x\r\ny\n","binary":false,"cut":false}""")
        assertEquals("x\r\ny\n", f.text)
        assertEquals("cd", json.decodeFromString<FileSaved>("""{"path":"a.txt","size":5,"sha":"cd"}""").sha)
        val h = json.decodeFromString<FileHits>("""{"hits":[{"path":"a/b.kt","line":0,"text":""},{"path":"c.kt","line":7,"text":"val x"}],"cut":false}""")
        assertEquals(0, h.hits[0].line)
        assertEquals(7, h.hits[1].line)
    }

    @Test fun parsesChatHitsWithNullGeneral() {
        val h = json.decodeFromString<ChatHits>(
            """{"hits":[{"session":"app","general":null,"title":"app","role":"user","ts":"2026-11-16T10:00:00.000Z","snippet":"hi"},
               {"session":"","general":"20261116-100000-abcd","title":"Trip","role":"assistant","ts":"","snippet":"yo"}],"cut":false}""",
        ).hits
        assertNull(h[0].general)
        assertEquals("20261116-100000-abcd", h[1].general)
        assertEquals("", h[1].session)   // stopped
        assertEquals(1_794_823_200L, isoSeconds(h[0].ts))
        assertEquals(0L, isoSeconds(h[1].ts))
    }

    // ---- What goes on stdin ----

    @Test fun inputIsOneLineOfValidJson() {
        val nasty = "say \"hi\"\r\n\tback\\slash \u0001 é 😀\n"
        val line = writeInput("a \"b\"\nc.txt", "ab", nasty)
        assertFalse(line.contains('\n') || line.contains('\r'))
        val o = json.parseToJsonElement(line).jsonObject
        assertEquals("a \"b\"\nc.txt", o.getValue("path").jsonPrimitive.content)
        assertEquals("ab", o.getValue("sha").jsonPrimitive.content)
        assertEquals(nasty, o.getValue("text").jsonPrimitive.content)
        assertEquals("""{"path":""}""", pathInput(""))
        assertEquals("""{"q":"a\"b","kind":"text"}""", fileSearchInput("a\"b", byText = true))
        assertEquals("""{"q":"a","kind":"name"}""", fileSearchInput("a", byText = false))
        assertEquals("""{"q":"a b"}""", chatsSearchInput("a b"))
    }

    @Test fun fileActionsNeverShareACall() {
        listOf("files-list app", "files-read app", "files-write app", "files-search app", "chats-search").forEach { assertFalse(it, coalescable(it, null)) }
    }

    @Test fun searchesAreOneCleanLine() {
        assertNull(cleanSearch("  ", 1))
        assertNull(cleanSearch("a", 2))
        assertNull(cleanSearch("x".repeat(201), 1))
        assertEquals("a b", cleanSearch(" a\nb ", 2))
        assertNull(cleanSearch("😀", 2))   // one character, as the server counts
    }

    // ---- Paths ----

    @Test fun pathsGoUpAndDown() {
        assertEquals("src", childPath("", "src"))
        assertEquals("src/main", childPath("src", "main"))
        assertEquals("src", parentPath("src/main"))
        assertEquals("", parentPath("src"))
        assertEquals("", parentPath(""))
    }

    @Test fun breadcrumb() {
        assertEquals(listOf("app" to ""), crumbs("app", ""))
        assertEquals(listOf("app" to "", "src" to "src", "main" to "src/main"), crumbs("app", "src/main"))
    }

    @Test fun sizes() {
        assertEquals("0 B", fileSize(0))
        assertEquals("1 KB", fileSize(1024))
        assertEquals("2 MB", fileSize(2L * 1024 * 1024))
    }

    // ---- Text ----

    private val samples = listOf("", "a", "a\n", "a\nb", "\n\n", "a\r\nb\r\n", "a\r\nb", "\r\n", "a\r\nb\nc\r\n", "a\rb", "a\r\r\nb", "x\n\r")

    @Test fun linesJoinBackToTheSameText() {
        samples.forEach { assertEquals(it, fileLines(it).joinToString("\n")) }
    }

    @Test fun theEditorGivesBackEveryByte() {
        samples.forEach { assertEquals(it, fromEditor(toEditor(it), usesCrlf(it))) }
    }

    @Test fun windowsFilesKeepTheirLineEnds() {
        assertTrue(usesCrlf("a\r\nb"))
        assertFalse(usesCrlf("a\r\nb\n"))
        assertFalse(usesCrlf("a\r"))
        assertEquals("a\nb", toEditor("a\r\nb"))
        assertEquals("a\r\nnew\r\nb", fromEditor("a\nnew\nb", crlf = true))
        assertEquals("a\r\nb", fromEditor("a\r\nb", crlf = true))   // pasted Windows text isn't doubled
        assertEquals("a\r\nb\n", toEditor("a\r\nb\n"))   // mixed: left alone
    }

    @Test fun rowsAreNumberedLikeAnEditor() {
        val v = codeView("one\r\n\ttwo\n\nfour\n")
        assertEquals(listOf("one", "    two", "", "four"), v.rows.map { it.text })
        assertEquals(listOf(1, 2, 3, 4), v.rows.map { it.line })
        assertEquals(4, v.lines)
        assertEquals(7, v.columns)
        assertEquals(1, codeView("").rows.size)
    }

    @Test fun aHugeLineIsCutIntoRows() {
        val s = "a".repeat(ROW_MAX - 1) + "😀" + "b".repeat(ROW_MAX)
        val v = codeView(s + "\nend")
        assertTrue(v.rows.all { it.text.length <= ROW_MAX })
        assertEquals(s, v.rows.filter { it.line == 1 }.joinToString("") { it.text })
        assertEquals(1, v.rows.count { it.line == 1 && it.first })
        assertFalse(v.rows[0].text.last().isHighSurrogate())
        assertEquals(2, v.lines)
    }

    @Test fun lineStarts() {
        assertEquals(0, lineStart("a\nbb\nc", 1))
        assertEquals(2, lineStart("a\nbb\nc", 2))
        assertEquals(5, lineStart("a\nbb\nc", 3))
        assertEquals(5, lineStart("a\nbb\nc", 99))
        assertEquals(0, lineStart("", 5))
    }

    // ---- Highlight ----

    @Test fun marksEveryOccurrence() {
        assertEquals(listOf(0..1, 6..7), highlightRanges("Ab cd aB", "ab", ignoreCase = true))
        assertEquals(listOf(0..1), highlightRanges("aaa", "aa", ignoreCase = true))   // no overlap
        assertEquals(emptyList<IntRange>(), highlightRanges("Ab", "ab", ignoreCase = false))
        assertEquals(listOf(1..3), highlightRanges("(.*)x", ".*)", ignoreCase = true))   // literal, not a pattern
        assertEquals(emptyList<IntRange>(), highlightRanges("abc", "", ignoreCase = true))
    }

    // ---- Only the newest answer ----

    @Test fun aLateAnswerIsDropped() {
        val calls = NewestCall(CoroutineScope(Dispatchers.Unconfined))
        val first = CompletableDeferred<String>()
        val second = CompletableDeferred<String>()
        val got = mutableListOf<String>()
        calls.run({ first.await() }, onError = { got += "error" }) { got += it }
        calls.run({ second.await() }, onError = { got += "error" }) { got += it }
        second.complete("new")
        first.complete("old")
        assertEquals(listOf("new"), got)
    }

    @Test fun aDroppedCallsFailureIsDroppedToo() {
        val calls = NewestCall(CoroutineScope(Dispatchers.Unconfined))
        val slow = CompletableDeferred<String>()
        val got = mutableListOf<String>()
        // Fails although it was cancelled, like a call whose error was already on its way.
        calls.run<String>({ try { slow.await() } catch (_: Exception) { throw ApiException(Codes.NETWORK, "late") } }, onError = { got += it.message }) { got += it }
        calls.cancel()
        assertEquals(emptyList<String>(), got)
        calls.run<String>({ throw ApiException(Codes.BUSY, "now") }, onError = { got += it.message }) { got += it }
        assertEquals(listOf("now"), got)
    }

    // ---- Errors ----

    @Test fun refusalsKeepTheServersReason() {
        assertEquals("That file may hold secrets, so it isn't shown.", filesError(ApiException(Codes.FORBIDDEN, "That file may hold secrets, so it isn't shown.")))
        assertEquals("It changed.", filesError(ApiException(FILE_CHANGED, "It changed.")))
        assertTrue(filesError(ApiException(Codes.BUSY, "x")).contains("busy"))
    }
}
