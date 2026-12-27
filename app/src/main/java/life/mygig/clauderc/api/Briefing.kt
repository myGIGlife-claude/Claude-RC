package life.mygig.clauderc.api

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/*
 * The morning briefing (docs/tools-design.md). Every part can be null: the server leaves out what it couldn't
 * read, and the app must not show that as zero.
 */

@Serializable
data class BriefingSessions(val total: Int? = null, val working: Int? = null, val waiting: Int? = null, val idle: Int? = null)

@Serializable
data class BriefingChatDone(val session: String = "", val done: Int = 0)

@Serializable
data class BriefingQueue(
    val enabled: Boolean? = null,
    val done: Int? = null,
    val questions: Int? = null,
    /** Minutes the queue was paused for a usage limit. */
    @SerialName("limited_min") val limitedMin: Int? = null,
    @SerialName("per_chat") val perChat: List<BriefingChatDone> = emptyList(),
)

@Serializable
data class BriefingRepo(
    val repo: String = "",
    val commits: Int = 0,
    val subjects: List<String> = emptyList(),
    /** "red", "green" or null (unknown). */
    val build: String? = null,
    @SerialName("prs_ready") val prsReady: Int = 0,
)

@Serializable
data class BriefingHealth(
    @SerialName("disk_free_pct") val diskFreePct: Double? = null,
    val load1: Double? = null,
    @SerialName("uptime_days") val uptimeDays: Long? = null,
    @SerialName("scripts_ok") val scriptsOk: Boolean? = null,
    @SerialName("knowledge_age_days") val knowledgeAgeDays: Long? = null,
    @SerialName("drive_backup_age_days") val driveBackupAgeDays: Long? = null,
    /** "claude", "github" or "worker:<name>". */
    @SerialName("logins_failed") val loginsFailed: List<String> = emptyList(),
)

/** Answer of `briefing`: what happened since the owner last saw one. Names, counts and commit subjects, never chat text. */
@Serializable
data class Briefing(
    val since: Long = 0,
    val now: Long = 0,
    val headline: String = "",
    val sessions: BriefingSessions? = null,
    val queue: BriefingQueue? = null,
    val repos: List<BriefingRepo> = emptyList(),
    val usage: QueueUsage? = null,
    val health: BriefingHealth? = null,
)

/** The daily push: both null when it is off. */
@Serializable
data class BriefingSchedule(val time: String? = null, val tz: String? = null)

@Serializable
data class ProgressPush(val on: Boolean = false)

val BRIEFING_MINUTES = listOf(0, 15, 30, 45)
private val BRIEFING_TIME_RE = Regex("^([01][0-9]|2[0-3]):(00|15|30|45)$")
private val BRIEFING_ZONE_RE = Regex("^[A-Za-z]+(/[A-Za-z0-9_-]+){0,2}$")

fun briefingTimeOk(time: String): Boolean = BRIEFING_TIME_RE.matches(time)

/** "08:15", or null when it isn't a quarter hour of a day. */
fun briefingTime(hour: Int, minute: Int): String? =
    (hour.toString().padStart(2, '0') + ":" + minute.toString().padStart(2, '0')).takeIf { briefingTimeOk(it) }

/** The phone's zone id if the server can take it ("Europe/Berlin"); null for offsets such as "GMT+02:00". */
fun briefingZone(id: String): String? = id.takeIf { BRIEFING_ZONE_RE.matches(it) }
