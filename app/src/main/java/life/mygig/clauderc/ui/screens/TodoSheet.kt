package life.mygig.clauderc.ui.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import life.mygig.clauderc.api.TodoItem

/** Chip text: "3/7 tasks", plus what Claude is doing now. */
internal fun todoChipText(todos: List<TodoItem>): String {
    val doing = todos.firstOrNull { it.status == "in_progress" }
    val head = "${todos.count { it.status == "completed" }}/${todos.size} tasks"
    return if (doing == null) head else head + " · " + (doing.active?.takeIf { it.isNotBlank() } ?: doing.content)
}

/** Top-of-chat chip for Claude's task list; tap opens [TodoSheet]. */
@Composable
fun TodoChip(todos: List<TodoItem>, onClick: () -> Unit) {
    AssistChip(onClick = onClick, label = { Text(todoChipText(todos), maxLines = 1, overflow = TextOverflow.Ellipsis) }, modifier = Modifier.padding(horizontal = 12.dp))
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TodoSheet(todos: List<TodoItem>, onClose: () -> Unit) {
    ModalBottomSheet(onDismissRequest = onClose, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 28.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("Tasks", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            todos.forEach { t ->
                val done = t.status == "completed"
                val doing = t.status == "in_progress"
                Surface(
                    Modifier.fillMaxWidth().semantics(mergeDescendants = true) { stateDescription = if (done) "Done" else if (doing) "In progress" else "To do" },
                    shape = RoundedCornerShape(12.dp),
                    color = if (doing) MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.6f) else MaterialTheme.colorScheme.surfaceContainerLow,
                ) {
                    Row(Modifier.padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = done, onCheckedChange = null, enabled = false, modifier = Modifier.padding(8.dp).clearAndSetSemantics {})
                        Text(
                            if (doing) t.active?.takeIf { it.isNotBlank() } ?: t.content else t.content,
                            style = MaterialTheme.typography.bodyMedium, fontWeight = if (doing) FontWeight.SemiBold else FontWeight.Normal,
                            color = if (done) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier.padding(vertical = 10.dp),
                        )
                    }
                }
            }
        }
    }
}
