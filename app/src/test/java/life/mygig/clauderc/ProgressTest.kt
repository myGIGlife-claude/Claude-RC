package life.mygig.clauderc

import life.mygig.clauderc.notify.ProgressMark
import life.mygig.clauderc.notify.ProgressMessage
import life.mygig.clauderc.notify.ProgressState
import life.mygig.clauderc.notify.acceptProgress
import life.mygig.clauderc.notify.decodeProgressMarks
import life.mygig.clauderc.notify.encodeProgressMarks
import life.mygig.clauderc.notify.mark
import life.mygig.clauderc.notify.parseProgress
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProgressTest {
    private val now = 1_800_000_000L

    private fun push(vararg change: Pair<String, String?>): Map<String, String> {
        val d = mutableMapOf("kind" to "progress", "state" to "update", "session" to "my.app", "done" to "3", "total" to "7", "started" to "${now - 60}", "seq" to "12")
        change.forEach { (k, v) -> if (v == null) d.remove(k) else d[k] = v }
        return d
    }

    private fun msg(state: ProgressState, started: Long, seq: Long) = ProgressMessage(state, "app", 0, 0, started, seq)

    /** Runs messages through the saved form each time, as separate processes would. */
    private fun accepted(vararg m: ProgressMessage): List<Boolean> {
        var saved = emptySet<String>()
        return m.map { x ->
            val marks = decodeProgressMarks(saved)
            acceptProgress(marks[x.session], x).also { if (it) saved = encodeProgressMarks(marks + (x.session to x.mark()), now) }
        }
    }

    @Test fun parsesAGoodPush() {
        assertEquals(ProgressMessage(ProgressState.UPDATE, "my.app", 3, 7, now - 60, 12), parseProgress(push(), now))
        assertEquals(ProgressState.START, parseProgress(push("state" to "start", "done" to "0", "total" to "0"), now)?.state)
        assertEquals(ProgressState.END, parseProgress(push("state" to "end"), now)?.state)
        assertNotNull(parseProgress(push("done" to "7"), now))
    }

    @Test fun refusesBadFields() {
        listOf("kind-less" to "x").toMap().let { assertNull(parseProgress(it, now)) }
        listOf("state", "session", "done", "total", "started", "seq").forEach { assertNull(it, parseProgress(push(it to null), now)) }
        val bad = listOf(
            "state" to "START", "state" to "",
            "session" to "-rf", "session" to "a b", "session" to "a|1", "session" to "x".repeat(101), "session" to "",
            "done" to "8", "done" to "-1", "done" to "1.5", "done" to "",
            "total" to "10001", "total" to "99999999999999999999", "total" to "+7",
            "started" to "0", "started" to "${now + 2 * 86_400}", "started" to "${now - 8 * 86_400}", "started" to "now",
            "seq" to "0", "seq" to "-3", "seq" to "9999999999999",
        )
        bad.forEach { assertNull(it.toString(), parseProgress(push(it), now)) }
    }

    @Test fun ordinaryTurn() {
        assertEquals(
            listOf(true, true, true),
            accepted(msg(ProgressState.START, now, 1), msg(ProgressState.UPDATE, now, 2), msg(ProgressState.END, now, 3)),
        )
    }

    @Test fun lateUpdateAfterTheEnd() {
        assertEquals(
            listOf(true, true, false, false),
            // Even one numbered after the end: nothing of a turn comes back once it is over.
            accepted(msg(ProgressState.START, now, 1), msg(ProgressState.END, now, 3), msg(ProgressState.UPDATE, now, 2), msg(ProgressState.UPDATE, now, 4)),
        )
    }

    @Test fun duplicateAndOutOfOrder() {
        assertEquals(
            listOf(true, false, true, false),
            accepted(msg(ProgressState.START, now, 1), msg(ProgressState.START, now, 1), msg(ProgressState.UPDATE, now, 3), msg(ProgressState.UPDATE, now, 2)),
        )
    }

    @Test fun newTurn() {
        assertEquals(
            listOf(true, true, true, false, false),
            accepted(
                msg(ProgressState.START, now - 100, 1), msg(ProgressState.END, now - 100, 2), msg(ProgressState.START, now, 3),
                msg(ProgressState.UPDATE, now - 100, 9),   // the old turn's
                msg(ProgressState.END, now - 100, 10),     // must not remove the new turn's notification
            ),
        )
        // The start was lost: the turn's first update shows it.
        assertEquals(listOf(true, true), accepted(msg(ProgressState.END, now - 100, 2), msg(ProgressState.UPDATE, now, 4)))
    }

    @Test fun savedEntriesSurviveAndArePruned() {
        val marks = mapOf("my.app" to ProgressMark(now, 5, true), "old" to ProgressMark(now - 8 * 86_400, 1, false))
        val back = decodeProgressMarks(encodeProgressMarks(marks, now))
        assertEquals(mapOf("my.app" to ProgressMark(now, 5, true)), back)
        assertFalse(acceptProgress(back["my.app"], ProgressMessage(ProgressState.UPDATE, "my.app", 1, 2, now, 6)))
        assertTrue(acceptProgress(back["other"], ProgressMessage(ProgressState.UPDATE, "other", 1, 2, now, 6)))
        assertEquals(emptyMap<String, ProgressMark>(), decodeProgressMarks(setOf("", "a|b|c|1", "a|1|2", "a|1|2|0|x")))
    }
}
