package life.mygig.clauderc.notify

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringSetPreferencesKey
import java.io.IOException
import kotlinx.coroutines.runBlocking
import life.mygig.clauderc.MainActivity
import life.mygig.clauderc.R
import life.mygig.clauderc.api.GENERAL_CHAT_ID_RE
import life.mygig.clauderc.api.PROJECT_NAME_RE
import life.mygig.clauderc.data.sessionWatchStore
import life.mygig.clauderc.widget.WidgetLink

// ---- The messages and their order (pure, unit-tested) ------------------------------------

enum class ProgressState { START, UPDATE, END }

/** One live progress push. [started] = epoch seconds of the turn; (started, seq) only grows for a session. */
data class ProgressMessage(val state: ProgressState, val session: String, val done: Int, val total: Int, val started: Long, val seq: Long)

/** The newest message seen for a session. */
data class ProgressMark(val started: Long, val seq: Long, val ended: Boolean)

private const val DAY = 86_400L
/** Messages of older turns are refused, so a mark this old can be forgotten without an old turn coming back. */
private const val MAX_AGE = 7 * DAY
private const val MAX_STEPS = 10_000L
private val DIGITS = Regex("^[0-9]{1,12}$")

/** The push's fields if every one of them makes sense, else null. */
fun parseProgress(d: Map<String, String>, nowSec: Long): ProgressMessage? {
    fun num(key: String, range: LongRange): Long? = d[key]?.takeIf { DIGITS.matches(it) }?.toLong()?.takeIf { it in range }
    val state = when (d["state"]) {
        "start" -> ProgressState.START
        "update" -> ProgressState.UPDATE
        "end" -> ProgressState.END
        else -> return null
    }
    val session = d["session"]?.takeIf { PROJECT_NAME_RE.matches(it) } ?: return null
    val total = num("total", 0..MAX_STEPS) ?: return null
    val done = num("done", 0..total) ?: return null
    val started = num("started", (nowSec - MAX_AGE)..(nowSec + DAY)) ?: return null   // a day ahead: the phone's clock may be off
    val seq = num("seq", 1..Long.MAX_VALUE) ?: return null
    return ProgressMessage(state, session, done.toInt(), total.toInt(), started, seq)
}

/** Whether [m] is news after [last]. Nothing of a turn counts after its end, whatever its number. */
fun acceptProgress(last: ProgressMark?, m: ProgressMessage): Boolean = when {
    last == null || m.started > last.started -> true
    m.started < last.started || last.ended -> false
    else -> m.seq > last.seq
}

fun ProgressMessage.mark() = ProgressMark(started, seq, state == ProgressState.END)

/** Saved as `session|started|seq|0 or 1`; a line that doesn't read is dropped. */
fun decodeProgressMarks(saved: Set<String>): Map<String, ProgressMark> = saved.mapNotNull { line ->
    val p = line.split('|')
    val started = p.getOrNull(1)?.toLongOrNull()
    val seq = p.getOrNull(2)?.toLongOrNull()
    if (p.size != 4 || started == null || seq == null) null else p[0] to ProgressMark(started, seq, p[3] == "1")
}.toMap()

fun encodeProgressMarks(marks: Map<String, ProgressMark>, nowSec: Long): Set<String> =
    marks.filterValues { it.started >= nowSec - MAX_AGE }.map { (name, m) -> "$name|${m.started}|${m.seq}|${if (m.ended) 1 else 0}" }.toSet()

// ---- The notification ------------------------------------------------------------------

/** One quiet, ongoing notification per working session, driven by the server's `kind: "progress"` pushes. */
object Progress {
    private const val CHANNEL = "progress"
    private const val TAG = "progress:"   // + the session name, so sessions can't share a notification
    private const val ID = 1
    /** A lost "end" can't leave it forever; every message starts the hour again. */
    private const val TIMEOUT_MS = 60 * 60 * 1000L
    private val MARKS = stringSetPreferencesKey("progress_marks")

    /** [show] = notifications are on; the order is kept, and an end still clears, when they are off. One at a time. */
    @Synchronized
    fun handle(ctx: Context, data: Map<String, String>, show: Boolean) {
        val now = System.currentTimeMillis() / 1000
        val m = parseProgress(data, now) ?: return
        var news = false
        try {
            runBlocking {
                ctx.sessionWatchStore.edit { p ->
                    val marks = decodeProgressMarks(p[MARKS].orEmpty())
                    news = acceptProgress(marks[m.session], m)
                    if (news) { p[MARKS] = encodeProgressMarks(marks + (m.session to m.mark()), now) }
                }
            }
        } catch (_: IOException) {
            return   // the order can't be checked: better no update than a wrong one (the hour's timeout still clears it)
        }
        if (!news) return
        if (m.state == ProgressState.END || !show) NotificationManagerCompat.from(ctx).cancel(TAG + m.session, ID) else notify(ctx, m)
    }

    /** Notifications were turned off, or the app moved to another server. */
    fun clear(ctx: Context) {
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.activeNotifications.filter { it.tag?.startsWith(TAG) == true }.forEach { nm.cancel(it.tag, it.id) }
    }

    private fun notify(ctx: Context, m: ProgressMessage) {
        if (!SessionWatcher.allowed(ctx)) return
        ctx.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "Live progress", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) },
        )
        // The action makes each session's intent its own even if two request codes collide.
        val open = PendingIntent.getActivity(
            ctx, m.session.hashCode(),
            Intent(ctx, MainActivity::class.java).setAction(TAG + m.session)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                .putExtra(WidgetLink.EXTRA_OPEN, WidgetLink.OPEN_SESSION)
                .putExtra(WidgetLink.EXTRA_SESSION, m.session),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val general = m.session.startsWith("chat-") && GENERAL_CHAT_ID_RE.matches(m.session.removePrefix("chat-"))
        val b = NotificationCompat.Builder(ctx, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_clauderc)
            .setColor(0xFFD97757.toInt())
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setContentTitle((if (general) "General chat" else m.session) + " is working")
            .setContentText(if (m.total > 0) "${m.done} of ${m.total} steps done" else "Claude is on it")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setWhen(minOf(m.started * 1000, System.currentTimeMillis()))
            .setShowWhen(true)
            .setUsesChronometer(true)
            .setTimeoutAfter(TIMEOUT_MS)
            .setContentIntent(open)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(
                NotificationCompat.Builder(ctx, CHANNEL)
                    .setSmallIcon(R.drawable.ic_stat_clauderc)
                    .setContentTitle("cLaudeRC")
                    .setContentText("A session is working")
                    .build(),
            )
        if (m.total > 0) {
            // ProgressStyle's own scale is 0-100.
            if (Build.VERSION.SDK_INT >= 36) b.setStyle(NotificationCompat.ProgressStyle().setProgress(m.done * 100 / m.total))
            else b.setProgress(m.total, m.done, false)
        }
        @Suppress("MissingPermission")
        NotificationManagerCompat.from(ctx).notify(TAG + m.session, ID, b.build())
    }
}
