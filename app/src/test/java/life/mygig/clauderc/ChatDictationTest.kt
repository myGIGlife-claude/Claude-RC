package life.mygig.clauderc

import life.mygig.clauderc.ui.screens.mergeDictation
import org.junit.Assert.assertEquals
import org.junit.Test

class ChatDictationTest {
    @Test fun anEmptyDraftTakesTheWords() {
        assertEquals("hello there", mergeDictation("", "hello there"))
        assertEquals("hello there", mergeDictation("   ", "  hello there "))
    }

    @Test fun addsAfterWhatIsTypedWithOneSpace() {
        assertEquals("look at this file", mergeDictation("look at", "this file"))
        assertEquals("look at this file", mergeDictation("look at ", "this file"))
        assertEquals("look at this file", mergeDictation("look at   ", " this file"))
        assertEquals("look at this file", mergeDictation("look at\t", "this file"))
    }

    @Test fun neverReplacesOrChangesTheDraft() {
        // What was typed stays exactly as it was (inner spacing, punctuation, line breaks).
        assertEquals("a  b, c\nd e", mergeDictation("a  b, c\nd", "e"))
        assertEquals("/model opus", mergeDictation("/model", "opus"))
    }

    @Test fun keepsALineBreakAtTheEnd() {
        assertEquals("first line\nsecond", mergeDictation("first line\n", "second"))
    }

    @Test fun squeezesSpacesInTheWords() {
        assertEquals("one two three", mergeDictation("", "one   two \t three"))
    }

    @Test fun nothingHeardLeavesTheDraft() {
        assertEquals("typed ", mergeDictation("typed ", ""))
        assertEquals("typed", mergeDictation("typed", "   "))
        assertEquals("", mergeDictation("", ""))
    }
}
