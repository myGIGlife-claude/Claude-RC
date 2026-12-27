package life.mygig.clauderc

import java.io.ByteArrayInputStream
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import life.mygig.clauderc.ssh.CheckedRequest
import life.mygig.clauderc.ssh.HttpHead
import life.mygig.clauderc.ssh.HttpRefused
import life.mygig.clauderc.ssh.MAX_HEAD_BYTES
import life.mygig.clauderc.ssh.PreviewTunnel
import life.mygig.clauderc.ssh.PreviewUpstream
import life.mygig.clauderc.ssh.checkRequest
import life.mygig.clauderc.ssh.checkResponse
import life.mygig.clauderc.ssh.mapLocation
import life.mygig.clauderc.ssh.readHead
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class PreviewTunnelTest {
    private val host = "0123456789abcdef0123456789abcdef.localhost:40000"
    private val remote = 5173

    private fun head(text: String): HttpHead = readHead(ByteArrayInputStream(text.toByteArray(Charsets.ISO_8859_1)))!!
    private fun check(text: String): CheckedRequest = checkRequest(head(text), host, remote)
    private fun refused(status: Int, block: () -> Unit) {
        try {
            block()
        } catch (e: HttpRefused) {
            assertEquals(e.message, status, e.status)
            return
        }
        fail("expected a refusal with $status")
    }

    // ---- the pure part ----

    @Test fun onlyTheExactTokenHostIsAccepted() {
        assertEquals("localhost:5173", check("GET / HTTP/1.1\r\nHost: $host\r\n\r\n").head.all("host").single())
        refused(403) { check("GET / HTTP/1.1\r\n\r\n") }
        for (wrong in listOf(
            "", "localhost:40000", "127.0.0.1:40000", "1$host", host.dropLast(1), host + "0", "x.$host",
            host.replaceFirst('0', '1'), host.uppercase(), host.substringBefore(':'),
        )) refused(403) { check("GET / HTTP/1.1\r\nHost: $wrong\r\n\r\n") }
    }

    @Test fun originAndRefererWithTheTokenAreRewrittenAndOthersKept() {
        val r = check("POST /a?b HTTP/1.1\r\nHost: $host\r\nOrigin: http://$host\r\nReferer: http://$host/x/y\r\nCookie: a=b\r\nContent-Length: 12\r\n\r\n")
        assertEquals("POST /a?b HTTP/1.1", r.head.start)
        assertEquals(listOf("http://localhost:5173"), r.head.all("Origin"))
        assertEquals(listOf("http://localhost:5173/x/y"), r.head.all("Referer"))
        assertEquals(listOf("a=b"), r.head.all("Cookie"))
        assertEquals(12L, r.bodyLength)
        assertFalse(String(r.head.bytes(), Charsets.ISO_8859_1).contains(host.substringBefore('.')))
        val other = check("GET / HTTP/1.1\r\nHost: $host\r\nOrigin: https://evil.test\r\nReferer: http://$host.evil.test/\r\n\r\n")
        assertEquals(listOf("https://evil.test"), other.head.all("Origin"))
        assertEquals(listOf("http://$host.evil.test/"), other.head.all("Referer"))
    }

    @Test fun everyRequestClosesAndOtherUpgradesAreDropped() {
        val r = check("GET / HTTP/1.1\r\nHost: $host\r\nConnection: keep-alive, Upgrade, HTTP2-Settings\r\nUpgrade: h2c\r\nHTTP2-Settings: AAA\r\nKeep-Alive: 5\r\n\r\n")
        assertFalse(r.upgrade)
        assertEquals(listOf("close"), r.head.all("Connection"))
        for (gone in listOf("Upgrade", "HTTP2-Settings", "Keep-Alive")) assertEquals(gone, emptyList<String>(), r.head.all(gone))
    }

    @Test fun webSocketHandshakeKeepsItsHeaders() {
        val r = check("GET /hmr HTTP/1.1\r\nHost: $host\r\nConnection: keep-alive, Upgrade\r\nUpgrade: WebSocket\r\nOrigin: http://$host\r\nSec-WebSocket-Key: k\r\n\r\n")
        assertTrue(r.upgrade)
        assertEquals(listOf("Upgrade"), r.head.all("Connection"))
        assertEquals(listOf("websocket"), r.head.all("Upgrade"))
        assertEquals(listOf("k"), r.head.all("Sec-WebSocket-Key"))
        assertEquals(listOf("http://localhost:5173"), r.head.all("Origin"))
        refused(400) { check("POST / HTTP/1.1\r\nHost: $host\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n") }
        refused(400) { check("GET / HTTP/1.1\r\nHost: $host\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nContent-Length: 3\r\n\r\n") }
    }

    @Test fun smugglingShapesAreRefused() {
        val ok = "POST / HTTP/1.1\r\nHost: $host\r\n"
        for (bad in listOf(
            ok + "Host: $host\r\n\r\n",
            ok + "host: localhost\r\n\r\n",
            ok + "Content-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n",
            ok + "Transfer-Encoding: chunked\r\n\r\n",
            ok + "Transfer-Encoding: \u000bchunked\r\n\r\n",
            ok + "Content-Length: 5\r\nContent-Length: 6\r\n\r\n",
            ok + "Content-Length: 5\r\nContent-Length: 5\r\n\r\n",
            ok + "Content-Length: 5, 5\r\n\r\n",
            ok + "Content-Length: +5\r\n\r\n",
            ok + "Content-Length: -5\r\n\r\n",
            ok + "Content-Length: \r\n\r\n",
            ok + "Content-Length: 99999999999999999999\r\n\r\n",
            ok + "X: a\r\n b\r\n\r\n",
            ok + "X: a\r\n\tb\r\n\r\n",
            ok + "Content-Length : 5\r\n\r\n",
            ok + "no colon\r\n\r\n",
            ok + ": no name\r\n\r\n",
            ok + "X: a\nContent-Length: 5\r\n\r\n",
            ok + "X: a\rb\r\n\r\n",
            ok + "X: a\u0000b\r\n\r\n",
            "GET http://localhost:5173/ HTTP/1.1\r\nHost: $host\r\n\r\n",
            "CONNECT localhost:22 HTTP/1.1\r\nHost: $host\r\n\r\n",
            "OPTIONS * HTTP/1.1\r\nHost: $host\r\n\r\n",
            "GET /a b HTTP/1.1\r\nHost: $host\r\n\r\n",
            "GET / HTTP/1.0\r\nHost: $host\r\n\r\n",
            "GET / HTTP/2.0\r\nHost: $host\r\n\r\n",
            "GET /\r\nHost: $host\r\n\r\n",
            "\r\nGET / HTTP/1.1\r\nHost: $host\r\n\r\n",
        )) {
            try {
                check(bad)
                fail("accepted: $bad")
            } catch (e: HttpRefused) {
                assertEquals(bad, 400, e.status)
            }
        }
    }

    @Test fun headIsReadToItsEndAndNotFurther() {
        val text = "GET / HTTP/1.1\r\nHost: $host\r\nX: caf\u00e9:1\r\n\r\nBODY"
        // One byte per read, as slow networks do.
        val slow = object : InputStream() {
            private val all = text.toByteArray(Charsets.ISO_8859_1)
            private var at = 0
            override fun read(): Int = if (at < all.size) all[at++].toInt() and 0xff else -1
            override fun read(b: ByteArray, off: Int, len: Int): Int {
                val c = read()
                if (c < 0) return -1
                b[off] = c.toByte()
                return 1
            }
        }
        val h = readHead(slow)!!
        assertEquals(listOf("caf\u00e9:1"), h.all("x"))
        assertEquals('B'.code, slow.read())
        assertNull(readHead(ByteArrayInputStream(ByteArray(0))))
        refused(400) { head("GET / HTTP/1.1\r\nHost: x\r\n") }
    }

    @Test fun headSizeIsLimited() {
        refused(431) { head("GET / HTTP/1.1\r\nX: " + "a".repeat(MAX_HEAD_BYTES) + "\r\n\r\n") }
        refused(431) { head("a".repeat(MAX_HEAD_BYTES + 1)) }
        assertEquals(1, head("GET / HTTP/1.1\r\nX: " + "a".repeat(MAX_HEAD_BYTES - 100) + "\r\n\r\n").headers.size)
    }

    @Test fun redirectsToTheDevServerComeBackThroughTheTunnel() {
        assertEquals("http://$host/login?a=1", mapLocation("http://localhost:5173/login?a=1", host, remote))
        assertEquals("http://$host", mapLocation("HTTP://LocalHost:5173", host, remote))
        assertEquals("http://$host/x", mapLocation("http://127.0.0.1:5173/x", host, remote))
        assertEquals("http://$host/x", mapLocation("//localhost:5173/x", host, remote))
        for (same in listOf(
            "/login", "login", "https://example.test/", "http://localhost:51730/", "http://localhost:3000/",
            "http://localhost:5173@evil.test/", "http://localhost:5173.evil.test/", "/x?u=http://localhost:5173/",
        )) assertEquals(same, mapLocation(same, host, remote))
    }

    @Test fun responsesCloseAndKeepTheTokenFromOtherSites() {
        val r = checkResponse(
            head("HTTP/1.1 302 Found\r\nLocation: http://localhost:5173/a\r\nConnection: keep-alive\r\nKeep-Alive: timeout=5\r\nReferrer-Policy: unsafe-url\r\nSet-Cookie: a=1\r\nSet-Cookie: b=2\r\n\r\n"),
            host, remote, upgrade = false,
        )
        assertFalse(r.interim || r.switched)
        assertEquals(listOf("http://$host/a"), r.head.all("Location"))
        assertEquals(listOf("close"), r.head.all("Connection"))
        assertEquals(listOf("same-origin"), r.head.all("Referrer-Policy"))
        assertEquals(listOf("a=1", "b=2"), r.head.all("Set-Cookie"))
        assertTrue(checkResponse(head("HTTP/1.1 103 Early Hints\r\n\r\n"), host, remote, upgrade = false).interim)
        assertTrue(checkResponse(head("HTTP/1.1 101 Switching Protocols\r\n\r\n"), host, remote, upgrade = true).switched)
        refused(502) { checkResponse(head("HTTP/1.1 101 Switching Protocols\r\n\r\n"), host, remote, upgrade = false) }
        refused(502) { checkResponse(head("{\"ok\":false}\r\n\r\n"), host, remote, upgrade = false) }
    }

    // ---- the whole tunnel, with a plain local socket where the SSH channel goes ----

    private val loopback: InetAddress = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))
    private val server = ServerSocket(0, 50, loopback)
    private val opened = AtomicInteger()
    private var tunnel: PreviewTunnel? = null

    @After fun tearDown() {
        tunnel?.close()
        server.close()
    }

    private fun start(headTimeoutMs: Long = 10_000): PreviewTunnel = PreviewTunnel(
        server.localPort,
        openUpstream = {
            opened.incrementAndGet()
            val s = Socket(loopback, server.localPort)
            object : PreviewUpstream {
                override val input: InputStream = s.getInputStream()
                override val output: OutputStream = s.getOutputStream()
                override fun close() = s.close()
            }
        },
        onClose = {},
        headTimeoutMs = headTimeoutMs,
    ).also { tunnel = it }

    private val PreviewTunnel.hostName get() = url.removePrefix("http://").removeSuffix("/")
    private fun PreviewTunnel.connect() = Socket(loopback, hostName.substringAfter(':').toInt()).apply { soTimeout = 20_000 }

    /** Each accepted connection gets its own thread running [handle]. */
    private fun serve(handle: (Socket) -> Unit) {
        Thread {
            while (true) {
                val s = try { server.accept() } catch (e: java.io.IOException) { break }
                s.soTimeout = 20_000
                Thread { runCatching { s.use(handle) } }.apply { isDaemon = true; start() }
            }
        }.apply { isDaemon = true; start() }
    }

    private fun Socket.send(text: String) { getOutputStream().write(text.toByteArray(Charsets.ISO_8859_1)) }
    private fun Socket.readText() = String(getInputStream().readBytes(), Charsets.ISO_8859_1)
    private fun readExactly(input: InputStream, n: Int): ByteArray {
        val out = ByteArray(n)
        var at = 0
        while (at < n) {
            val got = input.read(out, at, n - at)
            if (got < 0) fail("stream ended after $at of $n bytes")
            at += got
        }
        return out
    }

    @Test fun urlHasAFreshTokenEachTime() {
        val a = start()
        val b = start()
        assertTrue(a.url, Regex("http://[0-9a-f]{32}\\.localhost:[0-9]+/").matches(a.url))
        assertNotEquals(a.url.substringBefore('.'), b.url.substringBefore('.'))
        a.close()
    }

    @Test fun withoutTheTokenNothingIsForwarded() {
        val t = start()
        for (h in listOf("", "Host: localhost\r\n", "Host: ${t.hostName.replaceRange(0, 1, "x")}\r\n")) {
            t.connect().use {
                it.send("GET / HTTP/1.1\r\n$h\r\n")
                assertTrue(it.readText().startsWith("HTTP/1.1 403 "))
            }
        }
        assertEquals(0, opened.get())
    }

    @Test fun oneRequestWithItsBodyAndNothingAfterIt() {
        val seen = java.util.concurrent.LinkedBlockingQueue<String>()
        serve { s ->
            val h = readHead(s.getInputStream())!!
            val body = readExactly(s.getInputStream(), h.all("Content-Length").single().toInt())
            s.soTimeout = 500
            val extra = try { s.getInputStream().read() } catch (e: java.net.SocketTimeoutException) { -2 }
            seen += h.all("Host").single() + "|" + String(body, Charsets.ISO_8859_1) + "|" + extra
            s.send("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\na\u0000b")
        }
        val t = start()
        t.connect().use {
            it.send("POST / HTTP/1.1\r\nHost: ${t.hostName}\r\nContent-Length: 4\r\n\r\n1\u000034GET /second HTTP/1.1\r\nHost: evil\r\n\r\n")
            val answer = it.readText()
            assertTrue(answer, answer.startsWith("HTTP/1.1 200 OK\r\n") && answer.endsWith("\r\n\r\na\u0000b"))
        }
        assertEquals("localhost:${server.localPort}|1\u000034|-2", seen.poll(10, TimeUnit.SECONDS))
    }

    @Test fun webSocketPassesBothWays() {
        serve { s ->
            val h = readHead(s.getInputStream())!!
            assertEquals(listOf("websocket"), h.all("Upgrade"))
            s.send("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\nhello")
            s.getOutputStream().write(readExactly(s.getInputStream(), 200_000))
            s.getInputStream().read()   // until the client goes
        }
        val t = start()
        t.connect().use {
            it.send("GET /hmr HTTP/1.1\r\nHost: ${t.hostName}\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n")
            val answer = readHead(it.getInputStream())!!
            assertEquals("HTTP/1.1 101 Switching Protocols", answer.start)
            assertEquals(listOf("Upgrade"), answer.all("Connection"))
            assertEquals("hello", String(readExactly(it.getInputStream(), 5)))
            val frames = ByteArray(200_000) { i -> (i * 7).toByte() }
            it.getOutputStream().write(frames)
            assertArrayEquals(frames, readExactly(it.getInputStream(), frames.size))
        }
    }

    @Test fun bytesAfterARefusedUpgradeAreNotForwarded() {
        val extra = java.util.concurrent.LinkedBlockingQueue<Int>()
        serve { s ->
            readHead(s.getInputStream())
            s.send("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
            extra += s.getInputStream().read()
        }
        val t = start()
        t.connect().use {
            it.send("GET / HTTP/1.1\r\nHost: ${t.hostName}\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\nGET /second HTTP/1.1\r\n\r\n")
            assertTrue(readHead(it.getInputStream())!!.start.startsWith("HTTP/1.1 400 "))
        }
        assertEquals(-1, extra.poll(10, TimeUnit.SECONDS))
    }

    @Test fun aRefusalFromTheServerScriptReadsAsAPlainError() {
        serve { s -> readHead(s.getInputStream()); s.send("{\"ok\":false}\n") }
        val t = start()
        t.connect().use {
            it.send("GET / HTTP/1.1\r\nHost: ${t.hostName}\r\n\r\n")
            val answer = it.readText()
            assertTrue(answer, answer.startsWith("HTTP/1.1 502 ") && answer.contains("Is it still running?"))
        }
    }

    @Test fun slowHeadersAreCutOff() {
        val t = start(headTimeoutMs = 300)
        t.connect().use {
            it.send("GET / HTTP/1.1\r\n")
            assertEquals("", runCatching { it.readText() }.getOrDefault(""))
        }
        assertEquals(0, opened.get())
    }

    @Test fun atMostEightAtOnceAndTheRestWait() {
        val now = AtomicInteger()
        val most = AtomicInteger()
        val eight = CountDownLatch(8)
        val go = CountDownLatch(1)
        serve { s ->
            readHead(s.getInputStream())
            most.accumulateAndGet(now.incrementAndGet()) { a, b -> maxOf(a, b) }
            eight.countDown()
            go.await(10, TimeUnit.SECONDS)
            now.decrementAndGet()
            s.send("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
        }
        val t = start()
        val clients = List(12) { t.connect().also { it.send("GET / HTTP/1.1\r\nHost: ${t.hostName}\r\n\r\n") } }
        assertTrue(eight.await(10, TimeUnit.SECONDS))
        Thread.sleep(300)
        assertEquals(8, opened.get())
        go.countDown()
        for (c in clients) c.use { assertTrue(it.readText().endsWith("ok")) }
        assertEquals(12, opened.get())
        assertEquals(8, most.get())
    }

    @Test fun closeEndsTheListenerAndEveryConnection() {
        val reached = CountDownLatch(1)
        serve { s -> readHead(s.getInputStream()); reached.countDown(); s.getInputStream().read() }
        val t = start()
        t.connect().use {
            it.send("GET / HTTP/1.1\r\nHost: ${t.hostName}\r\n\r\n")
            assertTrue(reached.await(10, TimeUnit.SECONDS))
            t.close()
            assertFalse(runCatching { it.readText() }.getOrDefault("").startsWith("HTTP/1.1 200"))
        }
        assertTrue(runCatching { t.connect().close() }.isFailure)
    }
}
