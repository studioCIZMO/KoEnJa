package com.netmaru.rea

import com.netmaru.rea.engine.HangulComposer
import com.netmaru.rea.engine.Language
import com.netmaru.rea.engine.RomajiComposer
import java.util.Locale

/** How many words the keyboard has typed, by language: numbers only, never the words. Kept in
 *  [Prefs.local], so neither a settings file nor the phone's backup carries them. */
object WordCount {
    /** The counters, in the order the home screen shows them. */
    val LANGUAGES = listOf(Language.KOREAN, Language.JAPANESE, Language.ENGLISH)

    /** The counter a word of [language] adds to; English with a Korean particle (github에) is Korean. */
    fun key(language: Language) = when (language) {
        Language.KOREAN, Language.MIXED -> "wordsKorean"
        Language.JAPANESE -> "wordsJapanese"
        Language.ENGLISH -> "wordsEnglish"
    }

    /** 24,318 */
    fun full(n: Int): String = String.format(Locale.US, "%,d", n)

    /** 999, 15.2K, 3.1M: for the small per-language boxes. */
    fun short(n: Int): String = when {
        n < 1_000 -> n.toString()
        n < 999_950 -> String.format(Locale.US, "%.1fK", n / 1_000.0)
        else -> String.format(Locale.US, "%.1fM", n / 1_000_000.0)
    }
}

/** A word typed into the app's "add a word" box, as the dictionary keeps it: the keys that type
 *  it, and its language. */
object WordEntry {
    /** The longest word added, in keys. */
    const val LONGEST = 40

    // The 2-set keys of each initial, vowel and final, in Unicode's order.
    private val INITIAL = "r R s e E f a q Q t T d w W c z x v g".split(' ')
    private val VOWEL = "k o i O j p u P h hk ho hl y n nj np nl b m ml l".split(' ')
    private val FINAL = listOf("") + "r R rt s sw sg e f fr fa fq ft fx fv fg a q qt t T d w c z x v g".split(' ')
    /** ㄱ…ㅎ as typed alone (U+3131…U+314E); the vowels after them are [VOWEL]. */
    private val CONSONANT = "r R rt s sw sg e E f fr fa fq ft fx fv fg a q Q qt t T d w W c z x v g".split(' ')

    /** The 2-set keys that type [text], if it is all Hangul. */
    fun hangulKeys(text: String): String? {
        val keys = StringBuilder()
        for (ch in text) {
            val s = ch.code - 0xAC00
            when {
                s in 0 until 19 * 21 * 28 -> keys.append(INITIAL[s / (21 * 28)]).append(VOWEL[s / 28 % 21]).append(FINAL[s % 28])
                ch.code in 0x3131..0x314E -> keys.append(CONSONANT[ch.code - 0x3131])
                ch.code in 0x314F..0x3163 -> keys.append(VOWEL[ch.code - 0x314F])
                else -> return null
            }
        }
        return keys.toString().takeIf { it.isNotEmpty() && HangulComposer.compose(it)?.text == text }
    }

    /** Hangul is Korean by its 2-set keys, hiragana Japanese by its romaji (katakana has no entry: one reads as hiragana), letters English in lowercase;
     *  with [japanese] chosen, letters are romaji instead and must read as kana (shinjuku).
     *  Null: not a word the dictionary can keep (spaces, digits, kanji, too long). */
    fun derive(input: String, japanese: Boolean = false): Pair<String, Language>? {
        val word = input.trim()
        if (word.isEmpty()) return null
        val entry = when {
            word.all { it in 'a'..'z' || it in 'A'..'Z' || japanese && it == '-' } -> {
                val keys = word.lowercase(Locale.ROOT)
                if (!japanese) keys to Language.ENGLISH
                else if (RomajiComposer.compose(keys).isClean) keys to Language.JAPANESE else null
            }
            word.all(RomajiComposer::isKana) -> RomajiComposer.romaji(word)
                ?.takeIf { RomajiComposer.compose(it).let { c -> c.isClean && c.text == word } }?.let { it to Language.JAPANESE }
            else -> hangulKeys(word)?.let { it to Language.KOREAN }
        }
        return entry?.takeIf { it.first.length <= LONGEST }
    }
}
