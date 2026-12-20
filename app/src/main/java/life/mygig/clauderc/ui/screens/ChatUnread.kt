package life.mygig.clauderc.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.Box
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.datastore.preferences.core.intPreferencesKey
import life.mygig.clauderc.data.CachedPrefs
import life.mygig.clauderc.data.cached
import life.mygig.clauderc.data.chatSeenStore

/**
 * "Changed since you last opened it": per session name, a hash of what the session list showed (never the text itself).
 * No server field says the chat changed, so the list's one-line preview (plus a general chat's updated time) stands in for it.
 */
class ChatSeen private constructor(private val prefs: CachedPrefs) {
    private val state = mutableStateMapOf<String, Int>()   // reads inside composition recompose when a chat is marked

    private fun seen(session: String): Int? = state[session] ?: prefs.get()[intPreferencesKey(session)]

    fun mark(session: String, token: Int) {
        if (seen(session) == token) return
        state[session] = token
        prefs.edit { it[intPreferencesKey(session)] = token }
    }

    /** A chat nobody has opened yet has no baseline, so it gets one here instead of showing a dot for old history. */
    fun unread(session: String, token: Int): Boolean = seen(session).let { it != null && it != token }
    fun hasBaseline(session: String): Boolean = seen(session) != null

    companion object {
        @Volatile private var instance: ChatSeen? = null
        fun of(context: android.content.Context): ChatSeen = instance ?: synchronized(this) {
            instance ?: ChatSeen(context.applicationContext.chatSeenStore.cached()).also { instance = it }
        }
    }
}

/** What changes when the chat does: the list's preview line and, for general chats, the updated time. */
fun unreadToken(preview: String, updatedAt: Long = 0): Int = 31 * previewLine(preview).hashCode() + updatedAt.hashCode()

/** A small dot for a session changed since it was last opened. Draws nothing otherwise; [token] must change with the chat. */
@Composable
fun UnreadDot(session: String, token: Int, show: Boolean = true) {
    if (session.isEmpty() || !show) return
    val seen = ChatSeen.of(LocalContext.current)
    LaunchedEffect(session) { if (!seen.hasBaseline(session)) seen.mark(session, token) }
    if (seen.unread(session, token)) {
        Box(Modifier.size(8.dp).background(MaterialTheme.colorScheme.primary, CircleShape).semantics { contentDescription = "New activity since you last opened this chat" })
    }
}
