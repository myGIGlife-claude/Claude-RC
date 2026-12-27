package life.mygig.clauderc.ui.screens

// ---------------------------------------------------------------------------------------------------------------------
// Colors for code in a reply: a small tokenizer, pure Kotlin. It only says which parts of the text get which color, so the
// text (and what Copy copies) never changes. One pass, no regexes: every step moves forward, so the time is linear.
// It is a reading aid, not a compiler: odd cases (a quote in a JS regex, nested templates) may color a line wrongly.
// ---------------------------------------------------------------------------------------------------------------------

internal enum class CodeKind { Comment, Text, Number, Keyword, Added, Removed }

/** Characters [start, end) of the code are of this [kind]. */
internal data class CodeSpan(val start: Int, val end: Int, val kind: CodeKind)

/** Longer code stays plain, so a huge paste can't slow the chat down. */
internal const val MAX_COLORED_CODE = 20_000

/** ARGB; each has at least 4.5:1 on the code box (surfaceContainerHighest). CodeColorsTest checks that. */
internal fun codeColor(kind: CodeKind, dark: Boolean): Long = when (kind) {
    CodeKind.Comment -> if (dark) 0xFFA8A49B else 0xFF5C5952
    CodeKind.Text -> if (dark) 0xFF8FD19E else 0xFF1F6237
    CodeKind.Number -> if (dark) 0xFFF2C46D else 0xFF7D4600
    CodeKind.Keyword -> if (dark) 0xFFC9A9F5 else 0xFF6A35A8
    CodeKind.Added -> if (dark) 0xFF7FD4A8 else 0xFF146B44
    CodeKind.Removed -> if (dark) 0xFFF09A9D else 0xFFA31F24
}

/** The colored parts of [code], in order and never overlapping; empty for an unknown [lang] or very long code. */
internal fun codeSpans(code: String, lang: String): List<CodeSpan> {
    if (code.length > MAX_COLORED_CODE) return emptyList()
    return when (lang) {
        "diff", "patch" -> diffSpans(code)
        "html", "xml", "svg", "xhtml" -> markupSpans(code)
        else -> SYNTAXES[lang]?.let { scan(code, it) } ?: emptyList()
    }
}

private class Syntax(
    words: String,
    val line: List<String> = listOf("//"),
    /** Block comments open with first and close with second. */
    val block: Pair<String, String>? = "/*" to "*/",
    /** Strings that may span lines, by their delimiter; the value says whether a backslash escapes in them. */
    val long: Map<String, Boolean> = emptyMap(),
    val quotes: String = "\"'",
    /** Quotes in which a backslash is an ordinary character. */
    val raw: String = "",
    /** Ordinary quotes may span lines too. */
    val multiline: Boolean = false,
    /** Shell and YAML: "#" starts a comment only after a space, and an apostrophe inside a word (don't) opens nothing. */
    val loose: Boolean = false,
    /** Names may contain "-" (apt-get, font-size). */
    val dashes: Boolean = false,
    /** Rust: 'a' is a character, 'a alone is a lifetime. */
    val lifetimes: Boolean = false,
    /** CSS: every @word is a keyword. */
    val atWords: Boolean = false,
    val ignoreCase: Boolean = false,
) {
    val words: Set<String> = words.split(' ').toSet()
}

