package com.netmaru.rea

import com.netmaru.rea.engine.Language
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WordToolsTest {
    @Test fun hangulIsKoreanByItsKeys() {
        assertEquals("dkssudgktpdy" to Language.KOREAN, WordEntry.derive(" 안녕하세요 "))
        assertEquals("tlwmah" to Language.KOREAN, WordEntry.derive("시즈모"))
        assertEquals("ekfrrhk" to Language.KOREAN, WordEntry.derive("닭과")) // double final, compound vowel
        assertEquals("Rhcdmf" to Language.KOREAN, WordEntry.derive("꽃을")) // a shifted key
        assertEquals("zz" to Language.KOREAN, WordEntry.derive("ㅋㅋ"))
        assertEquals("dhfmzk" to Language.KOREAN, WordEntry.derive("오르카"))
    }

    @Test fun lettersAreEnglishInLowercase() {
        assertEquals("cizmo" to Language.ENGLISH, WordEntry.derive("CIZMO"))
        assertEquals("qwen" to Language.ENGLISH, WordEntry.derive("Qwen"))
    }

    @Test fun japaneseIsRomajiOrKana() {
        assertEquals("konnnichiha" to Language.JAPANESE, WordEntry.derive("Konnnichiha", japanese = true))
        assertEquals("shinjuku" to Language.JAPANESE, WordEntry.derive("shinjuku", japanese = true))
        assertNull(WordEntry.derive("qwrt", japanese = true)) // doesn't read as kana
        assertEquals(Language.JAPANESE, WordEntry.derive("しんじゅく")?.second)
        assertEquals("こんにちは", WordEntry.derive("こんにちは")?.let { com.netmaru.rea.engine.UserDictionary.reading(it.first, it.second) })
    }

    @Test fun whatCannotBeAdded() {
        for (word in listOf("", "  ", "two words", "abc123", "안녕hello", "漢字", "カナ", "a".repeat(WordEntry.LONGEST + 1))) assertNull(word, WordEntry.derive(word))
        assertEquals(WordEntry.LONGEST, WordEntry.derive("a".repeat(WordEntry.LONGEST))?.first?.length)
    }

    @Test fun countsByLanguage() {
        assertEquals("wordsKorean", WordCount.key(Language.KOREAN))
        assertEquals("wordsKorean", WordCount.key(Language.MIXED)) // github에
        assertEquals("wordsJapanese", WordCount.key(Language.JAPANESE))
        assertEquals("wordsEnglish", WordCount.key(Language.ENGLISH))
        assertEquals(3, WordCount.LANGUAGES.map(WordCount::key).toSet().size)
        assertEquals("24,318", WordCount.full(24318))
        assertEquals(listOf("0", "999", "1.0K", "15.2K", "3.1M"), listOf(0, 999, 1000, 15_230, 3_100_000).map(WordCount::short))
    }
}
