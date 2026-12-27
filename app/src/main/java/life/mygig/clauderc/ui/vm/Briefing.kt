package life.mygig.clauderc.ui.vm

import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlin.math.roundToInt
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import life.mygig.clauderc.api.ApiException
import life.mygig.clauderc.api.Briefing
import life.mygig.clauderc.api.BriefingSchedule
import life.mygig.clauderc.api.Codes
import life.mygig.clauderc.api.LauncherApi
import life.mygig.clauderc.api.TOOLS_MIN_SCRIPT_API
import life.mygig.clauderc.api.briefingZone
import life.mygig.clauderc.ui.friendly
import life.mygig.clauderc.ui.plural

/** [fetchedAt] (phone time, ms) names the answer on screen: it changes with every new one. */
data class BriefingUi(
    val open: Boolean = false,
    val loading: Boolean = false,
    val data: Briefing? = null,
    val error: String? = null,
    val fetchedAt: Long = 0,
)

/** The two switches in Settings; null = the server hasn't said yet. */
data class BriefingSettingsUi(
    val schedule: BriefingSchedule? = null,
    val progress: Boolean? = null,
    val failed: Boolean = false,
    val savingSchedule: Boolean = false,
    val savingProgress: Boolean = false,
)

/** The Briefing screen, its daily push and the live progress switch. [scriptApi] is null until the server's status is known. */
class BriefingController(
    private val api: LauncherApi,
    private val tools: VmTools,
    private val scriptApi: () -> Int?,
) {
    private val _ui = MutableStateFlow(BriefingUi())
    val ui = _ui.asStateFlow()
    private val _settings = MutableStateFlow(BriefingSettingsUi())
    val settings = _settings.asStateFlow()

    /** Parent of every call here, so a server switch stops them all. */
    private val jobs = SupervisorJob(tools.scope.coroutineContext[Job])
    private var loadJob: Job? = null
    /** The answer the server was already told about. */
    private var seenFor = 0L
    private var lastTime = "08:00"

    /** Hidden until the server is known to have it. */
    fun supported(): Boolean = (scriptApi() ?: 0) >= TOOLS_MIN_SCRIPT_API

    /** From the Sessions row or the push. After a cold start the server's version isn't known yet: the call itself tells. */
    fun open() {
        val level = scriptApi()
        if (level != null && level < TOOLS_MIN_SCRIPT_API) {
            tools.say("The briefing needs newer server scripts: Connections › Update now.")
            return
        }
        val old = _ui.value
        // Seen a moment ago: it is still what you came for, and the server's next one would be near empty.
        val keep = old.data.takeIf { System.currentTimeMillis() - old.fetchedAt < KEEP_MS }
        _ui.value = BriefingUi(open = true, data = keep, fetchedAt = if (keep == null) 0 else old.fetchedAt)
        refresh()
    }

    fun close() {
        loadJob?.cancel()
        _ui.value = _ui.value.copy(open = false, loading = false, error = null)
    }

    fun refresh() {
        loadJob?.cancel()
        _ui.value = _ui.value.copy(loading = true, error = null)
        loadJob = tools.scope.launch(jobs) {
            try {
                val new = api.briefing()
                val old = _ui.value.data
                _ui.value = _ui.value.copy(loading = false, data = if (old == null) new else mergeBriefing(old, new), fetchedAt = System.currentTimeMillis())
            } catch (e: ApiException) {
                _ui.value = _ui.value.copy(loading = false, error = friendly(e).first)
            }
        }
    }

    /** The briefing is on screen: the next one starts from here. Quiet; a failure only means the next one repeats this. */
    fun shown() {
        val at = _ui.value.fetchedAt
        if (_ui.value.data == null || at == seenFor) return
        tools.scope.launch(jobs) { try { api.briefingSeen(); seenFor = at } catch (_: ApiException) {} }
    }

    fun loadSettings() {
        _settings.value = _settings.value.copy(failed = false)
        tools.scope.launch(jobs) {
            try {
                val schedule = api.briefingSchedule()
                val progress = api.progressPush().on
                schedule.time?.let { lastTime = it }
                val cur = _settings.value
                // A switch being saved right now keeps what it shows: its own answer is on the way.
                _settings.value = cur.copy(
                    schedule = if (cur.savingSchedule) cur.schedule else schedule,
                    progress = if (cur.savingProgress) cur.progress else progress,
                )
            } catch (_: ApiException) {
                _settings.value = _settings.value.copy(failed = true)
            }
        }
    }

    fun setBriefing(on: Boolean) = saveSchedule(if (on) lastTime else null)
    fun setTime(time: String) = saveSchedule(time)

    /** null = off. Shown at once, put back if the server refuses. */
    private fun saveSchedule(time: String?) {
        val before = _settings.value.schedule ?: return
        if (_settings.value.savingSchedule) return
        val id = ZoneId.systemDefault().id
        val zone = briefingZone(id)
        val badZone = "The server can't use this phone's time zone ($id), so nothing changed. Choose a city's time zone in the phone's date and time settings."
        if (time != null && zone == null) { tools.say(badZone); return }
        _settings.value = _settings.value.copy(schedule = BriefingSchedule(time, if (time == null) null else zone), savingSchedule = true)
        tools.scope.launch(jobs) {
            try {
                val now = api.briefingSchedule(time, zone)
                now.time?.let { lastTime = it }
                _settings.value = _settings.value.copy(schedule = now, savingSchedule = false)
            } catch (e: ApiException) {
                _settings.value = _settings.value.copy(schedule = before, savingSchedule = false)
                if (time != null && e.code == Codes.INVALID_NAME) tools.say(badZone) else tools.report(e)
            }
        }
    }

    fun setProgress(on: Boolean) {
        val before = _settings.value.progress ?: return
        if (_settings.value.savingProgress) return
        _settings.value = _settings.value.copy(progress = on, savingProgress = true)
        tools.scope.launch(jobs) {
            try {
                val now = api.progressPush(on).on
                _settings.value = _settings.value.copy(progress = now, savingProgress = false)
            } catch (e: ApiException) {
                _settings.value = _settings.value.copy(progress = before, savingProgress = false)
                tools.report(e)
            }
        }
    }

    /** Another server: its briefing and switches are its own. */
    fun clearServerState() {
        jobs.cancelChildren()
        _ui.value = BriefingUi()
        _settings.value = BriefingSettingsUi()
        seenFor = 0
        lastTime = "08:00"
    }

    private companion object {
        const val KEEP_MS = 60 * 60 * 1000L
    }
}

