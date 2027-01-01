package life.mygig.clauderc

import kotlinx.serialization.json.Json
import life.mygig.clauderc.api.QueueTone
import life.mygig.clauderc.api.RestartAllStatus
import life.mygig.clauderc.api.restartAllLabel
import life.mygig.clauderc.api.restartAllTitle
import life.mygig.clauderc.api.restartAllTone
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

class RestartAllTest {
    private val json = Json { ignoreUnknownKeys = true }

    @Test fun titleFollowsTheJob() {
        val s = json.decodeFromString<RestartAllStatus>(
            """{"running":true,"started":10,"deadline":610,"finished":0,"sessions":[{"session":"a","state":"resumed"},{"session":"b","state":"saving"},{"session":"c","state":"question"}]}""",
        )
        assertEquals("Saving and restarting: 1 of 3 done", restartAllTitle(s))
        assertEquals("The restart stopped early: 1 of 3 done", restartAllTitle(s.copy(running = false)))
        assertEquals("Restarted 1 of 3", restartAllTitle(s.copy(running = false, finished = 20)))
    }

    @Test fun everyServerStateHasWords() {
        for (st in listOf("waiting", "saving", "restarting", "resuming", "restarted", "resumed", "fresh", "answer", "question", "late", "failed")) {
            assertNotEquals(st, restartAllLabel(st))
        }
        assertEquals(QueueTone.WARN, restartAllTone("late"))
        assertEquals(QueueTone.OK, restartAllTone("resumed"))
        assertEquals(QueueTone.IDLE, restartAllTone("saving"))
    }
}
