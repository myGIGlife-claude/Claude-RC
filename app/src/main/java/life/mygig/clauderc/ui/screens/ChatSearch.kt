package life.mygig.clauderc.ui.screens

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import life.mygig.clauderc.api.ChatMessage

/** Indexes (in [messages]) of the messages whose text contains [query], case-insensitive. Tool rows never match; a blank query matches nothing. */
fun findMatches(messages: List<ChatMessage>, query: String): List<Int> {
    val q = query.trim()
    if (q.isEmpty()) return emptyList()
    return messages.indices.filter { messages[it].role != "tool" && messages[it].text.contains(q, ignoreCase = true) }
}

/** The loaded conversation as plain text: "You:" / "Claude:" paragraphs, tool rows skipped, files as their names. */
fun conversationText(messages: List<ChatMessage>): String = messages.mapNotNull { m ->
    when (m.role) {
        "user" -> "You:\n" + m.text
        "assistant" -> "Claude:\n" + m.text
        "file" -> "Claude sent: " + m.files.joinToString(", ") { it.substringAfterLast('/') }
        else -> null   // tool steps and anything unknown
    }
}.joinToString("\n\n")

/** The search field under the chat's top bar: "n of m", previous/next, close. [current] is an index into the matches. */
@Composable
fun ChatSearchBar(query: String, onQuery: (String) -> Unit, count: Int, current: Int, onStep: (Int) -> Unit, onClose: () -> Unit) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { if (query.isEmpty()) focus.requestFocus() }   // opened from "Search all chats": show the match, not the keyboard
    Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        OutlinedTextField(
            value = query, onValueChange = onQuery, singleLine = true, placeholder = { Text("Search this chat") },
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search), keyboardActions = KeyboardActions(onSearch = { onStep(1) }),
            modifier = Modifier.weight(1f).focusRequester(focus).onPreviewKeyEvent { e ->
                if (e.type == KeyEventType.KeyDown && e.key == Key.Escape) { onClose(); true } else false
            },
        )
        Text(
            if (query.isBlank()) "" else if (count == 0) "none" else "${current + 1} of $count",
            style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 6.dp),
        )
        IconButton(onClick = { onStep(-1) }, enabled = count > 0) { Icon(Icons.Filled.KeyboardArrowUp, contentDescription = "Previous match") }
        IconButton(onClick = { onStep(1) }, enabled = count > 0) { Icon(Icons.Filled.KeyboardArrowDown, contentDescription = "Next match") }
        IconButton(onClick = onClose) { Icon(Icons.Filled.Close, contentDescription = "Close search") }
    }
}
