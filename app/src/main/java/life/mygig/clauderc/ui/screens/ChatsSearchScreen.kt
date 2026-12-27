package life.mygig.clauderc.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import life.mygig.clauderc.api.ChatHit
import life.mygig.clauderc.ui.MainViewModel
import life.mygig.clauderc.ui.components.CalmDivider
import life.mygig.clauderc.ui.components.groupedShape
import life.mygig.clauderc.ui.vm.isoSeconds
import life.mygig.clauderc.ui.vm.relativeTime

/** Search in every chat, general and code. A hit's chat opens over the results, so closing it comes back here. */
@Composable
fun ChatsSearchScreen(vm: MainViewModel) {
    val state by vm.chatsSearch.ui.collectAsStateWithLifecycle()
    val u = state ?: return
    val opening by vm.general.opening.collectAsStateWithLifecycle()
    var text by rememberSaveable { mutableStateOf(u.q) }
    Dialog(onDismissRequest = { vm.chatsSearch.close() }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        DialogKeyboardFix()
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding().imePadding(), horizontalAlignment = Alignment.CenterHorizontally) {
                Row(Modifier.fillMaxWidth().padding(start = 4.dp, end = 12.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { vm.chatsSearch.close() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") }
                    Text("Search all chats", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
                }
                Column(Modifier.weight(1f).widthIn(max = 720.dp).fillMaxWidth()) {
                    SearchField(text, { text = it }, "Words in any chat", takeFocus = u.q.isEmpty()) { vm.chatsSearch.search(text) }
                    val found = u.hits
                    // A chat that wouldn't open says so above the results, which stay.
                    if (u.error != null) PaneNote(u.error, error = true, onRetry = if (found == null && u.q.isNotEmpty()) ({ vm.chatsSearch.search(text) }) else null)
                    when {
                        u.loading -> PaneLoading("Searching…")
                        found == null && u.error != null -> {}
                        found == null -> PaneNote("Finds your messages and Claude's replies in running code chats and all general chats.")
                        found.hits.isEmpty() -> PaneNote(if (found.cut) "Nothing found in the time allowed. Try other words." else "Nothing found for “${u.q}”.")
                        else -> {
                            val now = System.currentTimeMillis() / 1000
                            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp)) {
                                itemsIndexed(found.hits) { i, h ->
                                    ChatHitRow(i, found.hits.size, h, u.q, now, opening = opening != null && opening == h.general, enabled = opening == null) { vm.chatsSearch.openHit(h) }
                                }
                                if (found.cut) item { PaneNote("There may be more: only the newest are shown, up to 3 for each chat.") }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ChatHitRow(index: Int, count: Int, h: ChatHit, words: String, now: Long, opening: Boolean, enabled: Boolean, onClick: () -> Unit) {
    Surface(Modifier.fillMaxWidth(), shape = groupedShape(index, count), color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Column {
            if (index > 0) CalmDivider()
            Row(
                Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.clickable(enabled = enabled, onClickLabel = "Open chat", role = Role.Button, onClick = onClick)
                    .heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(h.title.trim().ifEmpty { "Untitled chat" }, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        listOf(
                            if (h.role == "assistant") "Claude" else "You",
                            relativeTime(isoSeconds(h.ts), now),
                            if (h.general != null && h.session.isEmpty()) "stopped, opens again" else "",
                        ).filter { it.isNotEmpty() }.joinToString(" · "),
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Text(highlighted(h.snippet, words, ignoreCase = true), style = MaterialTheme.typography.bodyMedium, maxLines = 4, overflow = TextOverflow.Ellipsis)
                }
                if (opening) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
            }
        }
    }
}
