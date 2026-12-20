package life.mygig.clauderc.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import life.mygig.clauderc.api.ChangedFile
import life.mygig.clauderc.ui.MainViewModel
import life.mygig.clauderc.ui.vm.PatchLine
import life.mygig.clauderc.ui.vm.classifyPatch

/** Files Claude changed in the chat's folder (uncommitted, against HEAD), read-only. Data lives in memory only. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChangesSheet(vm: MainViewModel, onClose: () -> Unit) {
    val changes by vm.chats.changes.collectAsStateWithLifecycle()
    LaunchedEffect(Unit) { vm.chats.loadChanges() }
    ModalBottomSheet(onDismissRequest = onClose, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 28.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Changes", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                TextButton(onClick = { vm.chats.loadChanges() }) { Text("Refresh") }
            }
            val c = changes
            when {
                c == null -> Text("Loading…", color = MaterialTheme.colorScheme.onSurfaceVariant)
                !c.git -> Text("Not a git folder", color = MaterialTheme.colorScheme.onSurfaceVariant)
                c.files.isEmpty() && c.untracked.isEmpty() -> Text("No changes", color = MaterialTheme.colorScheme.onSurfaceVariant)
                else -> {
                    if (c.branch.isNotBlank()) Text("Branch ${c.branch}", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (c.stat.isNotBlank()) Text(c.stat, fontFamily = FontFamily.Monospace, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.horizontalScroll(rememberScrollState()))
                    if (c.cutTotal) Text("Too much to show: some files have no patch.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
                        Column {
                            c.files.forEachIndexed { i, f ->
                                if (i > 0) HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
                                FileChange(f)
                            }
                        }
                    }
                    if (c.untracked.isNotEmpty()) {
                        Text("NEW FILES (NOT TRACKED)", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold, letterSpacing = 1.1.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 6.dp))
                        c.untracked.forEach { Text(it, fontFamily = FontFamily.Monospace, fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis) }
                    }
                }
            }
        }
    }
}

@Composable
private fun FileChange(f: ChangedFile) {
    var open by rememberSaveable(f.path) { mutableStateOf(false) }
    val note = when { f.hidden -> "hidden (secret-looking name)"; f.binary -> "binary"; f.cut || f.patch == null -> "too big to show"; else -> null }
    val canOpen = !f.patch.isNullOrEmpty() && !f.hidden && !f.binary
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().minimumInteractiveComponentSize()
                .then(if (canOpen) Modifier.semantics { stateDescription = if (open) "Expanded" else "Collapsed" }.clickable(onClickLabel = if (open) "Hide changes" else "Show changes", role = Role.Button) { open = !open } else Modifier)
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Column(Modifier.weight(1f)) {
                Text(f.path, fontFamily = FontFamily.Monospace, fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (note != null) Text(note, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (!f.binary) {
                Text("+${f.added}", color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelMedium)
                Text("-${f.removed}", color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.labelMedium)
            }
        }
        if (open && canOpen) {
            val lines = remember(f.patch) { classifyPatch(f.patch.orEmpty()) }
            Column(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(bottom = 8.dp)) {
                lines.forEach { (kind, text) ->
                    val bg = when (kind) {
                        PatchLine.Added -> MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.5f)
                        PatchLine.Removed -> MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.5f)
                        else -> androidx.compose.ui.graphics.Color.Transparent
                    }
                    val fg = if (kind == PatchLine.Context) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant
                    Text(text.ifEmpty { " " }, fontFamily = FontFamily.Monospace, fontSize = 11.sp, color = if (kind == PatchLine.Added || kind == PatchLine.Removed) MaterialTheme.colorScheme.onSurface else fg, softWrap = false, modifier = Modifier.fillMaxWidth().background(bg).padding(horizontal = 16.dp))
                }
            }
        }
    }
}
