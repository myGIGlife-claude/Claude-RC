package life.mygig.clauderc.ui.screens

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import life.mygig.clauderc.ui.components.Mic

/**
 * Adds dictated text to the draft: after what is already typed, one space between (none after a
 * line break), runs of spaces in the dictated text squeezed. The draft is never replaced.
 */
internal fun mergeDictation(draft: String, said: String): String {
    val add = said.trim().replace(Regex("[ \\t]+"), " ")
    if (add.isEmpty()) return draft
    if (draft.isBlank()) return add
    if (draft.endsWith("\n")) return draft + add
    return draft.trimEnd(' ', '\t') + " " + add
}

/** How this phone can dictate: listening inside the app, the system's speech screen, or not at all. */
internal enum class DictationMode { InApp, SystemScreen, None }

/**
 * The composer's dictation: in-app listening with live partial text ([SpeechRecognizer]); the
 * system speech screen when no recognition service is bound-able; nothing (button hidden) when
 * neither exists. [onText] gets the final words; [onMessage] the plain line for the snackbar.
 */
internal class Dictation(private val context: Context, private val onText: (String) -> Unit, private val onMessage: (String) -> Unit) {
    val mode: DictationMode = when {
        SpeechRecognizer.isRecognitionAvailable(context) -> DictationMode.InApp
        speechIntent().resolveActivity(context.packageManager) != null -> DictationMode.SystemScreen
        else -> DictationMode.None
    }
    var listening by mutableStateOf(false)
        private set
    /** What the recognizer has heard so far, shown above the text box while listening. */
    var partial by mutableStateOf("")
        private set
    private var recognizer: SpeechRecognizer? = null

    fun speechIntent(): Intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
        .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
        .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
        .putExtra(RecognizerIntent.EXTRA_PROMPT, "Say your message")

    fun hasMicPermission() = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    /** Starts listening inside the app (the microphone permission is already granted). */
    fun start() {
        if (listening) return
        val r = recognizer ?: try {
            SpeechRecognizer.createSpeechRecognizer(context).also { it.setRecognitionListener(listener); recognizer = it }
        } catch (_: Exception) {
            onMessage("Speech recognition isn't available on this phone."); return
        }
        partial = ""
        listening = true
        try { r.startListening(speechIntent()) } catch (_: Exception) { listening = false; onMessage("Couldn't start listening. Try again.") }
    }

    /** Stops listening; what was heard so far still arrives as the final result. */
    fun stop() {
        if (!listening) return
        try { recognizer?.stopListening() } catch (_: Exception) { finish(partial) }
    }

    /** Words from the system speech screen. */
    fun deliver(said: String?) { if (!said.isNullOrBlank()) onText(said) }

    fun deliverDenied() = onMessage("Allow the microphone for cLaudeRC in the phone's settings to dictate.")

    fun deliverUnavailable() = onMessage("Speech recognition isn't available on this phone.")

    fun destroy() {
        listening = false
        partial = ""
        try { recognizer?.destroy() } catch (_: Exception) {}
        recognizer = null
    }

    private fun finish(said: String?) {
        listening = false
        partial = ""
        deliver(said)
    }

    private val listener = object : RecognitionListener {
        override fun onResults(results: Bundle?) {
            finish(results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.takeIf { it.isNotBlank() } ?: partial)
        }
        override fun onPartialResults(partialResults: Bundle?) {
            partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.takeIf { it.isNotBlank() }?.let { partial = it }
        }
        override fun onError(error: Int) {
            // Whatever was already shown on screen is kept; "heard nothing" and our own stop stay quiet.
            val heard = partial
            finish(heard)
            when (error) {
                SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT, SpeechRecognizer.ERROR_CLIENT -> {}
                SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> onMessage("Allow the microphone for cLaudeRC in the phone's settings to dictate.")
                SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> onMessage("Dictation needs a connection right now. Try again.")
                SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> onMessage("The phone's speech service is busy. Try again in a moment.")
                else -> if (heard.isBlank()) onMessage("Couldn't hear that (speech error $error).")
            }
        }
        override fun onReadyForSpeech(params: Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onRmsChanged(rmsdB: Float) {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onEvent(eventType: Int, params: Bundle?) {}
    }
}

/** One [Dictation] for the composer; the recognizer is destroyed when the chat leaves, and listening stops when the app goes to the background. */
@Composable
internal fun rememberDictation(onText: (String) -> Unit, onMessage: (String) -> Unit): Dictation {
    val context = LocalContext.current
    val text by rememberUpdatedState(onText)
    val message by rememberUpdatedState(onMessage)
    val d = remember { Dictation(context.applicationContext, { text(it) }, { message(it) }) }
    DisposableEffect(d) { onDispose { d.destroy() } }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { d.stop() }
    return d
}

/** The mic in the composer: tap to listen, tap again to stop. Hidden when the phone can't dictate. */
@Composable
internal fun DictationButton(d: Dictation, enabled: Boolean) {
    if (d.mode == DictationMode.None) return
    val askMic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        if (ok) d.start() else d.deliverDenied()
    }
    val systemScreen = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { r ->
        if (r.resultCode == Activity.RESULT_OK) d.deliver(r.data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull())
    }
    val onClick: () -> Unit = {
        when {
            d.listening -> d.stop()
            d.mode == DictationMode.SystemScreen -> try { systemScreen.launch(d.speechIntent()) } catch (_: Exception) { d.deliverUnavailable() }
            d.hasMicPermission() -> d.start()
            else -> askMic.launch(Manifest.permission.RECORD_AUDIO)
        }
    }
    if (d.listening) {
        FilledTonalIconButton(onClick = onClick, modifier = Modifier.size(44.dp)) {
            Icon(Icons.Filled.Mic, contentDescription = "Stop dictation", tint = MaterialTheme.colorScheme.primary)
        }
    } else {
        IconButton(onClick = onClick, enabled = enabled, modifier = Modifier.size(44.dp)) {
            Icon(Icons.Filled.Mic, contentDescription = "Dictate a message")
        }
    }
}

/** The words heard so far, above the text box while listening. */
@Composable
internal fun DictationPartial(d: Dictation) {
    if (!d.listening) return
    Text(
        d.partial.ifBlank { "Listening…" }, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
        maxLines = 3, overflow = TextOverflow.Ellipsis,
        modifier = Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = 6.dp).semantics { liveRegion = LiveRegionMode.Polite },
    )
}
