package com.netmaru.rea.engine

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

/** Araso's KoreanOffTests that apply to the port: Korean off ([InputSession.koreanEnabled]). Not
 *  here: the settings file, per-app Korean, 3-set, typo guesses (none of them ported). */
class KoreanOffTest {
    private val korean = KoreanModel()

    /** With Japanese off the engine has no Japanese model, as [Engines.makeSession] builds it. */
    private fun engine(japanese: Boolean = true, file: File? = null): DictionaryEngine {
        val heuristic = HeuristicEngine(korean = korean, japanese = if (japanese) JapaneseModel.shared else null)
        return DictionaryEngine(SplittingEngine(heuristic, heuristic.english, korean, heuristic.segmenter), heuristic.english, korean,
                                japaneseParticles = japanese, storeFile = file)
    }

    private fun session(korean: Boolean = false, japanese: Boolean = true, engine: DictionaryEngine = engine(japanese),
                        converter: JapaneseConverter? = null) =
        InputSession(engine, converter, japaneseEnabled = japanese, koreanEnabled = korean)

    private fun typed(keys: String, session: InputSession, field: GoldenTest.Field = GoldenTest.Field()): String {
        for (ch in keys) {
            val key = if (ch.isLetter()) InputSession.Key.Letter(ch) else InputSession.Key.Printable(ch)
            if (!session.handle(key, field)) field.insertText(ch.toString(), null)
        }
        return field.text
    }

    private fun hasHangul(text: String) = text.any { it in '가'..'힣' || it in 'ㄱ'..'ㆎ' }

    private fun dictionary(lines: String) =
        kotlin.io.path.createTempDirectory("koenja-kooff").resolve("dictionary.tsv").toFile().apply { writeText(lines) }

    /** Korean words, particles, a letter + particle, English + Korean, a word with digits, and
     *  Japanese with Korean after it: no Hangul while typing, at Space or through the switch key. */
    @Test
    fun nothingReadsAsKorean() {
        for (keys in listOf("dkssud", "gksrmf", "githubdp", "xdp", "hellodnjfem", "mp3fmf", "dhqtus1", "rirekifmf",
                            "kyouhaehtlfkr", "dhsmfdmsgoogle", "rr")) for (japanese in listOf(true, false)) {
            val s = session(japanese = japanese)
            val field = GoldenTest.Field()
            for (ch in keys) assertFalse(hasHangul(typed(ch.toString(), s, field)), field.text)
            repeat(4) {
                s.handle(InputSession.Key.Cycle, field)
                assertFalse(hasHangul(field.text), field.text)
            }
            // A session of its own: the one above still has the word, in the reading the switch key gave it.
            val ended = session(japanese = japanese)
            val again = GoldenTest.Field()
            assertFalse(hasHangul(typed("$keys ", ended, again)), again.text)
            repeat(4) {
                ended.handle(InputSession.Key.Cycle, again)
                assertFalse(hasHangul(again.text), again.text)
            }
        }
    }

    @Test
    fun englishAndJapaneseGoOn() {
        val s = session()
        assertEquals("hello ", typed("hello ", s))
        assertEquals("githubで ", typed("githubde ", s))
        assertEquals("きょうは", typed("kyouha", s))
    }

    /** Kanji conversion, then the switch key and Esc: kana, letters and kanji only. */
    @Test
    fun conversionOffersNoKorean() {
        for (key in listOf(InputSession.Key.Cycle, InputSession.Key.Escape)) {
            val s = session(converter = JapaneseSessionTest.FakeConverter())
            val field = GoldenTest.Field()
            typed("kyouha ", s, field)
            assertNotNull(s.conversion)
            repeat(5) {
                s.handle(key, field)
                assertFalse(hasHangul(field.text), field.text)
            }
        }
    }

    /** With Japanese off too, only English is left. */
    @Test
    fun englishOnly() {
        assertEquals("dkssud kyouha hello ", typed("dkssud kyouha hello ", session(japanese = false)))
    }

    /** The language order without Korean turns it off, as the settings do. */
    @Test
    fun orderWithoutKoreanTurnsItOff() {
        assertEquals("dkssud githubdp ", typed("dkssud githubdp ", Engines.makeSession(listOf(Language.ENGLISH), null)))
        assertEquals("안녕 ", typed("dkssud ", Engines.makeSession(listOf(Language.KOREAN, Language.ENGLISH), null)))
    }

    /** A word remembered as Korean, alone or with a particle, is decided without that, and stays
     *  remembered for where Korean is on. */
    @Test
    fun rememberedKoreanWaits() {
        val engine = engine(file = dictionary("user\tchrao\tkorean\nuser\tghostty\tenglish\n"))
        val off = session(engine = engine)
        assertFalse(hasHangul(typed("chrao chraofmf ghosttydp ", off)))
        assertEquals("ghosttyで ", typed("ghosttyde ", off))
        assertEquals(Language.KOREAN, engine.learned["chrao"])
        assertEquals(engine.base.render("chrao", Language.KOREAN) + " ", typed("chrao ", session(korean = true, engine = engine)))
    }

    /** With only English left a switch key changes nothing, so it corrects nothing: the word learned
     *  as Korean stays, whether Space or another key comes next. */
    @Test
    fun switchWithNothingToChangeTeachesNothing() {
        for (rest in listOf(" ", "s ")) {
            val engine = engine(japanese = false)
            repeat(2) { engine.learn("chrao", Language.KOREAN, Language.ENGLISH) }
            assertEquals(Language.KOREAN, engine.learned["chrao"])
            val s = session(japanese = false, engine = engine)
            val field = GoldenTest.Field()
            typed("chrao", s, field)
            assertTrue(s.handle(InputSession.Key.Cycle, field))
            assertEquals("chrao$rest", typed(rest, s, field))
            s.activate()
            assertEquals(Language.KOREAN, engine.learned["chrao"])
        }
    }

    /** Round the readings and back to the first corrects nothing either: a word learned in a language
     *  that is off here stays for where it is on. */
    @Test
    fun backToTheFirstReadingKeepsTheHiddenLanguage() {
        for (hidden in listOf(Language.KOREAN, Language.JAPANESE)) for (times in 1..2) {
            val engine = engine(japanese = hidden != Language.JAPANESE)
            val keys = if (hidden == Language.KOREAN) "dkssud" else "sushi"
            repeat(times) { engine.learn(keys, hidden, Language.ENGLISH) }
            assertEquals(hidden, engine.entry(keys)?.language)
            val s = session(korean = hidden != Language.KOREAN, japanese = hidden != Language.JAPANESE, engine = engine)
            val field = GoldenTest.Field()
            typed(keys, s, field)
            val first = field.text
            var presses = 0
            do { s.handle(InputSession.Key.Cycle, field) } while (field.text != first && ++presses < 10)
            assertEquals(first, field.text)
            typed(" ", s, field)
            s.activate()
            assertEquals(hidden, engine.entry(keys)?.language, "$hidden x$times")
        }
    }

    /** Keys remembered as Korean don't keep a Japanese text replacement shortcut from them. */
    @Test
    fun rememberedKoreanLeavesJapaneseShortcuts() {
        val s = session(engine = engine(file = dictionary("user\tgo\tkorean\n")))
        s.replacements = mapOf("ご" to listOf("ございます"))
        assertEquals("ご", typed("go", s))
    }
}
