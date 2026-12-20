package life.mygig.clauderc.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.collectAsState
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import life.mygig.clauderc.ui.MainViewModel
import life.mygig.clauderc.ui.vm.generalTitle

/**
 * "Send to…": shown when another app shared something and the app is unlocked. Picking a chat opens it with the
 * text in its draft and the files uploading; nothing is sent until Send is pressed.
 */
@Composable
fun ShareTarget(vm: MainViewModel) {
    val payload by vm.share.collectAsState()
    val unlocked by vm.unlocked.collectAsState()
    val sessions by vm.sessions.collectAsState()
    val generals by vm.general.chats.collectAsState()
    val p = payload ?: return
    if (!unlocked) return   // App lock is the only gate: nothing shows before it is passed

    val summary = buildList {
        if (p.text.isNotBlank()) add("text")
        if (p.uris.isNotEmpty()) add(if (p.uris.size == 1) "1 file" else "${p.uris.size} files")
    }.joinToString(" and ")

    AlertDialog(
        onDismissRequest = { vm.dismissShare() },
        title = { Text("Send $summary to…") },
        text = {
            LazyColumn(Modifier.heightIn(max = 360.dp)) {
                item { ShareRow("New general chat", null) { vm.completeShare(null) } }
                items(sessions, key = { it.name }) { s ->
                    val title = if (s.general) generals.firstOrNull { it.id == s.chatId }?.let { generalTitle(it) } ?: "Chat" else s.project
                    ShareRow(title, if (s.general) "General chat" else "Code chat") { vm.completeShare(s.name) }
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = { vm.dismissShare() }) { Text("Cancel") } },
    )
}

@Composable
private fun ShareRow(title: String, subtitle: String?, onClick: () -> Unit) {
    Column(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(onClick = onClick).padding(vertical = 8.dp)) {
        Text(title, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (subtitle != null) Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
