package life.mygig.clauderc.api

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

// Project files and search across chats (docs/tools-design.md, SCRIPT_API 62).

/** files-write's error code when the file is no longer the one that was opened. */
const val FILE_CHANGED = "changed"

/** Longest search the server takes. */
const val SEARCH_MAX = 200

/** One row of a folder. [secret] files are listed but never read; [mtime] is in epoch seconds. */
@Serializable
data class FileEntry(val name: String, val dir: Boolean = false, val size: Long = 0, val mtime: Long = 0, val secret: Boolean = false)

/** A folder's rows, folders first; [cut] = there are more than the server lists. */
@Serializable
data class FileList(val path: String = "", val entries: List<FileEntry> = emptyList(), val cut: Boolean = false)

/** A file's text (up to 512 KB; [cut] = it goes on). [sha] is of the whole file: a save sends it back. */
@Serializable
data class FileText(
    val path: String = "",
    val size: Long = 0,
    val sha: String = "",
    val text: String = "",
    val binary: Boolean = false,
    val cut: Boolean = false,
)

@Serializable
data class FileSaved(val path: String = "", val size: Long = 0, val sha: String = "")

/** A place in the project that matches; a hit on a file's name has line 0 and no text. */
@Serializable
data class FileHit(val path: String, val line: Int = 0, val text: String = "")

@Serializable
data class FileHits(val hits: List<FileHit> = emptyList(), val cut: Boolean = false)

/** A message that matches. [general] = the general chat's id (null = a code session); [session] is "" while that chat is stopped. */
@Serializable
data class ChatHit(
    val session: String = "",
    val general: String? = null,
    val title: String = "",
    val role: String = "",
    val ts: String = "",
    val snippet: String = "",
)

@Serializable
data class ChatHits(val hits: List<ChatHit> = emptyList(), val cut: Boolean = false)

// What the actions read on stdin: always one line, because JSON escapes line breaks.
internal fun pathInput(path: String): String = buildJsonObject { put("path", path) }.toString()
internal fun writeInput(path: String, sha: String, text: String): String =
    buildJsonObject { put("path", path); put("sha", sha); put("text", text) }.toString()
internal fun fileSearchInput(q: String, byText: Boolean): String =
    buildJsonObject { put("q", q); put("kind", if (byText) "text" else "name") }.toString()
internal fun chatsSearchInput(q: String): String = buildJsonObject { put("q", q) }.toString()
