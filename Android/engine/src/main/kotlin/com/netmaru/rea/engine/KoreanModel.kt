package com.netmaru.rea.engine

import kotlin.math.ln
import kotlin.math.max

/**
 * Syllable-unigram model for Korean: enough to tell "안녕하세요" from the accidental
 * Hangul that English produces on a 2-set layout (e.g. "the" → "솓").
 *
 * Not ported: `Source` (tiers or corpus alone); this is Swift's default, `.max`.
 */
class KoreanModel {
    data class Score(
        /** Average log-probability per keystroke. */
        val averageLogProbability: Double,
        val composition: HangulComposer.Result,
    )

    /** Log-probability per syllable (index: syllable − 가), NaN where neither source has it. */
    private val tiers = DoubleArray(SYLLABLES) { Double.NaN }

    private val bigrams = HashMap<Int, Int>()

    init {
        // The hand-curated frequency tiers (KoreanSyllables.kt).
        for ((syllables, logP) in listOf(KoreanSyllables.TIER3 to TIER3_LOG_P, KoreanSyllables.TIER2 to TIER2_LOG_P,
                                         KoreanSyllables.TIER1 to TIER1_LOG_P)) {
            for (s in syllables) if (s in '가'..'힣') tiers[s - '가'] = logP // later (more frequent) tiers overwrite earlier ones
        }
        // Counts from Korean sentences (Data/korean_syllables.txt, Tatoeba, CC-BY 2.0 FR): whichever rates a syllable higher.
        corpusCounts()?.let { (counts, loadedBigrams) ->
            bigrams.putAll(loadedBigrams)
            val total = counts.values.sum().toDouble()
            val smoothing = 0.5
            val possible = 11172.0
            for ((s, n) in counts) {
                if (s !in '가'..'힣') continue
                val logP = ln((n + smoothing) / (total + smoothing * possible))
                val old = tiers[s - '가']
                tiers[s - '가'] = if (old.isNaN()) logP else max(old, logP)
            }
        }
    }

    /** A word that occurs in real Korean text (the composed Hangul, not the keys). */
    fun isKnownWord(hangul: String) = hangul in corpusWords

    /** A word in the wider vocabulary (loanwords like 월드, 서버; 혜택), for English + Korean splits
     *  and the heuristic's Korean word floor. */
    fun isVocabularyWord(hangul: String) = hangul in corpusWords || contains(lists.vocabulary, hangul) || hangul in loanwords // REA: hashes

    /** A word the subtitles have fewer than [COMMON_COUNT] times (촉매, twice): for the heuristic's
     *  Korean word floor only. The tail holds dialect and typos too (어뗘, 쓔벌, 꺼이), so it
     *  stays out of the splits and of [knowsSyllable], which `EU정책` and `RJ이` rely on. */
    fun isRareVocabularyWord(hangul: String) = contains(lists.rare, hangul) // REA: hashes

    fun vocabularyCount(hangul: String): Int {
        val h = hash(hangul)
        val common = lists.vocabulary.binarySearch(h)
        if (common >= 0) return lists.counts[common]
        val rare = lists.rare.binarySearch(h)
        return if (rare >= 0) lists.rareCounts[rare] else 0
    }

    fun isOneSyllableNoun(hangul: String) = hangul in lists.oneSyllableNouns

    fun knowsSyllableIncludingRare(syllable: Char) = knowsSyllable(syllable) ||
        (syllable in '가'..'힣' && lists.rareSyllables[syllable - '가'])

    fun hasAttestedBigram(hangul: String) = hangul.zipWithNext().any { (a, b) -> bigramKey(a, b) in bigrams }

    /** A noun the lists only have with a case particle (혜택 from 혜택을, 혜택으로): they
     *  count words with their particles, so a bare noun can be missing from both. */
    fun isKnownStem(hangul: String) = hangul in lists.stems // REA: lists

    /** A syllable seen at all: in the tiers, the corpus or a word of the lists, however rarely
     *  (삐, 쪄, 뾰, 쭈 are; 뗘, 쎠, 쓔 aren't). Rarer than [UNKNOWN_SYLLABLE_LOG_P] still means
     *  someone typed it. */
    fun knowsSyllable(syllable: Char) =
        syllable in '가'..'힣' && (!tiers[syllable - '가'].isNaN() || lists.syllables[syllable - '가']) // REA: lists

    fun syllableLogProbability(syllable: Char): Double {
        if (syllable !in '가'..'힣') return UNKNOWN_SYLLABLE_LOG_P
        return tiers[syllable - '가'].takeUnless { it.isNaN() } ?: UNKNOWN_SYLLABLE_LOG_P
    }