// ---- What the screen says (pure, unit-tested) ------------------------------------------

/** Something that happened since the last briefing, as opposed to how things stand right now. */
private fun Briefing.hasNews(): Boolean =
    (queue?.done ?: 0) > 0 || (queue?.questions ?: 0) > 0 || repos.any { it.commits > 0 }

/**
 * A refresh of the briefing on screen. Once it was seen, the server only tells what is newer: with nothing new, the
 * tasks and commits on screen stay and only the current state (chats, builds, PRs, usage, health) is brought up to date.
 */
fun mergeBriefing(old: Briefing, new: Briefing): Briefing {
    if (new.hasNews() || !old.hasNews()) return new
    val fresh = new.repos.associateBy { it.repo }
    val kept = old.repos.filter { it.commits > 0 }.map { it.copy(build = fresh[it.repo]?.build, prsReady = fresh[it.repo]?.prsReady ?: 0) }
    val names = kept.map { it.repo }.toSet()
    return new.copy(
        since = old.since,
        headline = "",   // counted again from the merged parts
        sessions = new.sessions ?: old.sessions,
        queue = old.queue ?: new.queue,
        repos = kept + new.repos.filterNot { it.repo in names },
        usage = new.usage ?: old.usage,
        health = new.health ?: old.health,
    )
}

const val BRIEFING_QUIET = "Nothing needs you"

/** The server's headline, or the same line counted here when it sent none. */
fun briefingHeadline(b: Briefing): String = b.headline.trim().ifEmpty {
    fun n(count: Int?, one: String, other: String) = count?.takeIf { it > 0 }?.let { plural(it, one, other) }
    listOfNotNull(
        n(b.queue?.done, "task done", "tasks done"),
        n(b.queue?.questions, "question", "questions"),
        n(b.sessions?.waiting, "chat waiting", "chats waiting"),
        n(b.repos.sumOf { it.prsReady }, "PR to merge", "PRs to merge"),
        n(b.repos.count { it.build == "red" }, "build failed", "builds failed"),
    ).joinToString(" · ").ifEmpty { BRIEFING_QUIET }
}

/** [warn] = needs attention; the text always says why, the dot only repeats it. */
data class BriefingLine(val title: String, val detail: String, val warn: Boolean = false)
data class BriefingSection(val title: String, val lines: List<BriefingLine>)