private val KOTLIN = Syntax(
    "abstract actual annotation as break by catch class companion const constructor continue crossinline data do else enum expect external false final finally for fun " +
        "get if import in infix init inline inner interface internal is lateinit noinline null object open operator out override package private protected public " +
        "reified return sealed set super suspend tailrec this throw true try typealias val var vararg when where while",
    long = mapOf("\"\"\"" to false),
)
private val JAVA = Syntax(
    "abstract assert boolean break byte case catch char class const continue default do double else enum extends false final finally float for if implements import " +
        "instanceof int interface long native new null package permits private protected public record return sealed short static strictfp super switch synchronized " +
        "this throw throws transient true try var void volatile while yield",
    long = mapOf("\"\"\"" to true),
)
private val SCRIPT = Syntax(
    "abstract any as async await boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from " +
        "function get if implements import in instanceof interface keyof let namespace never new null number of private protected public readonly return satisfies set " +
        "static string super switch this throw true try type typeof undefined unknown var void while with yield",
    long = mapOf("`" to true),
)
private val PYTHON = Syntax(
    "False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or " +
        "pass raise return self try while with yield",
    line = listOf("#"), block = null, long = mapOf("\"\"\"" to true, "'''" to true),
)
private val SHELL = Syntax(
    "alias break case cd continue do done echo elif else esac eval exec exit export false fi for function if in local read readonly return select set shift source " +
        "sudo then trap true unset until while",
    line = listOf("#"), block = null, raw = "'", multiline = true, loose = true, dashes = true,
)
private val JSON = Syntax("true false null", quotes = "\"")
private val YAML = Syntax("true false null yes no on off True False", line = listOf("#"), block = null, raw = "'", loose = true, dashes = true)
private val GO = Syntax(
    "any bool break byte case chan const continue default defer else error fallthrough false float32 float64 for func go goto if import int int32 int64 interface iota " +
        "map nil package range return rune select string struct switch true type uint uint32 uint64 var",
    long = mapOf("`" to false),
)
private val RUST = Syntax(
    "as async await bool break char const continue crate dyn else enum extern f32 f64 false fn for i32 i64 if impl in let loop match mod move mut pub ref return self " +
        "Self static str struct super trait true type u8 u32 u64 union unsafe use usize where while",
    multiline = true, lifetimes = true,
)
private val C = Syntax(
    "#define #elif #else #endif #error #if #ifdef #ifndef #include #pragma #undef alignas alignof auto bool break case catch char class concept const consteval " +
        "constexpr continue co_await co_return co_yield decltype default delete do double else enum explicit export extern false final float for friend goto if inline " +
        "int long mutable namespace new noexcept nullptr operator override private protected public register requires return short signed sizeof static static_assert " +
        "static_cast struct switch template this throw true try typedef typename union unsigned using virtual void volatile while NULL",
)
private val CSHARP = Syntax(
    "#else #endif #endregion #if #nullable #region abstract as async await base bool break byte case catch char class const continue decimal default delegate do " +
        "double else enum event explicit extern false finally fixed float for foreach get if implicit in init int interface internal is lock long namespace new null " +
        "object operator out override params private protected public readonly record ref required return sealed set short static string struct switch this throw true " +
        "try typeof uint ulong using var virtual void volatile when where while with yield",
    long = mapOf("\"\"\"" to false),
)
// "#" isn't a comment here: today it far more often starts an attribute, #[Route].
private val PHP = Syntax(
    "abstract and array as break case catch class clone const continue declare default do echo else elseif empty enum extends false final finally fn for foreach " +
        "function global if implements include include_once instanceof interface isset match namespace new null or print private protected public readonly require " +
        "require_once return static switch throw trait true try unset use var while yield",
)
private val RUBY = Syntax(
    "alias and begin break case class def defined? do else elsif end ensure extend false for if in include module next nil not or private protected public raise redo " +
        "require require_relative rescue retry return self super then true undef unless until when while yield attr_accessor attr_reader attr_writer",
    line = listOf("#"), block = "=begin" to "=end",
)
private val SQL = Syntax(
    "add all alter and any as asc begin between by cascade case check column commit constraint create cross database default delete desc distinct drop else end exists " +
        "explain false foreign from full function grant group having if in index inner insert into is join key left like limit not null offset on or order outer over " +
        "partition primary references returning right rollback select set table then transaction trigger true truncate union unique update using values view when where with",
    line = listOf("--"), raw = "\"'", multiline = true, ignoreCase = true,
)
private val CSS = Syntax("important", line = emptyList(), dashes = true, atWords = true)
private val SCSS = Syntax("important", dashes = true, atWords = true)

private val SYNTAXES: Map<String, Syntax> = listOf(
    KOTLIN to "kotlin kt kts",
    JAVA to "java",
    SCRIPT to "javascript js jsx mjs cjs typescript ts tsx mts cts",
    PYTHON to "python py python3",
    SHELL to "shell sh bash zsh console terminal shell-session",
    JSON to "json jsonc json5 jsonl",
    YAML to "yaml yml",
    GO to "go golang",
    RUST to "rust rs",
    C to "c h cpp c++ cc cxx hpp",
    CSHARP to "csharp c# cs",
    PHP to "php",
    RUBY to "ruby rb",
    SQL to "sql mysql postgresql postgres psql sqlite plsql tsql",
    CSS to "css",
    SCSS to "scss less",
).flatMap { (syntax, names) -> names.split(' ').map { it to syntax } }.toMap()

private fun scan(code: String, s: Syntax): List<CodeSpan> {
    val n = code.length
    val out = mutableListOf<CodeSpan>()
    val quotes = QuoteEnds(code)
    var i = 0
    fun mark(end: Int, kind: CodeKind) { out.add(CodeSpan(i, end, kind)); i = end }
    while (i < n) {
        val c = code[i]
        val before = if (i > 0) code[i - 1] else '\n'
        val next = if (i + 1 < n) code[i + 1] else '\n'
        if (s.block != null && code.startsWith(s.block.first, i)) {
            val close = code.indexOf(s.block.second, i + s.block.first.length)
            mark(if (close < 0) n else close + s.block.second.length, CodeKind.Comment)
            continue
        }
        if (s.line.any { code.startsWith(it, i) } && (!s.loose || before.isWhitespace() || before == ';')) {
            mark(lineEnd(code, i), CodeKind.Comment)
            continue
        }
        val long = s.long.entries.firstOrNull { code.startsWith(it.key, i) }
        if (long != null) {
            mark(quotes.find(i + long.key.length, long.key, escapes = long.value, multiline = true) ?: n, CodeKind.Text)
            continue
        }
        when {
            c == '\'' && s.lifetimes && next != '\\' && code.getOrNull(i + 2) != '\'' -> {
                i++
                while (i < n && isNamePart(code[i])) i++
            }
            c in s.quotes && !(c == '\'' && s.loose && before.isLetterOrDigit()) ->
                mark(quotes.end(i, escapes = c !in s.raw, multiline = s.multiline), CodeKind.Text)
            c == '\\' -> i = minOf(i + 2, n)   // an escaped quote outside a string opens nothing
            c in '0'..'9' -> mark(numberEnd(code, i), CodeKind.Number)
            startsName(c, next, s.dashes) -> {
                var e = i + 1
                while (e < n && (isNamePart(code[e]) || (s.dashes && code[e] == '-'))) e++
                if (e < n && code[e] == '?' && e - i == 7 && code.startsWith("defined", i)) e++   // Ruby's defined?
                val word = code.substring(i, e)
                val member = before == '.' && !(i > 1 && code[i - 2] == '.')   // x.default is a name, 0..end is not
                val key = if (s.ignoreCase) word.lowercase() else word
                if ((key in s.words && !member) || (s.atWords && c == '@')) mark(e, CodeKind.Keyword) else i = e
            }
            else -> i++
        }
    }
    return out
}