    /** [partial]: the token is still being typed, so a trailing lone consonant is expected rather than penalized. */
    fun score(keys: String, partial: Boolean = false): Score? {
        val composition = HangulComposer.compose(keys) ?: return null
        if (keys.isEmpty()) return null
        var total = logProbability(composition, partial, true)
        // The consonant typed last may have joined the syllable before as its final (개 + ㅎ
        // shows 갷) while it is the next syllable's first (소개하는): score that reading too.
        // (2-set only in Swift; Android has no 3-set.)
        if (partial && !composition.isChat && DubeolsikLayout.jamo(keys.last())?.let(Jamo::isConsonant) == true &&
            composition.units.last().isSyllable) {
            val before = HangulComposer.compose(keys.dropLast(1))
            if (before != null && before.units.size == composition.units.size && before.units.lastOrNull()?.isSyllable == true) {
                total = max(total, logProbability(before, false, true) + PENDING_CONSONANT_LOG_P - PENDING_FINAL_PENALTY)
            }
        }
        return Score(total / keys.length, composition)
    }

    /** Split scoring keeps the calibrated unigram scale. */
    fun score(composition: HangulComposer.Result, keyCount: Int) =
        Score(logProbability(composition, false, false) / keyCount, composition)

    private fun hasAttestedOpenStem(syllable: Char): Boolean {
        if (syllable !in '가'..'힣') return false
        val offset = syllable - '가'
        val final = offset % 28
        val jung = (offset / 28) % 21
        if (final == 16 && jung in iotizedVowels) return false
        val stem = grammaticalFinals[final] ?: return false
        return knowsSyllableIncludingRare((syllable.code - final + stem).toChar())
    }

    private fun scoringSyllableLogProbability(syllable: Char): Double {
        if (syllable in '가'..'힣') tiers[syllable - '가'].takeUnless { it.isNaN() }?.let { return it }
        if (knowsSyllable(syllable) || hasAttestedOpenStem(syllable)) return UNKNOWN_SYLLABLE_LOG_P
        return UNATTESTED_SYLLABLE_LOG_P
    }

    private fun logProbability(composition: HangulComposer.Result, partial: Boolean, useBigrams: Boolean): Double {
        val units = composition.units
        val allChat = composition.isChat
        val syllables = composition.syllables
        val multiSyllable = syllables.size >= 2
        var total = 0.0
        for ((i, unit) in units.withIndex()) {
            val s = unit.character
            total += when {
                unit.isSyllable -> if (multiSyllable && tiers[s - '가'].isNaN() && lists.rareSyllables[s - '가'])
                    UNKNOWN_SYLLABLE_LOG_P else scoringSyllableLogProbability(s)
                allChat -> CHAT_JAMO_LOG_P
                partial && i == units.size - 1 && Jamo.isConsonant(s) -> PENDING_CONSONANT_LOG_P
                else -> STRAY_JAMO_LOG_P
            }
        }
        if (useBigrams && bigrams.isNotEmpty() && composition.strayJamo.isEmpty() && multiSyllable) {
            val attestedPairs = syllables.zipWithNext().count { (a, b) -> bigramKey(a, b) in bigrams }
            if (attestedPairs > 0) {
                total += attestedPairs * 0.45
                if ((bigrams[bigramKey('^', syllables.first())] ?: 0) >= 10) total += 0.2
                if (!partial && (bigrams[bigramKey(syllables.last(), '$')] ?: 0) >= 10) total += 0.2
            } else if (!isVocabularyWord(composition.text) && !isRareVocabularyWord(composition.text) && !isKnownStem(composition.text)) {
                total -= 1.5
            }
        }
        return total
    }

