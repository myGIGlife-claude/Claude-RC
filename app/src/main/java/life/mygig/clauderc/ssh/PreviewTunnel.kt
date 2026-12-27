package life.mygig.clauderc.ssh

import com.jcraft.jsch.ChannelExec
import com.jcraft.jsch.JSchException
import com.jcraft.jsch.Session
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Timer
import java.util.TimerTask
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Semaphore
import java.util.concurrent.atomic.AtomicBoolean

// Web preview (docs/tools-design.md): a dev server on the server, shown in the app's WebView.
//
// Any app on the phone can reach a loopback port, so the WebView proves itself with a random 128-bit token in the host
// name: http://<token>.localhost:<port>/. Everything else gets a 403 and nothing of it is forwarded. The dev server sees
// a plain "localhost:<its port>" and never the token. One request per connection (WebSockets pass through raw after
// the checked handshake), so no second, unchecked request can hide behind a checked one.

// ---- HTTP, as pure functions over streams (PreviewTunnelTest) ----

internal const val MAX_HEAD_BYTES = 64 * 1024

/** A message that is not forwarded; [status] is what the client is told. */
internal class HttpRefused(val status: Int, message: String) : IOException(message)

/** The first line and the headers of a request or a response, in order, as sent. */
internal data class HttpHead(val start: String, val headers: List<Pair<String, String>>) {
    fun all(name: String): List<String> = headers.filter { it.first.equals(name, ignoreCase = true) }.map { it.second }

    fun bytes(): ByteArray = buildString {
        append(start).append("\r\n")
        for ((name, value) in headers) append(name).append(": ").append(value).append("\r\n")
        append("\r\n")
    }.toByteArray(Charsets.ISO_8859_1)
}

/** [bodyLength] bytes of body follow, and nothing after them is forwarded. [upgrade]: a WebSocket handshake. */
internal data class CheckedRequest(val head: HttpHead, val bodyLength: Long, val upgrade: Boolean)

/** [interim]: a 1xx, the real answer follows. [switched]: 101, raw bytes both ways from here on. */
internal data class CheckedResponse(val head: HttpHead, val interim: Boolean, val switched: Boolean)

private fun isTokenChar(c: Char) = c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c in "!#$%&'*+-.^_`|~"
private fun isToken(s: String) = s.isNotEmpty() && s.all(::isTokenChar)

/**
 * Reads up to and including the empty line, not a byte more ([input] should be buffered). Null when the stream ends
 * before the first byte. Strict on purpose, because two parsers that disagree are how requests get smuggled: lines end
 * in CRLF, no NUL, no folded lines, no space before the colon.
 */
internal fun readHead(input: InputStream, maxBytes: Int = MAX_HEAD_BYTES): HttpHead? {
    val lines = ArrayList<String>()
    val line = ByteArrayOutputStream()
    var total = 0
    var cr = false
    while (true) {
        val b = input.read()
        if (b < 0) {
            if (total == 0) return null
            throw HttpRefused(400, "Incomplete headers")
        }
        if (++total > maxBytes) throw HttpRefused(431, "Headers too large")
        if (b == '\n'.code) {
            if (!cr) throw HttpRefused(400, "Bad line ending")
            cr = false
            if (line.size() == 0) break
            lines += String(line.toByteArray(), Charsets.ISO_8859_1)
            line.reset()
        } else if (cr || b == 0) {
            throw HttpRefused(400, "Bad character in headers")
        } else if (b == '\r'.code) {
            cr = true
        } else {
            line.write(b)
        }
    }
    if (lines.isEmpty()) throw HttpRefused(400, "Empty request")
    val headers = lines.drop(1).map {
        val colon = it.indexOf(':')
        if (colon < 0 || !isToken(it.substring(0, colon))) throw HttpRefused(400, "Bad header line")
        it.substring(0, colon) to it.substring(colon + 1).trim(' ', '\t')
    }
    return HttpHead(lines[0], headers)
}

// Said again by the tunnel itself, or only meaningful between two neighbours (h2c would be a way around the checks).
private val HOP_HEADERS = setOf("connection", "keep-alive", "proxy-connection", "upgrade", "http2-settings", "te", "trailer")

