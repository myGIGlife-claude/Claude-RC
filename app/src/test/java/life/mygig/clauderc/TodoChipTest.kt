package life.mygig.clauderc

import life.mygig.clauderc.api.TodoItem
import life.mygig.clauderc.ui.screens.todoChipText
import org.junit.Assert.assertEquals
import org.junit.Test

class TodoChipTest {
    @Test fun countsAndActiveText() {
        val t = listOf(TodoItem("a", "completed"), TodoItem("b", "in_progress", "Doing b"), TodoItem("c"))
        assertEquals("1/3 tasks · Doing b", todoChipText(t))
        assertEquals("0/1 tasks · b", todoChipText(listOf(TodoItem("b", "in_progress"))))
        assertEquals("0/1 tasks", todoChipText(listOf(TodoItem("c"))))
    }
}
