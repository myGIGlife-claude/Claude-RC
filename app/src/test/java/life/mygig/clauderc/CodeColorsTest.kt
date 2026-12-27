package life.mygig.clauderc

import life.mygig.clauderc.ui.screens.CodeKind
import life.mygig.clauderc.ui.screens.CodeSpan
import life.mygig.clauderc.ui.screens.MAX_COLORED_CODE
import life.mygig.clauderc.ui.screens.codeColor
import life.mygig.clauderc.ui.screens.codeSpans
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.random.Random

class CodeColorsTest {
    private val langs = listOf(
        "kotlin", "java", "js", "ts", "python", "bash", "json", "yaml", "go", "rust", "c", "c++", "c#", "php", "ruby", "sql", "html", "xml", "css", "scss", "diff",
    )

    /** Each colored part as "Kind:text". */
    private fun parts(lang: String, code: String): List<String> = codeSpans(code, lang).map { "${it.kind}:${code.substring(it.start, it.end)}" }

    private fun assertSound(code: String, spans: List<CodeSpan>) {
        var at = 0
        for (s in spans) {
            assertTrue("$s after $at", s.start >= at && s.end > s.start && s.end <= code.length)
            at = s.end
        }
    }

    @Test fun kotlinCode() {
        assertEquals(listOf("Keyword:val", "Number:1_000", "Comment:// it's one"), parts("kotlin", "val x = 1_000 // it's one"))
        assertEquals(listOf("Text:\"a\\\"b\"", "Text:'c'"), parts("kotlin", "f(\"a\\\"b\", 'c')"))
        // A raw string: the backslash before the closing quotes doesn't escape them.
        assertEquals(listOf("Text:\"\"\"\\d\n\\\"\"\"", "Keyword:in"), parts("kotlin", "\"\"\"\\d\n\\\"\"\" in"))
        // A keyword is a whole word, and not a member's name.
        assertEquals(emptyList<String>(), parts("kotlin", "value.data = format"))
        assertEquals(listOf("Keyword:for", "Keyword:in", "Number:0", "Number:9"), parts("kotlin", "for (i in 0..9)"))
    }

    @Test fun multiLineAndUnterminated() {
        assertEquals(listOf("Comment:/* a\nb */", "Keyword:int"), parts("java", "/* a\nb */ int"))
        assertEquals(listOf("Comment:/* a\nb"), parts("java", "/* a\nb"))
        assertEquals(listOf("Text:\"abc", "Keyword:return"), parts("java", "\"abc\nreturn"))
        assertEquals(listOf("Text:'''a\nb"), parts("python", "'''a\nb"))
        assertEquals(listOf("Text:\"a\\"), parts("js", "\"a\\"))
        assertEquals(listOf("Comment:<!-- a"), parts("html", "<!-- a"))
        assertEquals(listOf("Keyword:echo", "Text:'a", "Keyword:exit"), parts("bash", "echo 'a\nexit"))
    }

    @Test fun shellAndYaml() {
        assertEquals(listOf("Keyword:echo", "Text:'a\nb'", "Comment:# note"), parts("bash", "echo 'a\nb' \$# x#y # note"))
        assertEquals(emptyList<String>(), parts("bash", "apt-get \$if --in don't"))
        assertEquals(listOf("Keyword:true", "Comment:# yes"), parts("yaml", "it: don't\nok: true # yes"))
    }

    @Test fun otherLanguages() {
        assertEquals(listOf("Keyword:fn", "Keyword:str", "Text:'x'", "Text:'\\n'"), parts("rust", "fn f<'a>(s: &'a str) 'x' '\\n'"))
        assertEquals(listOf("Keyword:SELECT", "Text:'it'", "Text:'s'", "Comment:-- hm"), parts("sql", "SELECT 'it''s' -- hm"))
        assertEquals(listOf("Keyword:#include"), parts("c", "#include <x.h>"))
        assertEquals(listOf("Number:1'000", "Number:0xFE", "Number:1e-9"), parts("c++", "1'000 0xFE-x 1e-9"))
        assertEquals(listOf("Text:\"a\"", "Number:1.5", "Keyword:null"), parts("json", "{\"a\": [1.5, null]}"))
        assertEquals(listOf("Keyword:@media", "Number:12px"), parts("css", "@media { font-size: 12px }"))
        assertEquals(listOf("Text:`a\nb`"), parts("go", "`a\nb`"))
        assertEquals(listOf("Comment:=begin\nx\n=end", "Keyword:defined?"), parts("ruby", "=begin\nx\n=end\ndefined? y"))
        assertEquals(listOf("Keyword:echo", "Text:'x'", "Comment:// y"), parts("php", "echo \$class . 'x'; // y"))
        assertEquals(listOf("Keyword:<a", "Text:\"x>y\"", "Keyword:</a"), parts("html", "<a href=\"x>y\">it's 1 < 2</a>"))
        assertEquals(listOf("Keyword:@@ -1 +1 @@", "Removed:-a", "Added:+b"), parts("diff", "@@ -1 +1 @@\n-a\n+b\n c"))
    }

    @Test fun plainWhenUnknownEmptyOrTooLong() {
        assertEquals(emptyList<CodeSpan>(), codeSpans("val x = 1", ""))
        assertEquals(emptyList<CodeSpan>(), codeSpans("val x = 1", "nosuchlanguage"))
        for (l in langs) assertEquals(emptyList<CodeSpan>(), codeSpans("", l))
        assertEquals(emptyList<CodeSpan>(), codeSpans("1".repeat(MAX_COLORED_CODE + 1), "kotlin"))
        assertEquals(1, codeSpans("1".repeat(MAX_COLORED_CODE), "kotlin").size)
    }

    @Test fun anyInputGivesOrderedSpansInRange() {
        val rnd = Random(7)
        val bits = listOf(
            "\"", "'", "`", "\"\"\"", "\\", "\n", " ", "/*", "*/", "//", "#", "--", "<", ">", "<!--", "=begin", "@", "\$", "-", "+", ".", "0x1", "9", "if", "é", "😀",
        )
        repeat(3000) {
            val code = List(rnd.nextInt(0, 25)) { bits[rnd.nextInt(bits.size)] }.joinToString("")
            for (l in langs) assertSound(code, codeSpans(code, l))
        }
    }

    @Test(timeout = 10_000) fun bigInputsAreQuick() {
        for (bit in listOf("\"", "'", "\\\"", "'\n", "\"a\" ", "/*", "/", "<a '", "1e", "a ", "-", "`\\", "=begin")) {
            val code = bit.repeat(MAX_COLORED_CODE / bit.length)
            for (l in langs) assertSound(code, codeSpans(code, l))
        }
    }

    // ----- contrast on the code box (surfaceContainerHighest in Theme.kt) -----

    private fun luminance(argb: Long): Double {
        fun channel(shift: Int): Double {
            val c = ((argb shr shift) and 0xFF) / 255.0
            return if (c <= 0.03928) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    @Test fun colorsAreReadable() {
        for ((dark, box) in listOf(false to 0xFFE1DED5, true to 0xFF26272D)) for (kind in CodeKind.entries) {
            val a = luminance(codeColor(kind, dark))
            val b = luminance(box)
            val ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
            assertTrue("$kind, dark=$dark: $ratio", ratio >= 4.5)
        }
    }
}