/**
 * The request as the dev server gets it, or [HttpRefused]. [host] is "<token>.localhost:<port>", the only Host accepted.
 */
internal fun checkRequest(head: HttpHead, host: String, remotePort: Int): CheckedRequest {
    val hosts = head.all("Host")
    if (hosts.size > 1) throw HttpRefused(400, "More than one Host")
    val given = hosts.firstOrNull().orEmpty()
    if (!MessageDigest.isEqual(given.toByteArray(Charsets.ISO_8859_1), host.toByteArray(Charsets.ISO_8859_1))) {
        throw HttpRefused(403, "Forbidden")
    }
    val start = head.start.split(' ')
    // Only "/path": an absolute URL here would overrule the Host just checked.
    if (start.size != 3 || !isToken(start[0]) || !start[1].startsWith("/") || start[2] != "HTTP/1.1") {
        throw HttpRefused(400, "Bad request line")
    }
    // A browser never sends a chunked request over HTTP/1.1, so the body always has one plain length.
    if (head.all("Transfer-Encoding").isNotEmpty()) throw HttpRefused(400, "Transfer-Encoding is not accepted")
    val lengths = head.all("Content-Length")
    if (lengths.size > 1) throw HttpRefused(400, "More than one Content-Length")
    val length = lengths.firstOrNull()?.let {
        if (it.length !in 1..18 || !it.all { c -> c in '0'..'9' }) throw HttpRefused(400, "Bad Content-Length")
        it.toLong()
    } ?: 0L
    val upgrade = head.all("Upgrade").singleOrNull().equals("websocket", ignoreCase = true) &&
        head.all("Connection").any { v -> v.split(',').any { it.trim().equals("upgrade", ignoreCase = true) } }
    if (upgrade && (start[0] != "GET" || length != 0L)) throw HttpRefused(400, "Bad WebSocket request")

    val ours = "http://$host"
    val theirs = "http://localhost:$remotePort"
    val headers = ArrayList<Pair<String, String>>()
    for ((name, value) in head.headers) {
        when (name.lowercase()) {
            in HOP_HEADERS -> Unit
            "host" -> headers += name to "localhost:$remotePort"
            "origin" -> headers += name to (if (value == ours) theirs else value)
            "referer" -> headers += name to (if (value == ours || value.startsWith("$ours/")) theirs + value.substring(ours.length) else value)
            else -> headers += name to value
        }
    }
    if (upgrade) headers += "Upgrade" to "websocket"
    headers += "Connection" to (if (upgrade) "Upgrade" else "close")
    return CheckedRequest(HttpHead(head.start, headers), length, upgrade)
}

/** The dev server's answer as the WebView gets it. [upgrade]: the request was a WebSocket handshake. */
internal fun checkResponse(head: HttpHead, host: String, remotePort: Int, upgrade: Boolean): CheckedResponse {
    val status = Regex("HTTP/1\\.[01] ([1-5][0-9][0-9])( .*)?").matchEntire(head.start)?.groupValues?.get(1)?.toInt()
        ?: throw HttpRefused(502, "Not an HTTP answer")
    if (status == 101) {
        if (!upgrade) throw HttpRefused(502, "Unexpected protocol switch")
        return CheckedResponse(head, interim = false, switched = true)
    }
    if (status < 200) return CheckedResponse(head, interim = true, switched = false)
    val headers = head.headers.mapNotNull { (name, value) ->
        when (name.lowercase()) {
            // "trailer" stays: it describes this answer's own body.
            "connection", "keep-alive", "proxy-connection", "upgrade", "referrer-policy" -> null
            "location" -> name to mapLocation(value, host, remotePort)
            else -> name to value
        }
    }
    // same-origin: links and images on other sites must not get the token in their Referer.
    val ours = listOf("Referrer-Policy" to "same-origin", "Connection" to "close")
    return CheckedResponse(HttpHead(head.start, headers + ours), interim = false, switched = false)
}