private val DAY_TIME = DateTimeFormatter.ofPattern("EEE HH:mm")

/** "Since Mon 08:00"; "" when the server didn't say. */
fun briefingSince(b: Briefing, zone: ZoneId = ZoneId.systemDefault()): String =
    if (b.since <= 0) "" else "Since " + DAY_TIME.format(Instant.ofEpochSecond(b.since).atZone(zone))

/** The sections that have something to say, in order. A part the server couldn't read is left out. */
fun briefingSections(b: Briefing, zone: ZoneId = ZoneId.systemDefault()): List<BriefingSection> = listOf(
    BriefingSection("Chats", chatLines(b)),
    BriefingSection("Repos", b.repos.filter { it.repo.isNotBlank() }.map { r ->
        val counts = listOfNotNull(
            r.commits.takeIf { it > 0 }?.let { plural(it, "commit", "commits") },
            r.prsReady.takeIf { it > 0 }?.let { plural(it, "PR to merge", "PRs to merge") },
            when (r.build) { "red" -> "build failed"; "green" -> "build OK"; else -> null },
        ).joinToString(" · ")
        BriefingLine(r.repo, (listOf(counts) + r.subjects).filter { it.isNotBlank() }.joinToString("\n"), warn = r.build == "red")
    }),
    BriefingSection("Usage", listOfNotNull(
        usageLine("5-hour limit", b.usage?.five, b.usage?.fiveResets, zone),
        usageLine("7-day limit", b.usage?.seven, b.usage?.sevenResets, zone),
    )),
    BriefingSection("Server health", healthLines(b)),
).filter { it.lines.isNotEmpty() }

private fun chatLines(b: Briefing): List<BriefingLine> = buildList {
    b.sessions?.let { s ->
        val parts = listOfNotNull(
            s.waiting?.takeIf { it > 0 }?.let { "$it waiting for you" },
            s.working?.takeIf { it > 0 }?.let { "$it working" },
            s.idle?.takeIf { it > 0 }?.let { "$it idle" },
        )
        val text = if (parts.isEmpty() && s.total == 0) "None running" else parts.joinToString(" · ")
        if (text.isNotEmpty()) add(BriefingLine("Sessions", text, warn = (s.waiting ?: 0) > 0))
    }
    b.queue?.let { q ->
        val parts = listOfNotNull(
            q.done?.takeIf { it > 0 }?.let { plural(it, "task done", "tasks done") },
            q.questions?.takeIf { it > 0 }?.let { plural(it, "question", "questions") },
            q.limitedMin?.takeIf { it > 0 }?.let { "paused $it min by the usage limit" },
        )
        if (parts.isNotEmpty()) add(BriefingLine("Auto-continue queue", parts.joinToString(" · ")))
        q.perChat.filter { it.done > 0 && it.session.isNotBlank() }.take(5).forEach { add(BriefingLine(it.session, plural(it.done, "task done", "tasks done"))) }
    }
}

private fun usageLine(title: String, pct: Double?, resets: String?, zone: ZoneId): BriefingLine? {
    if (pct == null) return null
    val at = resets?.let { runCatching { OffsetDateTime.parse(it).atZoneSameInstant(zone) }.getOrNull() }
    return BriefingLine(title, "${pct.roundToInt()}% used" + if (at == null) "" else ", resets " + DAY_TIME.format(at), warn = pct >= 90)
}

private fun healthLines(b: Briefing): List<BriefingLine> {
    val h = b.health ?: return emptyList()
    fun age(days: Long) = if (days <= 0) "Today" else plural(days, "day ago", "days ago")
    return listOfNotNull(
        h.loginsFailed.takeIf { it.isNotEmpty() }?.let { l -> BriefingLine("Signed out", l.joinToString(", ") { it.replaceFirst("worker:", "worker ") }, warn = true) },
        if (h.scriptsOk == false) BriefingLine("Server scripts", "Some are missing: Connections › Update now", warn = true) else null,
        h.diskFreePct?.let { BriefingLine("Disk", "${it.roundToInt()}% free" + if (it < 10) ", almost full" else "", warn = it < 10) },
        h.load1?.let { BriefingLine("Load", it.toString()) },
        h.uptimeDays?.let { BriefingLine("Running for", if (it <= 0) "Less than a day" else plural(it, "day", "days")) },
        h.driveBackupAgeDays?.let { BriefingLine("Last Drive backup", age(it)) },
        h.knowledgeAgeDays?.let { BriefingLine("Knowledge updated", age(it)) },
    )
}
