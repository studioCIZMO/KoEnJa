package com.netmaru.rea.engine

import java.util.Locale
import kotlin.math.exp
import kotlin.math.max

enum class Language {
    ENGLISH,
    KOREAN,
    /** English word + Korean particle/ending, e.g. `github에` (see [MixedWord]). */
    MIXED,
    /** Romaji typed as Japanese (rendered as hiragana; kanji conversion happens on Space). */
    JAPANESE;

    /** The language a sentence continues in after this word. */
    val sentenceLanguage: Language
        get() = when (this) {
            ENGLISH -> ENGLISH
            KOREAN, MIXED -> KOREAN
            JAPANESE -> JAPANESE
        }

    /** What Esc switches to: english → mixed (when the keys split) → korean →
     *  japanese (when enabled) → english. Readings that can't exist for these keys
     *  are skipped (no Korean for "ra-men"), and so are garbled ones (dkssud as
     *  Japanese: dkっすd; loose consonants and ㅜ/ㅠ such as ㅁㅊ or ㅜㅜ aren't garbled) as long as a clean alternative exists — a typo can still
     *  be forced into its language when nothing reads cleanly. [splits]: whether the engine
     *  splits the keys (x에, hello월드 as well as github에); left out, the particle split decides.
     *  With [korean] off neither Korean nor a split. */
    fun next(keys: String, japanese: Boolean = false, splits: Boolean? = null, korean: Boolean = true): Language {
        val order = if (japanese && RomajiComposer.isArrowAlone(keys)) listOf(JAPANESE, KOREAN, ENGLISH, MIXED)
            else listOf(ENGLISH, MIXED, KOREAN, JAPANESE)
        val available = order.filter {
            when (it) {
                ENGLISH -> true
                MIXED -> korean && (splits ?: (MixedWord.split(keys) != null))
                KOREAN -> korean && HangulComposer.composeEachRun(keys) != null
                JAPANESE -> japanese
            }
        }
        val clean = available.filter {
            when (it) {
                ENGLISH, MIXED -> true
                KOREAN -> HangulComposer.composeEachRun(keys)?.all { it.strayJamo.isEmpty() || it.isJamoAbbreviation } == true
                JAPANESE -> RomajiComposer.compose(keys).strayLetters == 0
            }
        }
        val cycle = if (clean.size >= 2) available.filter { it in clean || it == this } else available
        val index = cycle.indexOf(this)
        if (index < 0) return cycle.firstOrNull() ?: ENGLISH
        return cycle[(index + 1) % cycle.size]
    }
}

/** What the engine knows besides the token itself. */
data class DecisionContext(
    /** Language of the previously committed word, if it is recent enough to matter. */
    val previousLanguage: Language? = null,
    /** The token is still being typed (used for the live preview). */
    val partial: Boolean = false,
    /** The language the user corrected these keys to once (a weak dictionary entry). */
    val nudge: Language? = null,
    /** The app typed into, for the user's dictionary entries limited to apps. */
    val app: String? = null,
    /** Surrounding sentence language when the preceding word is an embedded foreign word. */
    val earlierLanguage: Language? = null,
    /** Korean is a reading here: false with it off ([InputSession.koreanEnabled]). */
    val korean: Boolean = true,
)

data class Decision(
    val language: Language,
    /** 0.5 = coin flip, 1.0 = certain. */
    val confidence: Double,
    /** What should be committed for this decision. */
    val output: String,
    /** Human-readable reasoning, for debugging. */
    val explanation: String,
    /** The second most likely language, when the engine compared several. */
    val runnerUp: Language? = null,
)

/** A local decider that maps raw QWERTY keystrokes of one word to a language. */
interface DecisionEngine {
    fun decide(keys: String, context: DecisionContext): Decision

    /** Renders [keys] in a given language regardless of what the engine would pick. */
    fun render(keys: String, language: Language): String = when (language) {
        Language.ENGLISH -> keys
        Language.KOREAN -> HangulComposer.compose(keys)?.text ?: HangulComposer.composeRuns(keys)
        Language.MIXED -> {
            // The engine's own split (hello월드, github에); the particle split for engines without one.
            val decision = decide(keys, DecisionContext())
            if (decision.language == Language.MIXED) decision.output else MixedWord.split(keys)?.text ?: keys
        }
        Language.JAPANESE -> RomajiComposer.compose(keys).text
    }
}