/** An absolute redirect to the dev server itself comes back through the tunnel; any other stays as it is. */
internal fun mapLocation(value: String, host: String, remotePort: Int): String {
    for (name in listOf("localhost", "127.0.0.1", "[::1]")) {
        for (scheme in listOf("http://", "//")) {
            val prefix = "$scheme$name:$remotePort"
            if (!value.startsWith(prefix, ignoreCase = true)) continue
            val rest = value.substring(prefix.length)
            if (rest.isEmpty() || rest[0] in "/?#") return "http://$host$rest"
        }
    }
    return value
}

internal fun plainAnswer(status: Int, message: String): ByteArray {
    val body = message.toByteArray()
    return HttpHead(
        "HTTP/1.1 $status Preview",
        listOf(
            "Content-Type" to "text/plain; charset=utf-8",
            "Content-Length" to body.size.toString(),
            "Cache-Control" to "no-store",
            "Connection" to "close",
        ),
    ).bytes() + body
}

/** One raw connection to the dev server. */
internal interface PreviewUpstream : Closeable {
    val input: InputStream
    val output: OutputStream
}

/**
 * Serves one client connection: check the request, then (and only then) [open] the way to the dev server and carry this
 * one request, or this one WebSocket. Returns when it is over; the caller closes the client. [headDone] is called once the
 * request is accepted. A client that closes its side counts as gone.
 */
internal fun relay(
    clientIn: InputStream,
    clientOut: OutputStream,
    host: String,
    remotePort: Int,
    headDone: () -> Unit,
    open: () -> PreviewUpstream,
) {
    val fromClient = BufferedInputStream(clientIn)
    val request = try {
        checkRequest(readHead(fromClient) ?: return, host, remotePort)
    } catch (e: HttpRefused) {
        clientOut.write(plainAnswer(e.status, e.message.orEmpty()))
        return
    }
    headDone()
    var answered = false
    try {
        open().use { upstream ->
            val switched = CompletableFuture<Boolean>()
            Thread {
                // Whatever ends this side, closing the upstream ends the other one too.
                runCatching { upstream.use { sendRequest(fromClient, it.output, request, switched) } }
            }.apply { name = "preview-up"; isDaemon = true; start() }
            try {
                val fromServer = BufferedInputStream(upstream.input)
                while (!answered) {
                    val head = readHead(fromServer) ?: throw HttpRefused(502, "No answer")
                    val response = checkResponse(head, host, remotePort, request.upgrade)
                    answered = !response.interim
                    clientOut.write(response.head.bytes())
                    if (answered) switched.complete(response.switched)
                }
                val buf = ByteArray(COPY_BYTES)
                while (true) {
                    val n = fromServer.read(buf)
                    if (n < 0) break
                    clientOut.write(buf, 0, n)
                }
            } finally {
                switched.complete(false)
            }
        }
    } catch (e: IOException) {
        // Before the answer began there is still something to say; after that, a cut connection says it.
        if (!answered) clientOut.write(plainAnswer(502, "The dev server on port $remotePort isn't answering. Is it still running?"))
    }
}

private const val COPY_BYTES = 16 * 1024

/** Head and body, then: after a WebSocket switch everything, else nothing more. Returns when the client is gone. */
private fun sendRequest(from: InputStream, to: OutputStream, request: CheckedRequest, switched: CompletableFuture<Boolean>) {
    var open = true
    // A server may stop reading and still answer (413), so a failed write only ends the sending.
    fun send(bytes: ByteArray, n: Int) {
        if (!open) return
        try {
            to.write(bytes, 0, n)
            to.flush()
        } catch (e: IOException) {
            open = false
        }
    }
    val head = request.head.bytes()
    send(head, head.size)
    val buf = ByteArray(COPY_BYTES)
    var left = request.bodyLength
    while (true) {
        val n = from.read(buf, 0, if (left > 0) minOf(left, buf.size.toLong()).toInt() else buf.size)
        if (n < 0) return
        if (left > 0) {
            send(buf, n)
            left -= n
        } else if (request.upgrade && switched.get()) {
            send(buf, n)
        }
    }
}

// ---- The tunnel ----

