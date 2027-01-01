package life.mygig.clauderc.api

import kotlinx.serialization.Serializable

/** restart-all-start / restart-all-status ("Save and restart") arrived with server script API 63; older servers only offer the plain restart. */
const val SAVE_RESTART_MIN_SCRIPT_API = 63

@Serializable
data class RestartAllSession(val session: String, val state: String = "")

/** Answer of restart-all-start and restart-all-status. Times are epoch seconds (0 = never). */
@Serializable
data class RestartAllStatus(
    val running: Boolean = false,
    val started: Long = 0,
    val finished: Long = 0,
    val sessions: List<RestartAllSession> = emptyList(),
)

private val RESTARTED = setOf("restarted", "resumed", "fresh", "answer")
private val LEFT_ALONE = setOf("question", "late", "failed")

/** One line for the card's title. */
fun restartAllTitle(s: RestartAllStatus): String {
    val done = s.sessions.count { it.state in RESTARTED }
    return when {
        s.running -> "Saving and restarting: $done of ${s.sessions.size} done"
        s.finished == 0L -> "The restart stopped early: $done of ${s.sessions.size} done"
        else -> "Restarted $done of ${s.sessions.size}"
    }
}

fun restartAllLabel(state: String): String = when (state) {
    "waiting" -> "Waiting its turn"
    "saving" -> "Saving its place"
    "restarting" -> "Restarting"
    "resuming" -> "Restarted, picking up its work"
    "restarted" -> "Restarted"
    "resumed" -> "Restarted and back at work"
    "fresh" -> "Restarted, but with a new conversation"
    "answer" -> "Restarted, needs you"
    "question" -> "Left alone: it has a question for you"
    "late" -> "Left alone: it didn't finish in time"
    "failed" -> "Couldn't restart it"
    else -> state
}

fun restartAllTone(state: String): QueueTone = when (state) {
    "restarted", "resumed" -> QueueTone.OK
    "fresh", "answer" -> QueueTone.WARN
    in LEFT_ALONE -> QueueTone.WARN
    else -> QueueTone.IDLE
}
