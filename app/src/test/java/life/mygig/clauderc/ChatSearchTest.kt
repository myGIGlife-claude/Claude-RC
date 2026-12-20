package life.mygig.clauderc

import life.mygig.clauderc.api.ChatMessage
import life.mygig.clauderc.ui.screens.conversationText
import life.mygig.clauderc.ui.screens.findMatches
import org.junit.Assert.assertEquals
import org.junit.Test

class ChatSearchTest {
    private val msgs = listOf(
        ChatMessage("1", "user", "Fix the Login bug"),
        ChatMessage("2", "tool", "Bash: grep login"),
        ChatMessage("3", "assistant", "Done, login works"),
        ChatMessage("4", "file", "", files = listOf("/tmp/out/report.pdf", "b.png")),
    )

    @Test fun matchesIgnoreCaseAndSkipToolRows() = assertEquals(listOf(0, 2), findMatches(msgs, "LOGIN"))
    @Test fun blankQueryMatchesNothing() = assertEquals(emptyList<Int>(), findMatches(msgs, "  "))

    @Test fun conversationTextPrefixesAndSkipsTools() {
        assertEquals(
            "You:\nFix the Login bug\n\nClaude:\nDone, login works\n\nClaude sent: report.pdf, b.png",
            conversationText(msgs),
        )
    }
}