/**
 * The phone's end of one web preview. Load [url] in the WebView; [close] ends the listener, every connection and the SSH
 * session. Close the WebView (or load about:blank) first: once the port is free another app could take it.
 */
class PreviewTunnel internal constructor(
    val remotePort: Int,
    private val openUpstream: () -> PreviewUpstream,
    private val onClose: () -> Unit,
    private val headTimeoutMs: Long = 10_000,
) : Closeable {

    private val listeners: List<ServerSocket> = bindLoopback()
    private val host: String = newToken() + ".localhost:" + listeners[0].localPort

    /** Contains the secret token: never log it or show it. */
    val url: String = "http://$host/"

    private val closed = AtomicBoolean(false)
    private val slots = Semaphore(MAX_CHANNELS, true)
    private val clients: MutableSet<Client> = ConcurrentHashMap.newKeySet()
    private val watchdog = Timer("preview-watchdog", true)

    init {
        for (l in listeners) Thread { accept(l) }.apply { name = "preview-accept"; isDaemon = true; start() }
        watchdog.schedule(object : TimerTask() {
            override fun run() {
                val now = nowMs()
                clients.forEach { if (now > it.deadline) it.hangUp() }
            }
        }, WATCH_MS, WATCH_MS)
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        watchdog.cancel()
        listeners.forEach { runCatching { it.close() } }
        // Off the caller's thread: the UI calls this, and ending the SSH session writes to its socket.
        Thread {
            clients.forEach { it.hangUp() }
            runCatching { onClose() }
        }.apply { isDaemon = true; start() }
    }

    private fun accept(listener: ServerSocket) {
        while (!closed.get()) {
            val socket = try {
                listener.accept()
            } catch (e: IOException) {
                if (listener.isClosed) return
                Thread.sleep(100)
                continue
            }
            // Connections that haven't shown the token yet count too, so another app can't pile up threads here.
            if (clients.size >= MAX_CLIENTS) {
                runCatching { socket.close() }
                continue
            }
            val client = Client(socket)
            clients += client
            if (closed.get()) client.hangUp()   // close() may have gone through the list just before
            Thread(client).apply { name = "preview-client"; isDaemon = true; start() }
        }
    }

    private inner class Client(private val socket: Socket) : Runnable {
        /** When the watchdog hangs up: the headers take too long, or the WebView doesn't take the answer. */
        @Volatile var deadline = nowMs() + headTimeoutMs

        fun hangUp() { runCatching { socket.close() } }

        override fun run() {
            try {
                socket.tcpNoDelay = true
                val raw = socket.getOutputStream()
                // JSch reads all channels on one thread, so a client that stops taking its answer would soon hold up
                // every other one. It is dropped instead (a paused video asks again for the rest).
                val out = object : OutputStream() {
                    override fun write(b: Int) { write(byteArrayOf(b.toByte()), 0, 1) }
                    override fun write(b: ByteArray, off: Int, len: Int) {
                        deadline = nowMs() + STALL_MS
                        raw.write(b, off, len)
                        deadline = Long.MAX_VALUE
                    }
                }
                relay(socket.getInputStream(), out, host, remotePort, headDone = { deadline = Long.MAX_VALUE }, open = { openSlot() })
                socket.shutdownOutput()
            } catch (e: Exception) {
                // The client or the server went away: nothing left to tell anyone (and never a reason to crash the app).
            } finally {
                hangUp()
                clients -= this
            }
        }
    }

    /** At most [MAX_CHANNELS] at once; the others wait here for their turn. */
    private fun openSlot(): PreviewUpstream {
        slots.acquireUninterruptibly()
        var opened = false
        try {
            if (closed.get()) throw IOException("The preview is closed")
            val upstream = openUpstream()
            opened = true
            return object : PreviewUpstream by upstream {
                private val done = AtomicBoolean(false)
                override fun close() {
                    if (!done.compareAndSet(false, true)) return
                    try { upstream.close() } finally { slots.release() }
                }
            }
        } finally {
            if (!opened) slots.release()
        }
    }

    companion object {
        private const val MAX_CHANNELS = 8   // server sshd MaxSessions is 10
        private const val MAX_CLIENTS = 64
        private const val STALL_MS = 15_000L
        private const val WATCH_MS = 500L

        /** Connects (blocking, off the main thread) and starts listening. Throws [SshFailure] when the server can't be reached. */
        fun open(config: ServerConfig, identity: Ed25519Identity, remotePort: Int): PreviewTunnel {
            require(remotePort in 1024..65535) { "port" }
            if (config.host.isBlank() || config.user.isBlank() || config.hostKeyBlob.isBlank()) {
                throw SshFailure(SshFailure.Kind.NOT_CONFIGURED, "Server settings are incomplete")
            }
            val link = PreviewSshLink(config, identity, remotePort)
            link.session()
            return try {
                PreviewTunnel(remotePort, link::openChannel, link::close)
            } catch (e: IOException) {
                link.close()
                throw e
            }
        }

        private fun nowMs() = System.nanoTime() / 1_000_000

        private fun newToken(): String = ByteArray(16).also { SecureRandom().nextBytes(it) }
            .joinToString("") { (it.toInt() and 0xff).toString(16).padStart(2, '0') }

        /**
         * The same random port on 127.0.0.1 and ::1. Browsers may try ::1 first for a localhost name, so if we left it
         * free another app could take it and be handed the token. Without IPv6 nobody can.
         */
        private fun bindLoopback(): List<ServerSocket> {
            val v4 = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))
            val v6 = InetAddress.getByAddress(ByteArray(16).also { it[15] = 1 })
            repeat(20) {
                val six = try { ServerSocket(0, MAX_CLIENTS, v6) } catch (e: IOException) { null }
                    ?: return listOf(ServerSocket(0, MAX_CLIENTS, v4))
                try {
                    return listOf(ServerSocket(six.localPort, MAX_CLIENTS, v4), six)
                } catch (e: IOException) {
                    six.close()   // taken on 127.0.0.1: try another port
                }
            }
            throw IOException("No free port for the preview")
        }
    }
}

