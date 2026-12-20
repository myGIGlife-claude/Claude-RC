package life.mygig.clauderc

import life.mygig.clauderc.ui.vm.SHARE_ITEMS_MAX
import life.mygig.clauderc.ui.vm.SHARE_TEXT_MAX
import life.mygig.clauderc.ui.vm.appendToDraft
import life.mygig.clauderc.ui.vm.parseShare
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ShareTest {
    private val send = "android.intent.action.SEND"

    @Test fun otherActionsAndEmptySharesAreIgnored() {
        assertNull(parseShare("android.intent.action.VIEW", "hi", emptyList()))
        assertNull(parseShare(null, "hi", emptyList()))
        assertNull(parseShare(send, "  \n", emptyList()))
        assertNull(parseShare(send, null, listOf("file:///data/data/x/secret")))
    }

    @Test fun onlyContentUrisSurviveAndDuplicatesGo() {
        val p = parseShare(send, null, listOf("content://a/1", "file:///etc/passwd", "content://a/1", "http://x/y", "CONTENT://a/2"))!!
        assertEquals(listOf("content://a/1", "CONTENT://a/2"), p.uris)
    }

    @Test fun capsItemsAndText() {
        val many = (1..50).map { "content://a/$it" }
        assertEquals(SHARE_ITEMS_MAX, parseShare("android.intent.action.SEND_MULTIPLE", null, many)!!.uris.size)
        assertEquals(SHARE_TEXT_MAX, parseShare(send, "x".repeat(SHARE_TEXT_MAX + 500), emptyList())!!.text.length)
    }

    @Test fun controlCharactersAreDroppedNewlinesKept() {
        assertEquals("a\nb\tc", parseShare(send, "a\u0000\nb\u001b\tc", emptyList())!!.text)
    }

    @Test fun draftAppend() {
        assertEquals("link", appendToDraft("", "link"))
        assertEquals("typed", appendToDraft("typed", ""))
        assertEquals("typed\nlink", appendToDraft("typed \n", "link"))
    }
}
