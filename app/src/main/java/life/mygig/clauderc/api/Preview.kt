package life.mygig.clauderc.api

import kotlinx.serialization.Serializable
import life.mygig.clauderc.ssh.mapLocation

// Web preview (docs/tools-design.md): the models and the URL rules. No Android classes here, so PreviewTest runs on the JVM.

/** A dev server the phone may open: [project] is the folder under the projects folder its process runs in. */
@Serializable
data class PreviewPort(val port: Int, val process: String = "", val project: String = "")

/** Answer of preview-ports. */
@Serializable
data class PreviewPorts(val ports: List<PreviewPort> = emptyList())

/** The ports of the project the user came from, and those of every other project. */
data class PreviewGroups(val own: List<PreviewPort>, val other: List<PreviewPort>)

fun groupPreviewPorts(ports: List<PreviewPort>, project: String): PreviewGroups {
    val (own, other) = ports.sortedBy { it.port }.partition { it.project == project }
    return PreviewGroups(own, other.sortedBy { it.project.lowercase() })
}

/**
 * What belongs to one preview, and how its addresses are shown. [url] is the tunnel's "http://<token>.localhost:<port>/":
 * it holds the secret token, so nothing here returns it for showing (and this is no data class: toString must not either).
 */
class PreviewAddress(private val url: String, private val remotePort: Int) {
    private val host = url.removePrefix("http://").removeSuffix("/")
    private val token = host.substringBefore('.')
    private val shownHost = "localhost:$remotePort"

    /**
     * Only this preview's own origin. The WebView hands over normalized URLs (lower-case host, "/" after it), so the
     * whole prefix up to that "/" must match: no other port, scheme, user name or longer host name gets through.
     */
    fun inside(target: String): Boolean = target.startsWith(url)

    /** A page's link to the dev server by its own name ("http://localhost:5173/x"), through the tunnel; others unchanged. */
    fun viaTunnel(target: String): String = mapLocation(target, host, remotePort)

    /** For the top bar: "localhost:5173/path". */
    fun shown(target: String): String =
        if (inside(target)) hide(shownHost + "/" + target.substring(url.length)) else shownHost

    /** Any text from the page, with the token taken out. */
    fun hide(text: String): String =
        text.replace(host, shownHost, ignoreCase = true).replace(token, "…", ignoreCase = true)

    /**
     * The host to name when asking to open [target] in the browser, or null when it must not leave the app: not
     * http or https, an odd host, or the token somewhere in it.
     */
    fun externalHost(target: String): String? {
        // Parsers disagree about where a host ends when there is a backslash.
        if (target.contains(token, ignoreCase = true) || '\\' in target) return null
        val authority = EXTERNAL.find(target)?.groupValues?.get(1) ?: return null
        // After the last "@": in "https://bank.example@evil.example/" the host is evil.example.
        return authority.substringAfterLast('@').takeIf { HOST.matches(it) }
    }

    private companion object {
        val EXTERNAL = Regex("^https?://([^/?#]+)", RegexOption.IGNORE_CASE)
        val HOST = Regex("(\\[[0-9A-Fa-f:.]+\\]|[A-Za-z0-9._-]+)(:[0-9]{1,5})?")
    }
}