/** The tunnel's own SSH connection, made again when it dropped (the phone changed networks). */
private class PreviewSshLink(
    private val config: ServerConfig,
    private val identity: Ed25519Identity,
    private val remotePort: Int,
) {
    private val lock = Any()
    @Volatile private var current: Session? = null
    @Volatile private var closed = false

    fun session(): Session = synchronized(lock) {
        val live = current?.takeIf { it.isConnected }
        if (live != null) return@synchronized live
        if (closed) throw IOException("The preview is closed")
        val fresh = SshRunner.connect(config, identity, null).first
        // Room for a channel whose reader is briefly slow, so it doesn't hold up the others (JSch's default is 32 KB).
        fresh.setConfig("max_input_buffer_size", (1024 * 1024).toString())
        current = fresh
        if (closed) {   // close() ran during the connect
            fresh.disconnect()
            throw IOException("The preview is closed")
        }
        fresh
    }

    fun openChannel(): PreviewUpstream {
        var attempt = 0
        while (true) {
            try {
                return SshUpstream(session(), "preview-connect $remotePort")
            } catch (e: JSchException) {
                // The server may still be clearing up earlier channels (MaxSessions). Only a channel that never opened
                // is tried again: then nothing was sent.
                if (++attempt >= 3 || (e.message != "channel is not opened." && e.message != "session is down")) {
                    throw IOException("Couldn't open the preview connection", e)
                }
                Thread.sleep(200)
            }
        }
    }

    fun close() {
        closed = true
        runCatching { current?.disconnect() }
    }
}

private class SshUpstream(session: Session, command: String) : PreviewUpstream {
    private val channel: ChannelExec = session.openChannel("exec") as? ChannelExec ?: throw JSchException("session is down")
    override val input: InputStream
    override val output: OutputStream

    init {
        channel.setCommand(command)
        channel.setPty(false)
        input = channel.inputStream
        output = channel.outputStream
        try {
            channel.connect(10_000)
        } catch (e: JSchException) {
            channel.disconnect()
            throw e
        }
    }

    override fun close() = channel.disconnect()
}
