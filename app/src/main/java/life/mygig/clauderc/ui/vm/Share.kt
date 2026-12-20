package life.mygig.clauderc.ui.vm

/*
 * Share-sheet intake: the pure part (no Android), unit-tested on the JVM. MainActivity reads the
 * Intent thinly and hands the raw strings here; everything incoming is untrusted.
 */

/** The longest text taken from a share (more is cut). */
const val SHARE_TEXT_MAX = 20_000
/** Same cap as the photo picker. */
const val SHARE_ITEMS_MAX = PHOTO_PICK_MAX

/** What another app shared: [text] for the chat box, [uris] (content URIs as text) for the upload path. */
data class SharePayload(val text: String, val uris: List<String>)

private const val ACTION_SEND = "android.intent.action.SEND"
private const val ACTION_SEND_MULTIPLE = "android.intent.action.SEND_MULTIPLE"

/**
 * Null when nothing usable was shared. Only `content://` URIs are kept: a `file://` path would be read
 * with our own permissions, outside what the sender granted. Duplicates go, order stays, at most [SHARE_ITEMS_MAX].
 */
fun parseShare(action: String?, text: String?, uris: List<String>): SharePayload? {
    if (action != ACTION_SEND && action != ACTION_SEND_MULTIPLE) return null
    val clean = uris.filter { it.startsWith("content://", ignoreCase = true) && it.length <= 2048 }
        .distinct().take(SHARE_ITEMS_MAX)
    val t = text.orEmpty().filter { it == '\n' || it == '\t' || it >= ' ' }.take(SHARE_TEXT_MAX)
    return if (t.isBlank() && clean.isEmpty()) null else SharePayload(t, clean)
}

/** The draft with the shared text appended on a new line (the draft is kept as typed). */
fun appendToDraft(draft: String, shared: String): String =
    if (shared.isBlank()) draft else if (draft.isBlank()) shared else draft.trimEnd() + "\n" + shared
