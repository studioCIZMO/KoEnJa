package com.netmaru.rea.engine

import java.io.File
import kotlin.math.ln
import kotlin.math.min

/**
 * Character 3-gram and 4-gram language model plus a word list with how common each word is, from
 * SCOWL (Data/english_words.txt: word<TAB>level, 10 = most common … 60).
 *
 * [raw]: word → level; [spelling]: the words letter trigrams are trained on (null: the list's).
 */
class EnglishModel(raw: Map<String, Int>, spelling: Sequence<String>? = null, extraWords: List<String> = emptyList()) {
    // Symbols: 0 = word boundary, 1...26 = a...z
    private val fourgrams = FloatArray(SYMBOLS * SYMBOLS * SYMBOLS * SYMBOLS)
    private val fourContexts = FloatArray(SYMBOLS * SYMBOLS * SYMBOLS)
    private val trigrams = FloatArray(SYMBOLS * SYMBOLS * SYMBOLS)
    private val contexts = FloatArray(SYMBOLS * SYMBOLS)
    /** The words (lowercase, letters only) and each one's SCOWL level. */
    private val words: WordList
    private val levels: ByteArray
    private val apostropheLevels: Map<String, Int>
    /** The levels a guessed inflection may take from its stem: the list's own, not [commonWords]
     *  (null: [levels]). REA: only the words [commonWords] changed (null inside: not listed). */
    private val stemLevels: Map<String, Int?>?
    private val smoothing = 0.5f

    init {
        val n = SYMBOLS
        fun normalized(raw: Map<String, Int>): Pair<HashMap<String, Int>, HashMap<String, Int>> {
            val levels = HashMap<String, Int>(raw.size * 2)
            val apostrophe = HashMap<String, Int>()
            for ((rawWord, level) in raw) {
                val lower = rawWord.lowercase()
                if ('\'' in lower) {
                    val stripped = lower.filter { it != '\'' }
                    if (stripped.isEmpty() || !stripped.all { it.isAsciiLetter }) continue
                    apostrophe[lower] = min(apostrophe[lower] ?: level, level)
                    val unpunctuatedLevel = if (!lower.endsWith("'s") || lower in contractionPossessives)
                        level else maxOf(level, KNOWN_LEVEL)
                    if (stripped.length > 2 || stripped in shortWords)
                        levels[stripped] = min(levels[stripped] ?: unpunctuatedLevel, unpunctuatedLevel)
                } else {
                    if (lower.isEmpty() || !lower.all { it.isAsciiLetter }) continue
                    if (lower.length > 2 || lower in shortWords) levels[lower] = min(levels[lower] ?: level, level)
                }
            }
            return levels to apostrophe
        }
        val (levels, apostrophes) = normalized(raw)
        // Store original stem levels only where extra words override them.
        val listed = HashMap<String, Int?>()
        val (extras, extraApostrophes) = normalized(extraWords.associate {
            val lower = it.lowercase()
            lower to if (lower in everydayTechWords) COMMON_LEVEL else EXTRA_LEVEL
        })
        for ((word, target) in extras) {
            listed[word] = levels[word]
            levels[word] = min(levels[word] ?: target, target)
        }
        for ((word, target) in extraApostrophes) apostrophes[word] = min(apostrophes[word] ?: target, target)
        apostropheLevels = apostrophes
        stemLevels = if (extraWords.isEmpty()) null else listed
        for (word in spelling ?: levels.keys.asSequence()) {
            if (word.isEmpty() || !word.all { it.isAsciiLetter }) continue
            var a = 0
            var b = 0
            var c = 0
            fun step(d: Int) {
                val bc = b * n + c
                trigrams[bc * n + d] += 1f
                contexts[bc] += 1f
                val abc = a * n * n + bc
                fourgrams[abc * n + d] += 1f
                fourContexts[abc] += 1f
                a = b; b = c; c = d
            }
            for (ch in word) step(ch.lowercaseChar() - 'a' + 1)
            step(0)
        }
        words = WordList(levels.keys)
        this.levels = ByteArray(words.size)
        for ((word, level) in levels) this.levels[words.indexOf(word)] = level.toByte()
    }

    private fun levelOf(word: String) = words.indexOf(word).takeIf { it >= 0 }?.let { levels[it].toInt() }

