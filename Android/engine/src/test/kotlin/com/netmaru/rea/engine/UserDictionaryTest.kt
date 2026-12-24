package com.netmaru.rea.engine

import java.time.LocalDate
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Araso 0.3.1's UserDictionaryTests and InputSessionTests on a remembered word switched away from. */
class UserDictionaryTest {
    private val day = LocalDate.of(2026, 10, 26)

    /** A remembered word switched once to another reading keeps its memory and notes the switch;
     *  the same switch again moves the memory, and typing the word as remembered drops the note. */
    @Test
    fun rememberedWordMovesOnTheSecondSwitch() {
        val dictionary = UserDictionary()
        fun entry() = dictionary.entries.single { it.keys == "tori" }
        dictionary.learn("tori", Language.ENGLISH, Language.JAPANESE, day)
        dictionary.learn("tori", Language.ENGLISH, Language.JAPANESE, day)
        assertFalse(dictionary.learn("tori", Language.KOREAN, Language.ENGLISH, day))
        assertEquals(Language.ENGLISH, entry().language)
        assertEquals(Language.KOREAN, entry().next)
        assertTrue(dictionary.used("tori", Language.ENGLISH, day))
        assertNull(entry().next)
        dictionary.learn("tori", Language.KOREAN, Language.ENGLISH, day)
        assertTrue(dictionary.learn("tori", Language.KOREAN, Language.ENGLISH, day))
        assertEquals(Language.KOREAN, entry().language)
        assertEquals(UserDictionary.Strength.SURE, entry().strength)
        assertNull(entry().next)
    }

    /** Switching a remembered word back to Araso's own reading forgets it in one go. */
    @Test
    fun backToTheOwnReadingForgetsTheWord() {
        val field = GoldenTest.Field()
        val trilingual = HeuristicEngine(korean = KoreanModel(), japanese = JapaneseModel.shared)
        val session = InputSession(DictionaryEngine(SplittingEngine(trilingual, trilingual.english, japanese = trilingual.segmenter)))
        fun type(keys: String) {
            for (ch in keys) {
                val key = if (ch == '※') InputSession.Key.Cycle else if (ch.isLetter()) InputSession.Key.Letter(ch) else InputSession.Key.Printable(ch)
                if (!session.handle(key, field)) field.insertText(ch.toString(), null)
            }
        }
        type("rjtm ")
        val own = field.text.dropLast(1)
        type("※rjtm ※x rjtm ") // corrected twice: remembered, goes in as the correction
        assertFalse(field.text.endsWith(" $own "))
        type("※")
        assertTrue(field.text.endsWith(" $own "))
        type("a rjtm ")
        assertTrue(field.text.endsWith(" $own "), field.text)
    }

    /** Learning off (a password field): a correction teaches nothing; on again, it does. */
    @Test
    fun learningOffTeachesNothing() {
        val trilingual = HeuristicEngine(korean = KoreanModel(), japanese = JapaneseModel.shared)
        val engine = DictionaryEngine(SplittingEngine(trilingual, trilingual.english, japanese = trilingual.segmenter))
        engine.learning = false
        engine.learn("dkssud", Language.ENGLISH, Language.KOREAN)
        engine.learn("dkssud", Language.ENGLISH, Language.KOREAN)
        assertNull(engine.learned["dkssud"])
        engine.learning = true
        engine.learn("dkssud", Language.ENGLISH, Language.KOREAN)
        engine.learn("dkssud", Language.ENGLISH, Language.KOREAN)
        assertEquals(Language.ENGLISH, engine.learned["dkssud"])
    }

    /** Learning off (a password field): a word typed again changes nothing, in memory or on disk. */
    @Test
    fun learningOffKeepsUsageDates() {
        val trilingual = HeuristicEngine(korean = KoreanModel(), japanese = JapaneseModel.shared)
        val base = SplittingEngine(trilingual, trilingual.english, japanese = trilingual.segmenter)
        val file = kotlin.io.path.createTempDirectory("koenja-dict").resolve("dictionary.tsv").toFile()
        DictionaryEngine(base, storeFile = file, today = { day }).learn("so", Language.KOREAN, Language.ENGLISH)
        val saved = file.readText()
        val engine = DictionaryEngine(base, storeFile = file, today = { day.plusDays(1) })
        val before = engine.entry("so")
        engine.learning = false
        engine.used("so", Language.KOREAN)
        assertEquals(saved, file.readText())
        assertEquals(before, engine.entry("so"))
        engine.learning = true
        engine.used("so", Language.KOREAN)
        assertTrue(file.readText() != saved)
    }

