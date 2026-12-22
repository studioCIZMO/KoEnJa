package com.netmaru.rea.engine

/** One conversion candidate for (a prefix of) the hiragana being converted (JapaneseConverter.swift). */
data class ConversionCandidate(
    val text: String,
    /** How many kana from the start this candidate covers; less than all converts the first clause. */
    val kanaCount: Int,
    /** A completion of the reading rather than a conversion of it: listed, never shown live. */
    val isPrediction: Boolean = false,
) {
    /** A phrase of the user's text replacements: never learned ([InputSession.learnConversion]). Not compared. */
    var isReplacement = false
}

/** Kana → kanji conversion: the :japanese module's dictionary converter on Android, fakes in tests. */
interface JapaneseConverter {
    fun candidates(kana: String): List<ConversionCandidate>
    /** The user committed [candidate]: rank it higher next time. */
    fun learn(candidate: ConversionCandidate, kana: String)
    /** Persist anything learned. */
    fun save()
    /** Candidates for all of [kana] that [candidates] leaves out, in the engine's order: the
     *  candidate window lists them after it, as macOS's Japanese input lists every homophone. */
    fun moreCandidates(kana: String): List<ConversionCandidate> = emptyList()
}