private fun isNamePart(c: Char) = c == '_' || c.isLetterOrDigit()

/** A letter or "_", or a sign that belongs to the name after it: \$if, @media, #include, --in. */
private fun startsName(c: Char, next: Char, dashes: Boolean): Boolean {
    if (isNamePart(c)) return true
    val sign = c == '$' || c == '@' || c == '#' || (c == '-' && dashes)
    return sign && (next == '_' || next.isLetter() || (next == '-' && dashes))
}

private fun lineEnd(code: String, from: Int): Int = code.indexOf('\n', from).let { if (it < 0) code.length else it }

/** 42, 1_000, 0xFF, 3.14f, 1e-9, 12px, 1'000. Stops before ".." and ".name". */
private fun numberEnd(code: String, start: Int): Int {
    fun digit(k: Int) = k < code.length && code[k] in '0'..'9'
    val hex = code.startsWith("0x", start, ignoreCase = true)
    var e = start + 1
    while (e < code.length) {
        val c = code[e]
        val part = isNamePart(c) || ((c == '.' || c == '\'') && digit(e + 1)) ||
            ((c == '-' || c == '+') && !hex && code[e - 1] in "eE" && digit(e + 1))
        if (!part) break
        e++
    }
    return e
}

/** Finds where strings end. Remembers a quote that never closes, so the rest of the code is searched for it only once. */
private class QuoteEnds(private val code: String) {
    private val neverCloses = mutableSetOf<Char>()

    /** The end of the string opened by the quote at [open]; one that never closes ends with its line. */
    fun end(open: Int, escapes: Boolean, multiline: Boolean): Int {
        val quote = code[open]
        if (multiline && quote !in neverCloses) {
            val close = find(open + 1, quote.toString(), escapes, multiline = true)
            if (close != null) return close
            neverCloses.add(quote)
        }
        return find(open + 1, quote.toString(), escapes, multiline = false) ?: code.length
    }

    /** The place just after the next [close], the end of the line when not [multiline], or null when the code ends first. */
    fun find(from: Int, close: String, escapes: Boolean, multiline: Boolean): Int? {
        var i = from
        while (i < code.length) {
            when {
                escapes && code[i] == '\\' -> i += 2
                code.startsWith(close, i) -> return i + close.length
                !multiline && code[i] == '\n' -> return i
                else -> i++
            }
        }
        return null
    }
}

private fun diffSpans(code: String): List<CodeSpan> {
    val out = mutableListOf<CodeSpan>()
    var i = 0
    while (i < code.length) {
        val end = lineEnd(code, i)
        val kind = when {
            code[i] == '+' -> CodeKind.Added
            code[i] == '-' -> CodeKind.Removed
            code.startsWith("@@", i) -> CodeKind.Keyword
            else -> null
        }
        if (kind != null) out.add(CodeSpan(i, end, kind))
        i = end + 1
    }
    return out
}

/** HTML and XML: comments, tag names and the quoted values inside tags. */
private fun markupSpans(code: String): List<CodeSpan> {
    val n = code.length
    val out = mutableListOf<CodeSpan>()
    val quotes = QuoteEnds(code)
    var i = 0
    var inTag = false
    fun mark(end: Int, kind: CodeKind) { out.add(CodeSpan(i, end, kind)); i = end }
    while (i < n) {
        val c = code[i]
        val next = if (i + 1 < n) code[i + 1] else ' '
        when {
            code.startsWith("<!--", i) -> {
                val close = code.indexOf("-->", i + 4)
                mark(if (close < 0) n else close + 3, CodeKind.Comment)
            }
            c == '<' && (next.isLetter() || next == '/' || next == '!' || next == '?') -> {
                var e = i + 2
                while (e < n && (isNamePart(code[e]) || code[e] in ":.-")) e++
                mark(e, CodeKind.Keyword)
                inTag = true
            }
            inTag && (c == '"' || c == '\'') -> mark(quotes.end(i, escapes = false, multiline = true), CodeKind.Text)
            else -> {
                if (c == '>') inTag = false
                i++
            }
        }
    }
    return out
}