    companion object {
        /** REA: reads the vocabulary now (off the UI thread), not on the first key that needs it. */
        fun warmUp() { lists }

        private const val SYLLABLES = 11172
        const val TIER1_LOG_P = -5.0
        const val TIER2_LOG_P = -6.5
        const val TIER3_LOG_P = -8.0
        const val UNKNOWN_SYLLABLE_LOG_P = -11.0
        const val UNATTESTED_SYLLABLE_LOG_P = -14.5
        private val grammaticalFinals = mapOf(4 to 0, 8 to 0, 10 to 8, 16 to 0, 17 to 0, 20 to 0)
        private val iotizedVowels = setOf(2, 6, 12, 17)
        const val STRAY_JAMO_LOG_P = -13.0
        /** Typing the first consonant of the next syllable is normal mid-word. */
        const val PENDING_CONSONANT_LOG_P = -3.5
        /** The same for a consonant that joined the syllable before as its final (갷 of 소개ㅎ),
         *  a little less sure: alr is 미국 on its way and also already (tuned on preview traces of
         *  the top 10,000 English and Korean words). */
        const val PENDING_FINAL_PENALTY = 1.0
        /** ㅋㅋ, ㅎㅎ, ㅠㅠ and friends. */
        const val CHAT_JAMO_LOG_P = -4.0
        const val CHAT_JAMO = "ㅋㅎㅠㅜㄷㅇㄱㅅㅂㄴ"

        /** Words seen in Korean sentences (Data/korean_words.txt, Tatoeba): 나는, 무슨, 내가… */
        private val corpusWords: WordList by lazy {
            WordList(Resources.lines("korean_words.txt") { lines -> lines.map { it.substringBefore('\t') }.toList() }.orEmpty())
        }

        private val loanwords = words("""
            깃허브 깃랩 깃 커밋 리베이스 리포 레포 이슈 린트 포맷 빌드 릴리스 롤백 핫픽스
            리액트 넥스트 뷰 스벨트 앵귤러 노드 타입스크립트 자바스크립트 파이썬 자바 스위프트 코틀린 러스트 고랭 닷넷 플러터 레일스 장고
            도커 쿠버네티스 람다 테라폼 앤서블 깃헙액션 파이프라인 로깅 크론
            노션 슬랙 피그마 지라 컨플루언스 줌 디스코드 트렐로 아사나 리니어 옵시디언 에버노트 드롭박스 구글독스 캘린더 지메일
            챗지피티 클로드 제미나이 코파일럿 엘엘엠 프롬프트 토큰 임베딩 파인튜닝 추론 데이터셋
            맥북 맥 아이맥 아이폰 에어팟 애플워치 삼성 윈도우 리눅스 우분투 안드로이드 크롬 사파리 파이어폭스 브라우저
            인스타 스레드 넷플릭스 스포티파이 카톡 카카오톡 텔레그램 왓츠앱 페북 링크드인
            리팩터링 리팩토링 디버깅 디버그 컴파일 컴파일러 프레임워크 라이브러리 모듈 함수 변수 객체 배열 문자열 인터페이스 제네릭 클로저 콜백 비동기 스레드 큐 스택 힙 해시 쿼리 인덱스
            트랜잭션 스키마 마이그레이션
            엔드포인트 라우터 미들웨어 핸들러 컨트롤러 리포지토리 엔티티 디비 데이터베이스 포스트그레스 마이에스큐엘 레디스 몽고 엘라스틱
            프론트 프론트엔드 백엔드 풀스택 데브옵스 인프라 클라이언트 웹 앱 도메인 호스팅 배포판 런타임 콘솔 셸 쉘 스크립트 환경변수 설정값
            회원가입 토글 모달 팝업 드롭다운 탭 사이드바 네비게이션 툴바 아이콘 폰트 다크모드 반응형 레이아웃 컴포넌트 프롭스 훅 렌더링
            유닛테스트 통합테스트 스텁 커버리지 린터 포매터 프리티어 이에스린트 타입체크 씨아이 씨디 워크플로 러너
            버그 익셉션 크래시 타임아웃 레이턴시 스루풋 누수 최적화 프로파일링 벤치마크
            마크다운 리드미 위키 문서화 스니펫 템플릿 보일러플레이트 스캐폴딩 제너레이터
            메신저 알림 푸시알림 위젯 숏컷 단축키 클립보드 스크린샷
            블루투스 유에스비 충전기 디스플레이 트랙패드 웹캠 이어폰
        """).toHashSet()

        /** Where korean_vocabulary.txt stops being `vocabulary`: the old 50k list's last count. */
        const val COMMON_COUNT = 10

        /** Case particles, by what the noun must end in: a final consonant (을), none (를), or either. */
        private val particles: List<Pair<String, Boolean?>> = listOf(
            "을" to true, "은" to true, "이" to true, "과" to true, "으로" to true,
            "를" to false, "는" to false, "가" to false, "와" to false,
            "에" to null, "의" to null, "도" to null, "에서" to null, "만" to null,
        )

        private class Lists(
            val vocabulary: LongArray, val counts: IntArray, val rare: LongArray, val rareCounts: IntArray,
            val stems: WordList, val syllables: BooleanArray, val rareSyllables: BooleanArray,
            val oneSyllableNouns: Set<String>,
        )

        // Keep only sorted hashes/counts after loading the vocabulary.
        private val lists: Lists by lazy {
            val stems = HashSet<String>()
            val syllables = BooleanArray(SYLLABLES)
            val rareSyllables = BooleanArray(SYLLABLES)
            val byParticles = HashMap<String, MutableSet<String>>()
            val extraParticles = particles + ("로" to null)
            val tenseChoseong = setOf(1, 4, 8, 10, 13)
            fun addNouns(word: String) {
                for ((particle, final) in extraParticles) {
                    if (!word.endsWith(particle) || word.length != 1 + particle.length) continue
                    val stem = word.dropLast(particle.length)
                    val ch = stem[0]
                    if (ch !in '가'..'힣') continue
                    val offset = ch - '가'
                    if (offset / 588 in tenseChoseong) continue
                    val jong = offset % 28
                    if (jong == 0 && stem != "애") continue
                    if (particle == "으로" && (jong == 0 || jong == 8)) continue
                    if (particle == "로" && jong != 0 && jong != 8) continue
                    if (final != null && final != (jong != 0)) continue
                    byParticles.getOrPut(stem) { HashSet() }.add(particle)
                }
            }
            fun addStems(word: String) {
                for ((particle, final) in particles) {
                    if (!word.endsWith(particle)) continue
                    val stem = word.dropLast(particle.length)
                    if (stem.length < 2 || stem.last() !in '가'..'힣') continue
                    val jong = (stem.last() - '가') % 28
                    if (particle == "으로" && jong == 8) continue
                    if (final == null || final == (jong != 0)) stems.add(stem)
                }
            }
            fun addSyllables(word: String, target: BooleanArray) {
                for (c in word) if (c in '가'..'힣') target[c - '가'] = true
            }
            Resources.lines("korean_words.txt") { lines ->
                for (line in lines) line.substringBefore('\t').let { addStems(it); addNouns(it); addSyllables(it, syllables) }
            }
            val vocabulary = ArrayList<Pair<Long, Int>>()
            val rare = ArrayList<Pair<Long, Int>>()
            Resources.lines("korean_vocabulary.txt") { lines ->
                for (line in lines) {
                    val tab = line.indexOf('\t')
                    if (tab <= 0) continue
                    val n = line.substring(tab + 1).toIntOrNull() ?: continue
                    val word = line.substring(0, tab)
                    addStems(word)
                    addNouns(word)
                    if (n >= COMMON_COUNT) {
                        vocabulary.add(hash(word) to n)
                        addSyllables(word, syllables)
                    } else {
                        rare.add(hash(word) to n)
                        addSyllables(word, rareSyllables)
                    }
                }
            }
            vocabulary.sortBy { it.first }
            rare.sortBy { it.first }
            val nouns = byParticles.filterValues { it.size >= 5 }.keys.toMutableSet()
            nouns.addAll(listOf("행", "열", "칸", "탭", "앱", "웹", "값", "항", "절", "영"))
            Lists(vocabulary.map { it.first }.toLongArray(), vocabulary.map { it.second }.toIntArray(),
                rare.map { it.first }.toLongArray(), rare.map { it.second }.toIntArray(),
                WordList(stems), syllables, rareSyllables, nouns)
        }

        /** REA: a binary search of the sorted hashes. */
        private fun contains(sorted: LongArray, word: String) = sorted.binarySearch(hash(word)) >= 0

        /** REA: FNV-1a of the UTF-8, as the Swift engine's. */
        private fun hash(word: String): Long {
            var h = -0x340d631b7bdddcdbL // 0xcbf29ce484222325
            for (b in word.toByteArray(Charsets.UTF_8)) h = (h xor (b.toLong() and 0xff)) * 0x100000001b3L
            return h
        }

        private fun bigramKey(a: Char, b: Char) = (a.code shl 16) or b.code

        private fun corpusCounts(): Pair<Map<Char, Int>, Map<Int, Int>>? = Resources.lines("korean_syllables.txt") { lines ->
            val counts = HashMap<Char, Int>()
            val bigrams = HashMap<Int, Int>()
            for (line in lines) {
                val parts = line.split('\t')
                val n = parts.getOrNull(1)?.toIntOrNull() ?: continue
                if (parts.size != 2) continue
                if (parts[0].length == 1) counts[parts[0][0]] = n
                else if (parts[0].length == 2) bigrams[bigramKey(parts[0][0], parts[0][1])] = n
            }
            counts to bigrams
        }
    }
}

/** ㅋㅋ, ㅠㅠ, ㅜㅜ: two or more of the jamo typed on their own in chat. Korean as it is, and
 *  already complete: they don't go on to make syllables. (3-set's rule not ported.) */
val HangulComposer.Result.isChat: Boolean
    get() {
        if (units.size < 2) return false
        if (units.all { !it.isSyllable } && text in setOf("ㄱㅅ", "ㅈㅅ")) return true
        if (!units.all { !it.isSyllable && it.character in KoreanModel.CHAT_JAMO }) return false
        val jamos = units.map { it.character }.toSet()
        return jamos.size == 1 || jamos.all { it in "ㅋㅎ" } || jamos.all { it in "ㅠㅜ" }
    }

/** Two or more loose consonants, or ㅜ/ㅠ: what chat abbreviates to (ㅁㅊ, ㅈㅅ, ㄹㅇ, ㅜㅜ).
 *  A reading worth switching to, though only the common ones ([isChat]) score as Korean. */
val HangulComposer.Result.isJamoAbbreviation: Boolean
    get() = units.size >= 2 && units.all { !it.isSyllable && (Jamo.isConsonant(it.character) || it.character == 'ㅜ' || it.character == 'ㅠ') }
