package life.mygig.clauderc.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import life.mygig.clauderc.api.BRIEFING_MINUTES
import life.mygig.clauderc.api.Briefing
import life.mygig.clauderc.api.briefingTime
import life.mygig.clauderc.ui.MainViewModel
import life.mygig.clauderc.ui.components.CalmDivider
import life.mygig.clauderc.ui.components.CalmGroup
import life.mygig.clauderc.ui.components.Health
import life.mygig.clauderc.ui.components.RowChevron
import life.mygig.clauderc.ui.components.SectionLabel
import life.mygig.clauderc.ui.components.StatusDot
import life.mygig.clauderc.ui.vm.BriefingLine
import life.mygig.clauderc.ui.vm.BriefingUi
import life.mygig.clauderc.ui.vm.briefingHeadline
import life.mygig.clauderc.ui.vm.briefingSections
import life.mygig.clauderc.ui.vm.briefingSince

/** The row on the Sessions screen that opens the briefing. */
@Composable
fun BriefingRow(vm: MainViewModel) {
    CalmGroup {
        Row(
            Modifier.fillMaxWidth().clickable(onClickLabel = "Open the briefing", role = Role.Button) { vm.briefing.open() }
                .heightIn(min = 48.dp).padding(start = 16.dp, top = 10.dp, bottom = 10.dp, end = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Column(Modifier.weight(1f)) {
                Text("Briefing", style = MaterialTheme.typography.titleMedium)
                Text("What happened since you last looked", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            RowChevron()
        }
    }
}

/** What happened on the server since the last briefing, over the whole app. */
@Composable
fun BriefingScreen(vm: MainViewModel) {
    val ui by vm.briefing.ui.collectAsStateWithLifecycle()
    if (!ui.open) return
    Dialog(onDismissRequest = { vm.briefing.close() }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        DialogKeyboardFix()
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            BriefingContent(ui, onClose = { vm.briefing.close() }, onRefresh = { vm.briefing.refresh() }, onShown = { vm.briefing.shown() })
        }
    }
}

@Composable
private fun BriefingContent(ui: BriefingUi, onClose: () -> Unit, onRefresh: () -> Unit, onShown: () -> Unit) {
    val data = ui.data
    Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onClose) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Close the briefing") }
            Spacer(Modifier.weight(1f))
            if (data != null) IconButton(onClick = onRefresh, enabled = !ui.loading) { Icon(Icons.Filled.Refresh, contentDescription = "Refresh the briefing") }
        }
        if (ui.loading && data != null) LinearProgressIndicator(Modifier.fillMaxWidth())
        Column(
            Modifier.weight(1f).align(Alignment.CenterHorizontally).widthIn(max = 640.dp).fillMaxWidth()
                .verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                "Briefing", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(start = 4.dp).semantics { heading() },
            )
            ui.error?.let { BriefingError(it, onRefresh) }
            if (data != null) {
                BriefingBody(data)
                // Only once this answer has been drawn does the server count it as seen.
                LaunchedEffect(ui.fetchedAt) { withFrameNanos { }; onShown() }
            } else if (ui.loading) {
                Column(
                    Modifier.fillMaxWidth().padding(vertical = 48.dp),
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    CircularProgressIndicator()
                    Text("Asking the server. This can take a few seconds.", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

@Composable
private fun BriefingError(text: String, onRetry: () -> Unit) {
    CalmGroup {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("Couldn't load the briefing", style = MaterialTheme.typography.titleMedium)
            Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            FilledTonalButton(onClick = onRetry, modifier = Modifier.heightIn(min = 48.dp)) { Text("Try again") }
        }
    }
}

@Composable
private fun BriefingBody(b: Briefing) {
    val sections = remember(b) { briefingSections(b) }
    val since = remember(b) { briefingSince(b) }
    Column(Modifier.padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(briefingHeadline(b), style = MaterialTheme.typography.titleMedium)
        if (since.isNotEmpty()) Text(since, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    if (sections.isEmpty()) Text("The server had no details to add.", Modifier.padding(horizontal = 4.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    sections.forEach { s ->
        SectionLabel(s.title, Modifier.semantics { heading() })
        CalmGroup { s.lines.forEachIndexed { i, l -> if (i > 0) CalmDivider(); BriefingLineRow(l) } }
    }
}

@Composable
private fun BriefingLineRow(l: BriefingLine) {
    Row(
        Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (l.warn) StatusDot(Health.WARN, contentDescription = "Needs attention")
        Column(Modifier.weight(1f)) {
            Text(l.title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Medium)
            if (l.detail.isNotEmpty()) Text(l.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

// ---- Settings › App › Notifications ------------------------------------------------------

/** "Morning briefing" with its time, and "Show live progress". Only shown with push set up and a new enough server. */
@Composable
fun BriefingSettings(vm: MainViewModel) {
    val ui by vm.briefing.settings.collectAsStateWithLifecycle()
    var picking by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { vm.briefing.loadSettings() }
    val time = ui.schedule?.time
    SwitchRow(
        "Morning briefing",
        if (time == null) "One push a day with what happened on the server" else "Every day at $time" + (ui.schedule?.tz?.let { " ($it)" } ?: ""),
        checked = time != null, enabled = ui.schedule != null && !ui.savingSchedule,
    ) { vm.briefing.setBriefing(it) }
    if (time != null) {
        OutlinedButton(onClick = { picking = true }, enabled = !ui.savingSchedule, modifier = Modifier.heightIn(min = 48.dp)) { Text("Change the time") }
    }
    SwitchRow(
        "Show live progress",
        "A quiet notification while Claude works, with the time and the steps done",
        checked = ui.progress == true, enabled = ui.progress != null && !ui.savingProgress,
    ) { vm.briefing.setProgress(it) }
    if (ui.failed) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Couldn't read these two from the server.", Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            TextButton(onClick = { vm.briefing.loadSettings() }) { Text("Try again") }
        }
    }
    if (picking) QuarterHourDialog(time ?: "08:00", onDismiss = { picking = false }) { picking = false; vm.briefing.setTime(it) }
}

@Composable
private fun SwitchRow(title: String, detail: String, checked: Boolean, enabled: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().toggleable(value = checked, enabled = enabled, role = Role.Switch, onValueChange = onChange).heightIn(min = 48.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title)
            Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(checked = checked, onCheckedChange = null, enabled = enabled)
    }
}

/** An hour and one of its quarters: the server only takes those. */
@Composable
private fun QuarterHourDialog(current: String, onDismiss: () -> Unit, onPick: (String) -> Unit) {
    var hour by remember { mutableIntStateOf(current.substringBefore(':').toIntOrNull() ?: 8) }
    var minute by remember { mutableIntStateOf(current.substringAfter(':').toIntOrNull() ?: 0) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Briefing time") },
        text = {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                NumberMenu("Hour", hour, (0..23).toList()) { hour = it }
                Text(":", style = MaterialTheme.typography.titleLarge)
                NumberMenu("Minutes", minute, BRIEFING_MINUTES) { minute = it }
            }
        },
        confirmButton = { TextButton(onClick = { briefingTime(hour, minute)?.let(onPick) ?: onDismiss() }) { Text("Save") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
private fun NumberMenu(label: String, value: Int, options: List<Int>, onPick: (Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    fun two(n: Int) = n.toString().padStart(2, '0')
    Box {
        OutlinedButton(onClick = { open = true }, modifier = Modifier.heightIn(min = 48.dp).semantics { contentDescription = "$label, ${two(value)}" }) {
            Text(two(value), style = MaterialTheme.typography.titleLarge)
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            options.forEach { n -> DropdownMenuItem(text = { Text(two(n)) }, onClick = { open = false; onPick(n) }) }
        }
    }
}