    /** Laplace-smoothed 3-grams retain the short-token scale; lowercase words of 5+ letters
     *  receive the same bounded 4-gram adjustment as Swift. Logs use Double after Float smoothing. */
    fun averageLogProbability(token: String): Double {
        val n = SYMBOLS
        var a = 0
        var b = 0
        var c = 0
        var letters = 0
        var hasUpper = false
        var total3 = 0.0
        var total4 = 0.0
        fun step(d: Int) {
            val bc = b * n + c
            val p3 = (trigrams[bc * n + d] + smoothing) / (contexts[bc] + smoothing * n.toFloat())
            total3 += ln(p3.toDouble())
            val abc = a * n * n + bc
            val p4 = (fourgrams[abc * n + d] + smoothing) / (fourContexts[abc] + smoothing * n.toFloat())
            total4 += ln(p4.toDouble())
            a = b; b = c; c = d
        }
        for (ch in token) {
            if (ch in 'a'..'z') { letters++; step(ch - 'a' + 1) }
            else if (ch in 'A'..'Z') { hasUpper = true; letters++; step(ch - 'A' + 1) }
        }
        if (letters <= 1) return -10.0
        step(0)
        val avg3 = total3 / (letters + 1)
        if (letters < 5 || hasUpper) return avg3
        val avg4 = total4 / (letters + 1)
        val delta = (0.35 * (avg4 - avg3)).coerceIn(-0.25, 0.25)
        return avg3 + delta
    }

    /** The word's level, also for regular inflections of a listed word (null: not a word). */
    fun level(token: String): Int? {
        val lower = token.lowercase()
        if ('\'' in lower) {
            if (lower.endsWith("'s") && lower !in contractionPossessives) {
                val stem = lower.dropLast(2)
                if (stem.length >= 2 && '\'' !in stem) {
                    val stemLevel = level(stem)
                    val exactLevel = apostropheLevels[lower]
                    if (stemLevel != null && exactLevel != null) return min(stemLevel, exactLevel)
                    if (stemLevel != null) return stemLevel
                }
            }
            apostropheLevels[lower]?.let { return it }
        }
        val w = lower.filter { it != '\'' }
        levelOf(w)?.let { return it }
        var matched = false
        // SCOWL already lists normal inflections: guessed forms use listed stem levels,
        // and yield at KNOWN_LEVEL rather than inheriting an everyday stem's protection.
        fun consider(stem: String) {
            val l = if (stemLevels?.containsKey(stem) == true) stemLevels[stem] else levelOf(stem)
            if (l != null && l < KNOWN_LEVEL) matched = true
        }
        // Only vowel-initial suffixes restore silent e or undo a doubled consonant.
        for (suffix in listOf("es", "ed", "ing", "er", "ers", "est")) {
            if (w.length <= suffix.length + 2 || !w.endsWith(suffix)) continue
            val stem = w.dropLast(suffix.length)
            consider(stem)
            consider(stem + "e")
            if (stem.length >= 2 && stem[stem.length - 2] == stem.last()) consider(stem.dropLast(1))
        }
        for (suffix in listOf("s", "ly")) {
            if (w.length > suffix.length + 2 && w.endsWith(suffix)) consider(w.dropLast(suffix.length))
        }
        for (suffix in listOf("ies", "ied", "ier", "iest", "iers")) {
            if (w.length > suffix.length + 1 && w.endsWith(suffix)) consider(w.dropLast(suffix.length) + "y")
        }
        return if (matched) KNOWN_LEVEL else null
    }

    fun isListedWord(token: String) = level(token) != null

    /** A word people use (SCOWL level ≤ 50, or one of [commonWords]). */
    fun isKnownWord(token: String) = level(token)?.let { it <= KNOWN_LEVEL } ?: false

    /** Everyday English (level ≤ 20): kept English even right after Korean or Japanese. */
    fun isCommonWord(token: String) = level(token)?.let { it <= COMMON_LEVEL } ?: false

