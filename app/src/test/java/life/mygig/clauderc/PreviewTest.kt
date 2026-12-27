package life.mygig.clauderc

import java.io.Closeable
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import life.mygig.clauderc.api.ApiException
import life.mygig.clauderc.api.Codes
import life.mygig.clauderc.api.PreviewAddress
import life.mygig.clauderc.api.PreviewPort
import life.mygig.clauderc.api.PreviewPorts
import life.mygig.clauderc.api.TOOLS_MIN_SCRIPT_API
import life.mygig.clauderc.api.groupPreviewPorts
import life.mygig.clauderc.ssh.PreviewTunnel
import life.mygig.clauderc.ssh.SshFailure
import life.mygig.clauderc.ui.vm.PreviewController
import life.mygig.clauderc.ui.vm.PreviewState
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class PreviewTest {
    private val json = Json { ignoreUnknownKeys = true; coerceInputValues = true }

    // ---- Ports ----

    @Test fun parsesPorts() {
        val d = json.decodeFromString<PreviewPorts>("""{"ports":[{"port":5173,"process":"node","project":"shop"},{"port":8000}]}""")
        assertEquals(PreviewPort(5173, "node", "shop"), d.ports[0])
        assertEquals(PreviewPort(8000, "", ""), d.ports[1])
        assertTrue(json.decodeFromString<PreviewPorts>("""{"ports":[]}""").ports.isEmpty())
    }

    @Test fun groupsPortsByProject() {
        val g = groupPreviewPorts(
            listOf(PreviewPort(9000, "python3", "web"), PreviewPort(5174, "node", "shop"), PreviewPort(3000, "node", "api"), PreviewPort(5173, "node", "shop")),
            "shop",
        )
        assertEquals(listOf(5173, 5174), g.own.map { it.port })
        assertEquals(listOf("api", "web"), g.other.map { it.project })
        assertTrue(groupPreviewPorts(listOf(PreviewPort(3000, "node", "shop-2")), "shop").own.isEmpty())
    }

    // ---- Addresses ----

    private val token = "ab12".repeat(8)
    private val address = PreviewAddress("http://$token.localhost:40123/", 5173)

    @Test fun onlyItsOwnOriginIsInside() {
        assertTrue(address.inside("http://$token.localhost:40123/"))
        assertTrue(address.inside("http://$token.localhost:40123/a/b?c=d#e"))
        for (outside in listOf(
            "http://$token.localhost:40124/",
            "http://$token.localhost:401234/",
            "http://$token.localhost/",
            "http://$token.localhost.evil.example/",
            "http://$token.localhost:40123.evil.example/",
            "http://$token.localhost:40123@evil.example/",
            "http://user@$token.localhost:40123/",
            "http://evil.example/http://$token.localhost:40123/",
            "http://x$token.localhost:40123/",
            "http://localhost:40123/",
            "https://$token.localhost:40123/",
            "ws://$token.localhost:40123/",
            "intent://$token.localhost:40123/#Intent;end",
            "file:///sdcard/x", "content://x/y", "javascript:alert(1)", "data:text/html,x", "about:blank", "",
        )) assertFalse(outside, address.inside(outside))
    }

    @Test fun linksToTheDevServersOwnNameGoThroughTheTunnel() {
        assertEquals("http://$token.localhost:40123/x?y", address.viaTunnel("http://localhost:5173/x?y"))
        for (other in listOf("http://localhost:3000/x", "http://localhost:5173.evil.example/", "https://example.com/")) {
            assertEquals(other, address.viaTunnel(other))
        }
    }

    @Test fun theShownAddressNeverHasTheToken() {
        assertEquals("localhost:5173/", address.shown("http://$token.localhost:40123/"))
        assertEquals("localhost:5173/shop?id=1", address.shown("http://$token.localhost:40123/shop?id=1"))
        assertEquals("localhost:5173", address.shown("https://example.com/"))
        for (text in listOf(
            "http://$token.localhost:40123/?back=http://$token.localhost:40123/x",
            "http://$token.localhost:40123/?back=http%3A%2F%2F$token.localhost%3A40123",
            "http://$token.localhost:40123/#${token.uppercase()}",
            "http://$token.localhost:1/",
        )) {
            assertFalse(address.shown(text).contains(token, ignoreCase = true))
            assertFalse(address.hide(text).contains(token, ignoreCase = true))
        }
        assertFalse(address.toString().contains(token))
    }

    @Test fun onlyPlainWebLinksMayLeave() {
        assertEquals("example.com", address.externalHost("https://example.com/a?b"))
        assertEquals("example.com:8080", address.externalHost("http://example.com:8080"))
        assertEquals("[::1]:80", address.externalHost("http://[::1]:80/"))
        assertEquals("evil.example", address.externalHost("https://bank.example@evil.example/"))
        for (no in listOf(
            "intent://example.com/#Intent;scheme=https;end", "market://details?id=x", "tel:123", "file:///x", "javascript:alert(1)",
            "https://", "https:///x", "https://a b/", "https://good.example\\@evil.example/",
            "http://$token.localhost:1/", "https://example.com/?from=http://$token.localhost:40123/",
        )) assertNull(no, address.externalHost(no))
    }

    // ---- State ----

    private val job = Job()
    private val tunnels = Collections.synchronizedList(ArrayList<PreviewTunnel>())
    private val log = Collections.synchronizedList(ArrayList<String>())

    @After fun tearDown() {
        job.cancel()
        tunnels.toList().forEach { it.close() }
    }

    /** A real tunnel that never gets a connection; [closed] opens once it is closed. */
    private fun tunnel(port: Int, closed: CountDownLatch = CountDownLatch(1)): PreviewTunnel =
        PreviewTunnel(port, openUpstream = { error("not used") }, onClose = { log += "tunnel"; closed.countDown() }).also { tunnels += it }

    private fun CountDownLatch.reached() = await(5, TimeUnit.SECONDS)

    private fun controller(
        ports: suspend () -> List<PreviewPort> = { emptyList() },
        api: Int = TOOLS_MIN_SCRIPT_API,
        keepMs: Long = 60_000,
        open: suspend (Int) -> PreviewTunnel = { tunnel(it) },
    ) = PreviewController(CoroutineScope(job + Dispatchers.Unconfined), { api }, ports, Dispatchers.Unconfined, keepMs, open)

    @Test fun hiddenOnOlderServers() {
        val c = controller(api = TOOLS_MIN_SCRIPT_API - 1)
        assertFalse(c.supported())
        c.show("shop")
        assertEquals(PreviewState.Closed, c.state.value)
    }

    @Test fun theOnlyPortOfTheProjectOpensStraightAway() {
        val c = controller(ports = { listOf(PreviewPort(5173, "node", "shop"), PreviewPort(3000, "node", "api")) })
        c.show("shop")
        assertEquals(5173, (c.state.value as PreviewState.Page).port)
        // "Choose another dev server" must not jump back into it.
        c.show("shop", pick = true)
        assertEquals(listOf(3000), (c.state.value as PreviewState.Ports).groups!!.other.map { it.port })
    }

    @Test fun severalPortsOrNoneAreListed() {
        var ports = listOf(PreviewPort(1, "", "shop"), PreviewPort(2, "", "shop"))
        val c = controller(ports = { ports })
        c.show("shop")
        assertEquals(2, (c.state.value as PreviewState.Ports).groups!!.own.size)
        ports = listOf(PreviewPort(3, "", "api"))
        c.show("shop")
        assertTrue((c.state.value as PreviewState.Ports).groups!!.own.isEmpty())
    }

    @Test fun aFailedListSaysWhyAndCanBeRetried() {
        var fail = true
        val c = controller(ports = { if (fail) throw ApiException(Codes.TIMEOUT, "x") else emptyList() })
        c.show("shop")
        val s = c.state.value as PreviewState.Ports
        assertFalse(s.loading)
        assertTrue(s.error!!.isNotEmpty())
        fail = false
        c.show("shop")
        assertNull((c.state.value as PreviewState.Ports).error)
    }

    @Test fun aListThatArrivesAfterCloseIsDropped() {
        val answer = CompletableDeferred<List<PreviewPort>>()
        val c = controller(ports = { answer.await() })
        c.show("shop")
        c.close()
        answer.complete(listOf(PreviewPort(5173, "node", "shop")))
        assertEquals(PreviewState.Closed, c.state.value)
        assertTrue(tunnels.isEmpty())
    }

    @Test fun aTunnelThatOpensAfterCloseIsClosed() {
        val late = CompletableDeferred<PreviewTunnel>()
        val c = controller(open = { late.await() })
        c.open("shop", 5173)
        assertTrue(c.state.value is PreviewState.Opening)
        c.close()
        val closed = CountDownLatch(1)
        late.complete(tunnel(5173, closed))
        assertTrue(closed.reached())
        assertEquals(PreviewState.Closed, c.state.value)
    }

    @Test fun aTunnelToTheOldServerNeverReplacesTheNewOne() {
        val answers = ArrayList<CompletableDeferred<PreviewTunnel>>()
        val c = controller(open = { CompletableDeferred<PreviewTunnel>().also { answers += it }.await() })
        c.open("shop", 5173)
        c.clearServerState()   // another server
        c.open("blog", 4000)
        val oldClosed = CountDownLatch(1)
        answers[0].complete(tunnel(5173, oldClosed))
        assertTrue(oldClosed.reached())
        assertTrue(c.state.value is PreviewState.Opening)
        val fresh = tunnel(4000)
        answers[1].complete(fresh)
        assertSame(fresh, (c.state.value as PreviewState.Page).tunnel)
    }

    @Test fun thePageClosesBeforeItsTunnel() {
        val closed = CountDownLatch(1)
        val c = controller(open = { tunnel(it, closed) })
        c.open("shop", 5173)
        val t = (c.state.value as PreviewState.Page).tunnel
        val page = Closeable { log += "page" }
        assertSame(page, c.page(t) { page })
        assertSame(page, c.page(t) { error("rebuilt screens keep the page") })
        c.clearServerState()
        assertTrue(closed.reached())
        assertEquals(listOf("page", "tunnel"), log.toList())
        assertNull(c.page(t) { error("no page for a closed tunnel") })
    }

    @Test fun lockingPausesAndReconnectOpensAgain() {
        val closed = CountDownLatch(1)
        val c = controller(open = { tunnel(it, closed) })
        c.open("shop", 5173)
        c.pause()
        assertEquals(PreviewState.Paused("shop", 5173), c.state.value)
        assertTrue(closed.reached())
        c.reconnect()
        assertEquals(5173, (c.state.value as PreviewState.Page).port)
        c.close()
        c.pause()   // nothing open: stays closed
        assertEquals(PreviewState.Closed, c.state.value)
    }

    @Test fun pausesAfterAWhileInTheBackground() = runBlocking {
        val c = controller(keepMs = 50)
        c.open("shop", 5173)
        c.setForeground(false)
        c.setForeground(true)   // back in time
        Thread.sleep(200)
        assertTrue(c.state.value is PreviewState.Page)
        c.setForeground(false)
        withTimeout(5_000) { c.state.first { it is PreviewState.Paused } }
        Unit
    }

    @Test fun aFailedOpenSaysWhy() {
        val c = controller(open = { throw SshFailure(SshFailure.Kind.TIMEOUT, "x") })
        c.open("shop", 5173)
        assertEquals("The server took too long to answer.", (c.state.value as PreviewState.Failed).message)
    }

    @Test fun aCrashedPageEndsThePreviewNotTheApp() {
        val c = controller()
        c.open("shop", 5173)
        c.fail("The page crashed.")
        assertEquals(PreviewState.Failed("shop", 5173, "The page crashed."), c.state.value)
    }
}
