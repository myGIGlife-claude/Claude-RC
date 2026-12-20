package life.mygig.clauderc

import kotlinx.serialization.json.Json
import life.mygig.clauderc.api.ChatChanges
import life.mygig.clauderc.api.ChatData
import life.mygig.clauderc.api.ChatWorkersData
import life.mygig.clauderc.api.ClusterConfig
import life.mygig.clauderc.api.ClusterData
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ClusterModelsTest {
    private val json = Json { ignoreUnknownKeys = true; coerceInputValues = true }

    @Test fun clusterAccountWithUsageAndTokens() {
        val d = json.decodeFromString<ClusterData>(
            """{"accounts":[{"name":"main","email":"a@example.com","plan":"max","signed_in":true,
            "usage":{"five_hour":{"pct":42.5,"resets_at":"2026-01-01T10:00:00Z"},"seven_day":{"pct":null}},
            "tokens":{"five_hour":{"in":10,"out":20,"cached":30}},"future_field":1}]}""",
        )
        val a = d.accounts.single()
        assertEquals("claude", a.kind)
        assertEquals(42.5, a.usage!!.fiveHour.pct!!, 0.0)
        assertNull(a.usage!!.sevenDay.pct)
        assertEquals(20L, a.tokens!!.fiveHour.out)
        assertEquals(0L, a.tokens!!.sevenDay.input)
        assertNull(a.usageError)
    }

    @Test fun clusterAccountDefaults() {
        val a = json.decodeFromString<ClusterData>("""{"accounts":[{"name":"w"}]}""").accounts.single()
        assertFalse(a.signedIn)
        assertEquals("acceptEdits", a.mode)
        assertNull(a.usage)
        assertTrue(json.decodeFromString<ClusterData>("{}").accounts.isEmpty())
    }

    @Test fun clusterConfigDefaultsAndOverrides() {
        assertEquals(ClusterConfig(3, true, 95, "auto"), json.decodeFromString<ClusterConfig>("{}"))
        val c = json.decodeFromString<ClusterConfig>("""{"max_parallel":1,"handback":false,"handback_pct":80,"sandbox":"on"}""")
        assertEquals(ClusterConfig(1, false, 80, "on"), c)
    }

    @Test fun chatWorkersWithTasks() {
        val d = json.decodeFromString<ChatWorkersData>(
            """{"workers":[{"name":"ui","attached":true,"role":"ui"}],"tasks":[{"id":"t1","worker":"ui","status":"done","branch":"b"},{"id":"t2"}]}""",
        )
        assertTrue(d.workers[0].attached)
        assertFalse(d.workers[0].signedIn)
        assertEquals("b", d.tasks[0].branch)
        assertNull(d.tasks[1].branch)
        assertEquals("", d.tasks[1].worker)
    }

    @Test fun chatDataFromAnOlderServerIsFull() {
        val d = json.decodeFromString<ChatData>("""{"session":"s","messages":[{"id":"1","role":"user","text":"hi"}]}""")
        assertTrue(d.changed)
        assertFalse(d.retry)
        assertEquals("default", d.mode)
        assertEquals("", d.token)
        assertEquals("user", d.messages.single().role)
        assertTrue(d.messages.single().files.isEmpty())
    }

    @Test fun chatDataUnchangedAnswer() {
        val d = json.decodeFromString<ChatData>("""{"changed":false,"token":"abc"}""")
        assertFalse(d.changed)
        assertEquals("abc", d.token)
        assertTrue(d.messages.isEmpty())
        assertNull(d.ask)
    }

    @Test fun chatDataFromAServerBefore59HasNoToolOrTodos() {
        val d = json.decodeFromString<ChatData>("""{"session":"s","messages":[{"id":"1","role":"tool","text":"Bash: ls"}]}""")
        assertNull(d.messages.single().tool)
        assertNull(d.todos)
    }

    @Test fun chatDataToolAndTodos() {
        val d = json.decodeFromString<ChatData>(
            """{"session":"s","messages":[
                {"id":"u-1","role":"tool","text":"Bash: ls","tool":{"name":"Bash","input":{"command":"ls","edits":[{"old_string":"a"}]},
                 "result":{"text":"a\nb","cut":true,"error":false,"lines":2,"later":1}}},
                {"id":"u-2","role":"tool","text":"Read: x","tool":{"name":"Read","input":{"file_path":"x"},"result":{"error":true}}},
                {"id":"u-3","role":"tool","text":"Glob: *","tool":{"name":"Glob"}}],
               "todos":[{"content":"Write tests","status":"in_progress","active":"Writing tests"},{"content":"Ship"}]}""",
        )
        val bash = d.messages[0].tool!!
        assertEquals("Bash", bash.name)
        assertEquals("Bash: ls", d.messages[0].text)
        assertEquals("\"ls\"", bash.input["command"].toString())
        val out = bash.result!!
        assertEquals("a\nb", out.text)
        assertTrue(out.cut)
        assertEquals(2, out.lines)
        val read = d.messages[1].tool!!.result!!
        assertNull(read.text)
        assertTrue(read.error)
        assertEquals(0, read.lines)
        val glob = d.messages[2].tool!!
        assertTrue(glob.input.isEmpty())
        assertNull(glob.result)
        val todos = d.todos!!
        assertEquals(2, todos.size)
        assertEquals("in_progress", todos[0].status)
        assertEquals("Writing tests", todos[0].active)
        assertEquals("pending", todos[1].status)
        assertNull(todos[1].active)
    }

    @Test fun chatChangesDecodes() {
        val c = json.decodeFromString<ChatChanges>(
            """{"session":"s","dir":"/p","git":true,"branch":"main","stat":" 2 files changed",
               "files":[{"path":"a.kt","added":3,"removed":1,"patch":"@@ -1 +1 @@\n-a\n+b"},
                        {"path":".env","added":1,"removed":0,"hidden":true},
                        {"path":"img.png","binary":true,"added":0,"removed":0},
                        {"path":"big.txt","added":900,"removed":2,"cut":true}],
               "untracked":["new.txt"],"cut_total":true}""",
        )
        assertTrue(c.git)
        assertEquals("main", c.branch)
        assertEquals(4, c.files.size)
        assertEquals(3, c.files[0].added)
        assertTrue(c.files[0].patch!!.startsWith("@@"))
        assertTrue(c.files[1].hidden)
        assertNull(c.files[1].patch)
        assertTrue(c.files[2].binary)
        assertTrue(c.files[3].cut)
        assertEquals(listOf("new.txt"), c.untracked)
        assertTrue(c.cutTotal)
        val notRepo = json.decodeFromString<ChatChanges>("""{"session":"s","dir":"/p","git":false}""")
        assertFalse(notRepo.git)
        assertTrue(notRepo.files.isEmpty())
        assertFalse(notRepo.cutTotal)
    }
}