    companion object {
        private const val SYMBOLS = 27

        /** Words up to this level count as English words (a score floor, protection from kana). */
        const val KNOWN_LEVEL = 50
        /** Words up to this level are everyday English (you, sense, machine, for, got). */
        const val COMMON_LEVEL = 20
        /** Level given to [commonWords] (tech terms and slang SCOWL lacks): known, not "common". */
        const val EXTRA_LEVEL = 35
        /** Letter trigrams come from this list when it's there (macOS ships it), else from the same
         *  list in the data (english_spelling.txt, web2; Android has none): its 235k words separate
         *  English spelling from Korean keys better than SCOWL's 119k (measured). */
        const val SPELLING_LIST_PATH = "/usr/share/dict/words"

        /** Loading the word list takes a moment; share one instance. */
        val shared: EnglishModel by lazy { load(spellingPath = SPELLING_LIST_PATH) }

        /** Acronyms people write (RNA, GMT, WYSIWYG; SCOWL, english_acronyms.txt), in capitals. */
        val acronyms: Set<String> by lazy { Resources.lines("english_acronyms.txt") { it.toHashSet() } ?: emptySet() }

        /** From english_words.txt; a missing file leaves only [commonWords]. Trigrams are trained
         *  on [spellingPath]'s words when it can be read, otherwise on the list. */
        fun load(spellingPath: String? = null, extraWords: List<String> = commonWords): EnglishModel {
            val levels = HashMap<String, Int>()
            Resources.lines("english_words.txt") { lines ->
                for (line in lines) {
                    val parts = line.split('\t')
                    val level = parts.getOrNull(1)?.toIntOrNull()
                    if (parts.size == 2 && level != null) levels[parts[0]] = level
                }
            }
            // REA: the extra words go in in the constructor, not into a copy of the 119k-word list.
            val build = { lines: Sequence<String> ->
                EnglishModel(levels, lines.filter(String::isNotEmpty).map { it.lowercase() } + extraWords.asSequence(), extraWords)
            }
            val file = spellingPath?.let(::File)?.takeIf { it.canRead() }
            return file?.bufferedReader()?.useLines(build)
                ?: (if (spellingPath == SPELLING_LIST_PATH) Resources.lines("english_spelling.txt", build) else null)
                ?: EnglishModel(levels, extraWords = extraWords)
        }

        private val contractionPossessives = setOf(
            "it's", "let's", "that's", "what's", "who's", "where's", "there's", "here's", "how's", "he's", "she's", "one's",
        )
        val everydayTechWords = words("""
            api apis app apps cli css git github html http https json npm pdf pkg sql ssh url urls usb wifi www xml yaml zsh
        """).toHashSet()

        val shortWords: Set<String> = words("""
            a i ad ah am an as at aw ax be by do eh go ha he hi hm if in is it lo ma me mo my no of oh ok on or ow ox pa
            pc so to tv uh um up us we ya ye yo id ex vs ai ui ux os js ts
        """).toHashSet()

        /** Everyday/technical words SCOWL is missing or ranks rare. */
        val commonWords: List<String> = words("""
            ok okay hi hey yeah yep nope lol omg btw thx thanks pls please email emails app apps api apis url urls
            http https www github git commit push pull merge branch repo json yaml xml html css js ts swift python java
            kotlin rust golang npm yarn pnpm node react vue svelte docker kubernetes ios macos android iphone ipad mac wifi bluetooth usb
            login logout signup username password online offline website blog vlog youtube google slack notion figma
            debug deploy refactor config backend frontend database cache server client async await todo todos ai llm gpt
            claude chatgpt laptop smartphone selfie emoji internet podcast startup dev devs devops ui ux
            cli sdk cpu gpu ram ssd pdf pkg csv sql jwt oauth cors grpc wasm zig bun deno vite linux ubuntu nginx redis
            postgres mysql sqlite aws gcp azure vercel supabase sudo ssh zsh gps aka nasa gdp araso mojo keychain
            wanna gonna gotta kinda sorta outta lemme gimme dunno yeah yup nah ain cuz tho thru hiya kiddo sayin
            goin doin nothin somethin y'all ya yo hey oi aye
            wouldn couldn shouldn didn doesn isn wasn weren hasn haven hadn needn mustn aren mightn
            makeup brooklyn shakespeare einstein techno pesto americano cosmo promo chemo garde
            kanji kana romaji hiragana katakana ramen sushi sensei tofu karaoke origami tsunami
        """)
    }
}

/** Words sorted in one CharArray, for binary search: an IME can't spare a HashSet's ~80 bytes a word. */
internal class WordList(words: Collection<String>) {
    private val chars: CharArray
    private val starts: IntArray

    init {
        val sorted = words.toSortedSet()
        starts = IntArray(sorted.size + 1)
        sorted.forEachIndexed { i, word -> starts[i + 1] = starts[i] + word.length }
        chars = CharArray(starts[sorted.size])
        sorted.forEachIndexed { i, word -> word.toCharArray(chars, starts[i]) }
    }

    val size get() = starts.size - 1

    operator fun contains(word: String) = indexOf(word) >= 0

    /** The word's place in sorted order, -1 if it isn't there. */
    fun indexOf(word: String): Int {
        var lo = 0
        var hi = size - 1
        while (lo <= hi) {
            val mid = (lo + hi) ushr 1
            val start = starts[mid]
            val length = starts[mid + 1] - start
            var order = length - word.length
            for (k in 0 until minOf(length, word.length)) {
                if (chars[start + k] != word[k]) { order = chars[start + k] - word[k]; break }
            }
            when {
                order < 0 -> lo = mid + 1
                order > 0 -> hi = mid - 1
                else -> return mid
            }
        }
        return -1
    }
}

/** Whitespace-separated words of a word-list literal. */
internal fun words(text: String): List<String> = text.split(' ', '\n').filter(String::isNotBlank).map(String::trim)
