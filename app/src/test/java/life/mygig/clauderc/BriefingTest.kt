package life.mygig.clauderc

import java.time.ZoneOffset
import kotlinx.serialization.json.Json
import life.mygig.clauderc.api.Briefing
import life.mygig.clauderc.api.BriefingQueue
import life.mygig.clauderc.api.BriefingRepo
import life.mygig.clauderc.api.BriefingSchedule
import life.mygig.clauderc.api.BriefingSessions
import life.mygig.clauderc.api.briefingTime
import life.mygig.clauderc.api.briefingTimeOk
import life.mygig.clauderc.api.briefingZone
import life.mygig.clauderc.ui.vm.BRIEFING_QUIET
import life.mygig.clauderc.ui.vm.briefingHeadline
import life.mygig.clauderc.ui.vm.briefingSections
import life.mygig.clauderc.ui.vm.briefingSince
import life.mygig.clauderc.ui.vm.mergeBriefing
import life.mygig.clauderc.widget.WidgetLink
import life.mygig.clauderc.widget.WidgetTap
import life.mygig.clauderc.widget.parseWidgetTap
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BriefingTest {
    /** The same settings as LauncherApi's. */
    private val json = Json { ignoreUnknownKeys = true; coerceInputValues = true }

    private val full = """{"since":1766736000,"now":1766822400,"headline":"5 tasks done · 1 chat waiting",
        "sessions":{"total":3,"working":1,"waiting":1,"idle":1},
        "queue":{"enabled":true,"done":5,"questions":0,"limited_min":40,"per_chat":[{"session":"app","done":5}]},
        "repos":[{"repo":"me/app","commits":2,"subjects":["Fix login","Add tests"],"build":"red","prs_ready":1}],
        "usage":{"five":62.4,"seven":91,"five_resets":"2025-12-27T14:05:00Z","seven_resets":null},
        "health":{"disk_free_pct":8,"load1":0.52,"uptime_days":12,"scripts_ok":true,"knowledge_age_days":null,"drive_backup_age_days":0,"logins_failed":["github","worker:w1"]},
        "inbox_count":2}"""

    @Test fun parsesEverything() {
        val b = json.decodeFromString<Briefing>(full)
        val s = briefingSections(b, ZoneOffset.UTC)
        assertEquals(listOf("Chats", "Repos", "Usage", "Server health"), s.map { it.title })
        assertEquals("1 waiting for you · 1 working · 1 idle", s[0].lines[0].detail)
        assertEquals("5 tasks done · paused 40 min by the usage limit", s[0].lines[1].detail)
        assertEquals("app", s[0].lines[2].title)
        assertEquals("2 commits · 1 PR to merge · build failed\nFix login\nAdd tests", s[1].lines[0].detail)
        assertTrue(s[1].lines[0].warn)
        assertTrue(s[2].lines[0].detail.startsWith("62% used, resets ") && s[2].lines[0].detail.endsWith("14:05"))
        assertEquals("91% used", s[2].lines[1].detail)
        assertEquals("github, worker w1", s[3].lines[0].detail)
        assertEquals("8% free, almost full", s[3].lines[1].detail)
        assertFalse(s[3].lines.any { it.title == "Knowledge updated" })   // null: left out
        assertTrue(briefingSince(b, ZoneOffset.UTC).startsWith("Since "))
    }

    @Test fun everyPartNullShowsNothingNotZero() {
        val b = json.decodeFromString<Briefing>("""{"since":null,"now":null,"headline":null,"sessions":null,"queue":null,"repos":null,"usage":null,"health":null,"inbox_count":null}""")
        assertEquals(emptyList<Any>(), briefingSections(b, ZoneOffset.UTC))
        assertEquals("", briefingSince(b, ZoneOffset.UTC))
        assertEquals(BRIEFING_QUIET, briefingHeadline(b))
    }

    @Test fun everyFieldNullShowsNothingNotZero() {
        val b = json.decodeFromString<Briefing>(
            """{"since":1,"now":2,"headline":"","sessions":{"total":null,"working":null,"waiting":null,"idle":null},
               "queue":{"enabled":null,"done":null,"questions":null,"limited_min":null,"per_chat":null},"repos":[],
               "usage":{"five":null,"seven":null,"five_resets":null,"seven_resets":null},
               "health":{"disk_free_pct":null,"load1":null,"uptime_days":null,"scripts_ok":null,"knowledge_age_days":null,"drive_backup_age_days":null,"logins_failed":null}}""",
        )
        assertEquals(emptyList<Any>(), briefingSections(b, ZoneOffset.UTC))
    }

    @Test fun headlineFallsBackToTheParts() {
        assertEquals("From the server", briefingHeadline(Briefing(headline = "From the server")))
        val b = Briefing(
            sessions = BriefingSessions(waiting = 2), queue = BriefingQueue(done = 1),
            repos = listOf(BriefingRepo("a", build = "red", prsReady = 1), BriefingRepo("b", prsReady = 2)),
        )
        assertEquals("1 task done · 2 chats waiting · 3 PRs to merge · 1 build failed", briefingHeadline(b))
    }

    @Test fun refreshNeverEmptiesWhatIsOnScreen() {
        val old = json.decodeFromString<Briefing>(full)
        val empty = Briefing(since = old.now, now = old.now + 60, headline = BRIEFING_QUIET, sessions = BriefingSessions(3, 0, 0, 3), queue = BriefingQueue(done = 0, questions = 0))
        val m = mergeBriefing(old, empty)
        assertEquals(old.since, m.since)
        assertEquals(5, m.queue?.done)
        assertEquals(2, m.repos.single().commits)
        assertNull(m.repos.single().build)              // the current state is the new one's
        assertEquals(0, m.sessions?.waiting)
        assertEquals(old.usage, m.usage)                // unread this time: the old numbers stay
        assertEquals("5 tasks done", briefingHeadline(m))
        assertEquals(m, mergeBriefing(m, empty))        // and again
    }

    @Test fun refreshWithNewsReplaces() {
        val old = json.decodeFromString<Briefing>(full)
        val new = Briefing(since = 5, now = 6, queue = BriefingQueue(done = 1))
        assertEquals(new, mergeBriefing(old, new))
        assertEquals(new, mergeBriefing(Briefing(), new))
    }

    @Test fun onlyQuarterHours() {
        assertEquals("08:15", briefingTime(8, 15))
        assertEquals("23:45", briefingTime(23, 45))
        assertEquals("00:00", briefingTime(0, 0))
        assertNull(briefingTime(24, 0))
        assertNull(briefingTime(8, 10))
        assertNull(briefingTime(-1, 0))
        listOf("8:00", "08:00 ", "08:60", "", "off", "08:00\n").forEach { assertFalse(it, briefingTimeOk(it)) }
    }

    @Test fun zones() {
        listOf("UTC", "Europe/Berlin", "America/Argentina/Buenos_Aires", "America/Port-au-Prince").forEach { assertEquals(it, briefingZone(it)) }
        listOf("GMT+02:00", "+02:00", "", "Etc/GMT+5", "Europe/", "a/b/c/d", "UTC; ls").forEach { assertNull(it, briefingZone(it)) }
    }

    @Test fun scheduleOff() {
        assertEquals(BriefingSchedule(null, null), json.decodeFromString<BriefingSchedule>("""{"time":null,"tz":null}"""))
    }

    @Test fun thePushOpensTheBriefing() {
        assertEquals(WidgetTap.Briefing, parseWidgetTap(WidgetLink.OPEN_BRIEFING, null))
    }
}
