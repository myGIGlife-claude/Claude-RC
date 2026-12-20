package life.mygig.clauderc.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.serialization.json.JsonPrimitive
import life.mygig.clauderc.api.ToolInfo
import life.mygig.clauderc.ui.components.Hub
import life.mygig.clauderc.ui.components.Terminal
import life.mygig.clauderc.ui.components.Visibility
import life.mygig.clauderc.ui.vm.DiffLine
import life.mygig.clauderc.ui.vm.HUNK_BREAK
import life.mygig.clauderc.ui.vm.editHunks
import life.mygig.clauderc.ui.vm.toolSummary

private fun toolIcon(key: String): ImageVector = when (key) {
    "terminal" -> Icons.Filled.Terminal
    "file" -> Icons.Filled.Visibility
    "edit" -> Icons.Filled.Edit
    "search", "web" -> Icons.Filled.Search
    "agent" -> Icons.Filled.Hub
    "todo" -> Icons.Filled.Check
    else -> Icons.Filled.Settings
}

/** One tool call: a single line (icon, title, subtitle, "failed"); tap to open the command and output, the diff Claude made, or the pattern. */
@Composable
fun ToolCard(id: String, tool: ToolInfo) {
    var open by rememberSaveable(id) { mutableStateOf(false) }
    val sum = remember(tool) { toolSummary(tool) }
    val isEdit = tool.name == "Edit" || tool.name == "MultiEdit" || tool.name == "Write"
    Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Column {
            Row(
                Modifier.fillMaxWidth().minimumInteractiveComponentSize()
                    .semantics { stateDescription = if (open) "Expanded" else "Collapsed" }
                    .clickable(onClickLabel = if (open) "Hide details" else "Show details", role = Role.Button) { open = !open }
                    .padding(horizontal = 10.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(toolIcon(sum.icon), contentDescription = null, modifier = Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(sum.title, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                Text(sum.subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                if (sum.failed) Surface(shape = RoundedCornerShape(6.dp), color = MaterialTheme.colorScheme.errorContainer) {
                    Text("failed", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onErrorContainer, modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp))
                }
            }
            if (open) Column(Modifier.fillMaxWidth().padding(horizontal = 10.dp).padding(bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                val result = tool.result
                when {
                    isEdit -> {
                        Text("As Claude edited", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        val hunks = remember(tool) { editHunks(tool) }
                        if (hunks.isEmpty()) Text("No change to show", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        else DiffBox(hunks)
                    }
                    tool.name == "Bash" -> {
                        Mono((tool.input["command"] as? JsonPrimitive)?.content ?: sum.subtitle)
                        result?.text?.let { Mono(it) }
                    }
                    else -> {
                        if (sum.subtitle.isNotEmpty()) Mono(sum.subtitle)
                        if (result?.text != null) Mono(result.text)
                        else if (result != null && result.lines > 0) Text("${result.lines} lines", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                if (result?.cut == true) Text("output truncated", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun Mono(text: String) {
    Text(text, fontFamily = FontFamily.Monospace, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurface, modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), softWrap = false)
}

@Composable
private fun DiffBox(lines: List<DiffLine>) {
    Column(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())) {
        lines.forEach { l ->
            val bg = when (l.kind) {
                '+' -> MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.5f)
                '-' -> MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.5f)
                else -> Color.Transparent
            }
            if (l.kind == HUNK_BREAK) Text("···", fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            else Text(
                (if (l.kind == ' ') "  " else "${l.kind} ") + l.text, fontFamily = FontFamily.Monospace, fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurface, softWrap = false, modifier = Modifier.background(bg),
            )
        }
    }
}
