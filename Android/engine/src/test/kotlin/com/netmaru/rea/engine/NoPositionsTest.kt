package com.netmaru.rea.engine

import kotlin.test.Test
import kotlin.test.assertEquals

/** Araso's NoPositionsTests: a field that says neither where the caret nor where the marked text is.
 *  Words go in, and nothing is added to the place it doesn't know. */
class NoPositionsTest {
    private class Field : TextClient {
        var inserted = ""
        var caret = TextRange(TextRange.NOT_FOUND, 0)
        override fun setMarkedText(text: String) {}
        override fun setMarkedText(text: String, replacing: TextRange) {}
        override fun insertText(text: String, replacing: TextRange?) { inserted += text }
        override fun selectedRange() = caret
        override fun markedRange() = TextRange(TextRange.NOT_FOUND, 0)
        override fun text(range: TextRange): String? = null
    }

    private val field = Field()
    private val trilingual = HeuristicEngine(korean = KoreanModel(), japanese = JapaneseModel.shared)
    private val session = InputSession(DictionaryEngine(SplittingEngine(trilingual, trilingual.english, japanese = trilingual.segmenter)))

    private fun type(keys: String) {
        for (ch in keys) {
            val key = if (ch.isLetter()) InputSession.Key.Letter(ch) else InputSession.Key.Printable(ch)
            if (!session.handle(key, field)) field.inserted += ch // the app types the key passed on
        }
    }

    @Test
    fun wordsKeepGoingIn() {
        type("hello world dkssud hello ")
        assertEquals("hello world 안녕 hello ", field.inserted)
    }

    @Test
    fun switchKeysAndArrowsAfterAWordChangeNothing() {
        for (key in listOf(InputSession.Key.Cycle, InputSession.Key.Left, InputSession.Key.Right, InputSession.Key.Delete,
                           InputSession.Key.Down)) {
            type("dkssud ")
            val before = field.inserted
            session.handle(key, field)
            assertEquals(before, field.inserted)
        }
    }

    /** The field starts to say where the caret is after the word went in. */
    @Test
    fun aCaretKnownOnlyLater() {
        type("dkssud ")
        field.caret = TextRange(3, 0)
        session.handle(InputSession.Key.Cycle, field)
        type("hello world ")
        assertEquals("안녕 hello world ", field.inserted)
    }
}