    private fun engine(file: java.io.File?): DictionaryEngine {
        val trilingual = HeuristicEngine(korean = KoreanModel(), japanese = JapaneseModel.shared)
        return DictionaryEngine(SplittingEngine(trilingual, trilingual.english, japanese = trilingual.segmenter), storeFile = file, today = { day })
    }

    /** A word added by hand decides its keys, replaces a learned one, and goes when removed. */
    @Test
    fun addAndRemove() {
        val engine = engine(null)
        engine.learn("tori", Language.ENGLISH, Language.JAPANESE)
        engine.add("tori", Language.JAPANESE)
        engine.add("cizmo", Language.ENGLISH)
        engine.add("", Language.ENGLISH)
        assertEquals(listOf("tori", "cizmo"), engine.dictionary.map { it.keys })
        assertTrue(engine.dictionary.all { it.source == UserDictionary.Source.USER && it.wins })
        assertEquals("とり", engine.decide("tori", DecisionContext()).output)
        assertEquals("added", engine.decide("cizmo", DecisionContext()).explanation)
        engine.learn("cizmo", Language.KOREAN, Language.ENGLISH) // corrections don't change a word added by hand
        assertEquals(Language.ENGLISH, engine.learned["cizmo"])
        engine.remove(listOf("tori", "nothing"))
        assertEquals(listOf("cizmo"), engine.dictionary.map { it.keys })
        assertEquals("시즈모", UserDictionary.reading("tlwmah", Language.KOREAN))
        assertEquals("こんにちは", UserDictionary.reading("konnnichiha", Language.JAPANESE))
    }

    /** The app edits the file while the keyboard's engine is over it: the keyboard reads the edit
     *  when it next comes up, and what it learns afterwards (or before looking) keeps the edit. */
    @Test
    fun editsElsewhereAreReadAndKept() {
        val file = kotlin.io.path.createTempDirectory("koenja-dict").resolve("learning.txt").toFile()
        val keyboard = engine(file)
        keyboard.learn("so", Language.KOREAN, Language.ENGLISH)
        keyboard.learn("so", Language.KOREAN, Language.ENGLISH)
        DictionaryEngine.edit(file, day) { it.add("cizmo", Language.ENGLISH); it.remove(listOf("so")) }
        assertEquals(listOf("cizmo"), DictionaryEngine.entries(file, day).map { it.keys })
        assertEquals(Language.KOREAN, keyboard.learned["so"]) // not looked yet
        // a correction before the keyboard came up again: written over the app's edit, not instead of it
        keyboard.learn("tori", Language.ENGLISH, Language.JAPANESE)
        assertEquals(listOf("cizmo", "tori"), DictionaryEngine.entries(file, day).map { it.keys })
        assertNull(keyboard.learned["so"])
        assertEquals("added", keyboard.decide("cizmo", DecisionContext()).explanation)
        // and the other way: a second engine's change reaches this one at reloadIfChanged
        engine(file).add("orca", Language.ENGLISH)
        assertNull(keyboard.entry("orca"))
        keyboard.reloadIfChanged()
        assertEquals(UserDictionary.Source.USER, keyboard.entry("orca")?.source)
        val saved = file.readText()
        DictionaryEngine.edit(file, day) { it.remove(listOf("nothing")) } // nothing changed: nothing written
        assertEquals(saved, file.readText())
    }

    /** The keyboard's word counts: each word's language once as it ends, none inside a URL. */
    @Test
    fun wordEndsAreTold() {
        val field = GoldenTest.Field()
        val session = InputSession(engine(null))
        val ended = mutableListOf<Language>()
        session.onWordEnd = { ended += it }
        for (ch in "dkssud hello konnnichiha") {
            val key = if (ch.isLetter()) InputSession.Key.Letter(ch) else InputSession.Key.Printable(ch)
            if (!session.handle(key, field)) field.insertText(ch.toString(), null)
        }
        assertEquals(listOf(Language.KOREAN, Language.ENGLISH), ended)
        session.commit(field)
        assertEquals(listOf(Language.KOREAN, Language.ENGLISH, Language.JAPANESE), ended)
        session.commit(field) // nothing being typed: nothing ends
        assertEquals(3, ended.size)
    }
}
