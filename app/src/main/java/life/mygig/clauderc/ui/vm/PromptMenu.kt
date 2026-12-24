package life.mygig.clauderc.ui.vm

/** One selectable option in a Claude Code terminal menu. [key] is the digit to send to pick it. */
data class PromptOption(val key: String, val label: String, val selected: Boolean)

/** A parsed Claude Code select menu (plan approval, permission prompt, trust-folder, …). */
data class PromptMenu(val question: String, val options: List<PromptOption>)

// A menu option line: optional "❯"/">" cursor, then "N." then the label. tmux capture is plain text.
private val OPTION_RE = Regex("""^\s*(\u276f|>)?\s*([1-9])\.\s+(\S.*?)\s*$""")

/**
 * Pull Claude Code's on-screen select menu out of a captured terminal [screen] so the app can show
 * real labeled buttons instead of the raw dump. Recognises a run of consecutively numbered options
 * (1, 2, 3, …), the shape every Claude Code prompt uses: plan approval, tool/Bash permission, and
 * the trust-folder prompt. The question is the nearest non-blank line above the first option.
 *
 * Returns null when there is no such menu (free-text questions, arrow-only pickers, plain output) —
 * the caller then falls back to the raw screen with arrow keys. Shortcut: a label that wrapped onto
 * a second line keeps only its first line; upgrade only if real menus start wrapping.
 */
fun parsePromptMenu(screen: String): PromptMenu? {
    val lines = screen.lines()
    var start = -1
    val opts = mutableListOf<PromptOption>()
    for ((i, line) in lines.withIndex()) {
        val m = OPTION_RE.matchEntire(line)
        if (m != null && m.groupValues[2].toInt() == opts.size + 1) {
            if (opts.isEmpty()) start = i
            // Claude Code lays options out in columns (name, then a run of spaces, then a
            // description). Keep just the name column so a button label stays short.
            val label = m.groupValues[3].split(Regex(" {2,}")).first().trim()
            opts += PromptOption(m.groupValues[2], label, selected = m.groupValues[1].isNotEmpty())
        } else if (opts.isNotEmpty()) {
            break // the numbered run ended
        }
    }
    if (opts.size < 2) return null // a lone "1. foo" in prose is not a menu
    val question = lines.take(start).map { it.trim() }.lastOrNull { it.isNotEmpty() }.orEmpty()
    return PromptMenu(question, opts)
}