/**
 * Scores the same keystrokes as English (character trigrams + word list), Korean
 * (2-set syllables) and, when enabled, Japanese (romaji → kana trigrams), each as
 * average log-probability per keystroke, nudges the previous word's language, and
 * picks the best. Confidence comes from the gap to the runner-up.
 */
class HeuristicEngine(
    val english: EnglishModel = EnglishModel.shared,
    val korean: KoreanModel = KoreanModel(),
    /** Null when Japanese is off or its model isn't available. */
    val japanese: JapaneseModel? = null,
) : DecisionEngine {
    /** Added to the previous word's language score: people mostly stay in one language. */
    var contextBias = 0.8
    /** Bias after Japanese text. Raising it to 1.2 recovered 1 of 2,590 held-out phrases
     *  but tripled common English words turning into kana right after Japanese (0.5% → 1.6%). */
    var japaneseContextBias = 0.8
    /** Shifts Japanese scores to the English/Korean scale (kana trigrams over ~80 symbols
     *  per ~2 keys read differently from letter trigrams). Tuned on held-out data so that
     *  English words almost never turn into kana. */
    var japaneseOffset = 0.5
    /** Shifts Korean scores (used when the syllable model changes scale). */
    var koreanOffset = 0.0
    /** Taken off the dictionary floor for rarer English words (SCOWL levels 40–50: dork,
     *  ahem), so a common Korean word with the same keys (애가, 모든) wins the tie. */
    var rareWordFloorPenalty = 0.3
    /** The previous word's pull is scaled by this when the keys are a known word of another
     *  language and not of the previous one (내가 after English, `for` after Korean): that's
     *  someone switching language, not a stray reading. */
    var switchBiasFactor = 0.25
    /** Score floors for a Korean word seen in real text (two or more syllables, one), the
     *  counterpart of the English dictionary floor: 내가, 무슨 stay Korean after English.
     *  A word only in the wider vocabulary (닥터, 했죠: too rare for Tatoeba's sentences), or a
     *  noun the lists have only with a particle (혜택), gets the long floor too, unless the keys
     *  are an English word: that list comes from subtitles, and work (재가) or ahem (모드) must
     *  stay English. */
    var koreanKnownFloorLong = -1.4
    var koreanKnownFloorShort = -2.0
    /** Japanese vocabulary floors, applied in Japanese context on the post-offset scale. */
    var japaneseKnownFloorLong = -1.4
    var japaneseKnownFloorShort = -2.0
    /** A sufficiently long, likely kana phrase can switch away from an English sentence. */
    var japanesePhraseKana = 4
    var japanesePhraseScore = -3.0
    /** How far Japanese must lead before a known English word is turned into kana
     *  outside Japanese text. */
    var englishWordProtection = 1.0
    /** Added to the language the user corrected the keys to once ([DecisionContext.nudge]):
     *  as much as the previous word's pull, so a close call turns and a clear one doesn't. */
    var correctionBias = 0.8

    val segmenter: JapaneseSegmenter? = japanese?.let { JapaneseSegmenter(english, it) }

    override fun decide(keys: String, context: DecisionContext): Decision {
        if (keys.isNotEmpty() && keys.all { it.isDigit() }) return Decision(Language.ENGLISH, 0.99, keys, "a number")
        if (DubeolsikLayout.hasEnglishOnlyCapital(keys)) {
            return Decision(Language.ENGLISH, 0.99, keys, "uppercase outside QWERTOP")
        }
        if (!context.partial && DubeolsikLayout.hasHeldOverCapital(keys) &&
            HangulComposer.compose(keys)?.endsWithPendingConsonant == true) {
            return Decision(Language.ENGLISH, 0.99, keys, "held Shift over a stray consonant")
        }
        if (japanese != null && RomajiComposer.isArrowAlone(keys)) {
            return Decision(Language.JAPANESE, 0.99, RomajiComposer.compose(keys).text, "a z arrow",
                            if (context.korean) Language.KOREAN else Language.ENGLISH)
        }

        var e = english.averageLogProbability(keys.filter { it.isLetter() })
        // A Korean shift key inside a word (wOrk → 쟤가) isn't an English capitalization.
        val known = english.isKnownWord(keys) && !keys.drop(1).any { it.isUpperCase() && DubeolsikLayout.isKoreanShiftKey(it) }
        val rareEnglish = known && (english.level(keys) ?: 0) > EnglishModel.EXTRA_LEVEL
        if (known) {
            var floor = if (keys.length >= 4) -1.4 else if (keys.length == 3) -2.0 else -2.6
            if (keys.length == 2 && (english.level(keys) ?: 99) <= 10) floor = koreanKnownFloorShort + 0.1
            if (rareEnglish) floor -= rareWordFloorPenalty
            e = max(e, floor)
        }
        if (!known && keys.any { !it.isLetter() }) e -= 3

        val inKoreanContext = context.previousLanguage?.sentenceLanguage == Language.KOREAN ||
            context.earlierLanguage?.sentenceLanguage == Language.KOREAN || context.nudge == Language.KOREAN
        var k = if (context.korean) korean.score(keys, context.partial) else null
        val shiftedSingleSyllable = !known && keys.length >= 3 && e < -2.8 &&
            keys.firstOrNull()?.let { it.isUpperCase() && DubeolsikLayout.isKoreanShiftKey(it) } == true &&
            keys.drop(1).all { it.isLowerCase() } && k?.let {
                it.composition.strayJamo.isEmpty() && it.composition.syllables.size == 1 &&
                    korean.knowsSyllable(it.composition.syllables[0])
            } == true
        val knownKorean = k?.let {
            val text = it.composition.text
            if (it.composition.strayJamo.isNotEmpty()) false
            else if (korean.isKnownWord(text) || shiftedSingleSyllable) true
            else if (it.composition.syllables.size == 1 && korean.isOneSyllableNoun(text) &&
                (inKoreanContext || (!known && keys.length >= 3))) true
            else !known && (korean.isVocabularyWord(text) || korean.isKnownStem(text))
        } ?: false
        val onlyRareKorean = !knownKorean && !known && k?.let {
            it.composition.strayJamo.isEmpty() && korean.isRareVocabularyWord(it.composition.text)
        } == true
        // The/To keep their capitalized English floor; Eh also spells the known Korean 또.
        if (known && keys.firstOrNull()?.isUpperCase() == true && keys.drop(1).all { it.isLowerCase() } && !knownKorean) {
            e = max(e, -1.4)
        }
        val vocabAgainstRareEnglish = !knownKorean && k?.let {
            val text = it.composition.text
            if (it.composition.strayJamo.isNotEmpty()) false
            else if (korean.isVocabularyWord(text)) {
                rareEnglish || (inKoreanContext && known && (english.level(keys) ?: 0) >= EnglishModel.EXTRA_LEVEL &&
                    korean.vocabularyCount(text) >= 50)
            } else inKoreanContext && rareEnglish && it.composition.syllables.size >= 2 && korean.hasAttestedBigram(text)
        } == true
        k = k?.let { score ->
            val floor = when {
                knownKorean -> if (score.composition.syllables.size >= 2) koreanKnownFloorLong
                    else if (!known && keys.length >= 3) -1.65 else koreanKnownFloorShort
                onlyRareKorean -> -2.2
                vocabAgainstRareEnglish -> (if (score.composition.syllables.size >= 2) koreanKnownFloorLong else koreanKnownFloorShort) -
                    (if (rareEnglish) rareWordFloorPenalty + 0.1 else 0.1)
                else -> Double.NEGATIVE_INFINITY
            }
            KoreanModel.Score(max(score.averageLogProbability, floor), score.composition)
        }

        val inJapaneseContext = context.previousLanguage?.sentenceLanguage == Language.JAPANESE ||
            context.earlierLanguage?.sentenceLanguage == Language.JAPANESE || context.nudge == Language.JAPANESE
        val chat = k?.composition?.isChat == true
        val romajiLower = keys.lowercase(Locale.ROOT)
        val skipJapanese = (!context.partial && keys.length == 1) ||
            (!inJapaneseContext && (romajiLower == "yi" || romajiLower == "wu" || isAllSameLetter(keys)))
        val j: JapaneseModel.Score? = if (japanese != null && !skipJapanese && !keys.any { it.isUpperCase() } && JapaneseModel.canScoreKeys(keys)) {
            if (context.partial && !known && !chat) {
                val partialComposition = RomajiComposer.compose(keys, partial = true)
                if (partialComposition.isOnlySokuon) japanese.score(keys, partial = false)
                else japanese.score(partialComposition, keys.length, partial = true)
            } else {
                japanese.score(keys, partial = false)?.takeUnless { it.composition.isOnlySokuon }
            }
        } else null
        // A segmented Japanese reading must contain 3+ kana; githubで belongs to the splitter.
        var segmented = if (j != null && j.composition.strayLetters > 0) {
            segmenter?.scoredSegments(keys)?.takeIf { segmentedKanaCount(it.segments) >= 3 }
        } else null
        if (j == null && keys.any { it.isUpperCase() }) {
            segmenter?.scoredSegments(keys)?.let { s ->
                if (s.segments.all { it !is JapaneseSegmenter.Segment.Japanese || !it.keys.any(Char::isUpperCase) }) segmented = s
            }
        }
        val japaneseScore = j?.let { max(it.averageLogProbability, segmented?.let { s -> s.score / keys.length } ?: Double.NEGATIVE_INFINITY) }
            ?: segmented?.let { it.score / keys.length }
        val knownJapaneseWord = if (inJapaneseContext && j != null && japanese != null && keys.length >= 3 && j.composition.strayLetters == 0) {
            val finished = if (context.partial && j.composition.pending.isNotEmpty()) RomajiComposer.compose(keys) else j.composition
            if (finished.isClean) {
                val level = if (known) english.level(keys) ?: 0 else Int.MAX_VALUE
                when {
                    level > EnglishModel.EXTRA_LEVEL -> japanese.isKnownWord(finished.text)
                    level > 10 -> japanese.isCommonWord(finished.text)
                    else -> false
                }
            } else false
        } else false

        val languages = ArrayList<Language>(3)
        val values = ArrayList<Double>(3)
        languages.add(Language.ENGLISH); values.add(e)
        if (k != null) { languages.add(Language.KOREAN); values.add(k.averageLogProbability + koreanOffset) }
        if (japaneseScore != null) {
            var ja = japaneseScore + japaneseOffset
            if (knownJapaneseWord) ja = max(ja, if (keys.length >= 4) japaneseKnownFloorLong else japaneseKnownFloorShort)
            languages.add(Language.JAPANESE); values.add(ja)
        }
        val previous = context.previousLanguage?.sentenceLanguage
        val i = languages.indexOf(previous)
        if (previous != null && i >= 0) {
            var bias = if (previous == Language.JAPANESE) japaneseContextBias else contextBias
            val knownEnglish = known && ((!knownKorean && !vocabAgainstRareEnglish && !knownJapaneseWord) || !rareEnglish)
            val knownJapanese = if (knownJapaneseWord) true else if (!known && j != null && j.composition.strayLetters == 0) {
                val finished = if (context.partial) japanese?.score(keys, partial = false) else j
                finished?.let {
                    if (!it.composition.isClean) false
                    else if (it.composition.kanaCount >= japanesePhraseKana &&
                        it.averageLogProbability >= (if (keys.length >= 6) -3.85 else japanesePhraseScore)) true
                    else if (keys.length >= 6 && it.composition.kanaCount == 3) {
                        it.averageLogProbability >= -2.15 || (it.averageLogProbability >= -2.75 && isJapaneseClause(it.composition.text))
                    } else false
                } ?: false
            } else false
            val knownIn = mapOf(Language.ENGLISH to knownEnglish, Language.KOREAN to knownKorean, Language.JAPANESE to knownJapanese)
            if (knownIn[previous] == false && knownIn.any { it.key != previous && it.value }) bias *= switchBiasFactor
            val earlier = context.earlierLanguage?.sentenceLanguage
            val earlierIndex = languages.indexOf(earlier)
            if (earlier != null && earlier != previous && earlierIndex >= 0) {
                var earlierBias = (if (earlier == Language.JAPANESE) japaneseContextBias else contextBias) * 0.5
                if (knownIn[earlier] == false && knownIn.any { it.key != earlier && it.value }) earlierBias *= switchBiasFactor
                values[i] += bias * 0.25
                values[earlierIndex] += earlierBias
            } else values[i] += bias
        }
        val nudge = context.nudge
        if (nudge != null && nudge != Language.MIXED) languages.indexOf(nudge).takeIf { it >= 0 }?.let { values[it] += correctionBias }
        val scores = languages.indices.map { languages[it] to values[it] }.sortedByDescending { it.second }.toMutableList()

        val coreEnglishInJapanese = inJapaneseContext && known && (english.level(keys) ?: 99) <= 10 && k?.composition?.strayJamo?.isEmpty() != true
        val shortRomajiInOtherLanguage: Double? = run {
            if (inJapaneseContext || previous == null || previous == Language.JAPANESE || j == null) return@run null
            val finished = if (context.partial && j.composition.pending.isNotEmpty()) RomajiComposer.compose(keys) else j.composition
            if (!finished.isClean || finished.kanaCount > 3) return@run null
            if (japanese?.isCommonWord(finished.text) == true) return@run null
            if (keys.length >= 6 && finished.kanaCount == 3) {
                val raw = (if (context.partial) japanese?.score(keys, partial = false) else j)?.averageLogProbability ?: Double.NEGATIVE_INFINITY
                if (raw >= -2.15 || isJapaneseClause(finished.text)) return@run null
            }
            if (previous == Language.ENGLISH) 1.0 else 0.25
        }
        val englishIndex = scores.indexOfFirst { it.first == Language.ENGLISH }
        if (scores[0].first == Language.JAPANESE && englishIndex >= 0) {
            val gap = scores[0].second - scores[englishIndex].second
            if ((coreEnglishInJapanese && gap < 0.6) || (known && !inJapaneseContext && gap < englishWordProtection) ||
                (shortRomajiInOtherLanguage != null && gap < shortRomajiInOtherLanguage)) {
                scores[0] = scores[englishIndex].also { scores[englishIndex] = scores[0] }
            }
        }

        val (language, best) = scores[0]
        val runnerUp = scores.getOrNull(1)
        val margin = best - (runnerUp?.second ?: (best - 5))
        val confidence = 1 / (1 + exp(-margin * 2))
        val output = when (language) {
            Language.KOREAN -> k?.composition?.text ?: keys
            Language.JAPANESE -> segmented?.let { JapaneseSegmenter.text(it.segments) } ?: j?.composition?.text ?: keys
            else -> keys
        }
        val detail = scores.joinToString(" ") { String.format(Locale.ROOT, "%s=%.2f", it.first.raw.take(2), it.second) }
        return Decision(language, confidence, output,
                        detail + (if (known) " (dict)" else "") + String.format(Locale.ROOT, " margin=%+.2f", margin),
                        runnerUp?.first)
    }

    private fun isAllSameLetter(keys: String): Boolean = keys.length >= 3 &&
        keys.lowercase(Locale.ROOT).let { lower -> lower.all { it == lower[0] } }

    private fun segmentedKanaCount(segments: List<JapaneseSegmenter.Segment>): Int =
        segments.sumOf { if (it is JapaneseSegmenter.Segment.Japanese) it.kana.length else 0 }

    private fun isJapaneseClause(kana: String): Boolean =
        kana.endsWith("て") || kana.endsWith("で") || kana.endsWith("ば") || kana.startsWith("で")
}

/** Swift's raw value: the name used in explanations and the learning file. */
val Language.raw get() = name.lowercase()
