package life.mygig.clauderc

import life.mygig.clauderc.ui.vm.parsePromptMenu
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PromptMenuTest {
    @Test fun permissionPrompt() {
        val m = parsePromptMenu(
            """
            Bash command
              rm -rf dist
              Delete the build output
            Do you want to proceed?
            ❯ 1. Yes
              2. Yes, and don't ask again for rm commands in /home/x
              3. No, and tell Claude what to do differently (esc)
            """.trimIndent()
        )!!
        assertEquals("Do you want to proceed?", m.question)
        assertEquals(3, m.options.size)
        assertEquals("1", m.options[0].key)
        assertEquals("Yes", m.options[0].label)
        assertTrue(m.options[0].selected)          // ❯ cursor
        assertTrue(!m.options[1].selected)
    }

    @Test fun planApproval() {
        val m = parsePromptMenu(
            """
            Ready to code?
            ❯ 1. Yes, and auto-accept edits
              2. Yes, and manually approve edits
              3. No, keep planning
            """.trimIndent()
        )!!
        assertEquals("Ready to code?", m.question)
        assertEquals(3, m.options.size)
        assertEquals("No, keep planning", m.options[2].label)
    }

    @Test fun trustFolder() {
        val m = parsePromptMenu("Do you trust the files in this folder?\n❯ 1. Yes, proceed\n  2. No, exit")!!
        assertEquals(2, m.options.size)
        assertEquals("No, exit", m.options[1].label)
    }

    @Test fun plainOutputIsNotAMenu() {
        assertNull(parsePromptMenu("Working on it…\nRunning tests now."))
    }

    @Test fun loneNumberInProseIsNotAMenu() {
        assertNull(parsePromptMenu("Step 1. Install deps\nThen build it."))
    }

    @Test fun nonConsecutiveNumbersAreNotAMenu() {
        // Must start at 1 and run 1,2,3,…; a "2." without a "1." before it is just text.
        assertNull(parsePromptMenu("See point 2. below\n3. and this one too"))
    }
}
