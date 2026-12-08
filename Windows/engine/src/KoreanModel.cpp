#include "KoreanModel.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <string_view>
#include <limits>
#include <unordered_map>
#include <unordered_set>

#include "EnglishModel.h"
#include "Jamo.h"
#include "KoreanSyllables.h"
#include "Resources.h"
#include "Sebeolsik.h"

namespace rea {

static uint32_t bigramKey(char16_t a, char16_t b) { return (uint32_t(a) << 16) | uint32_t(b); }

static bool isSyllable(char16_t s) { return s >= u'가' && s <= u'힣'; }

/** Words seen in Korean sentences (Data/korean_words.txt, Tatoeba): 나는, 무슨, 내가… */
static const WordList& corpusWords() {
    static const WordList list = [] {
        std::vector<std::u16string> words;
        if (auto lines = Resources::lines("korean_words.txt")) {
            for (auto& line : *lines) words.push_back(line.substr(0, line.find(u'\t')));
        }
        return WordList(words);
    }();
    return list;
}

/** REA: FNV-1a of the UTF-8, the same on every launch. */
static uint64_t hash(std::string_view utf8) {
    uint64_t h = 0xcbf29ce484222325ULL;
    for (unsigned char b : utf8) h = (h ^ b) * 0x100000001b3ULL;
    return h;
}

/** REA: a binary search of the sorted hashes. */
static bool contains(const std::vector<uint64_t>& sorted, const std::u16string& word) {
    return std::binary_search(sorted.begin(), sorted.end(), hash(utf8(word)));
}

/** Case particles, by what the noun must end in: a final consonant (을), none (를), or either. */
static const std::pair<std::u16string, std::optional<bool>> particles[] = {
    {u"을", true}, {u"은", true}, {u"이", true}, {u"과", true}, {u"으로", true},
    {u"를", false}, {u"는", false}, {u"가", false}, {u"와", false},
    {u"에", std::nullopt}, {u"의", std::nullopt}, {u"도", std::nullopt}, {u"에서", std::nullopt}, {u"만", std::nullopt},
};

/** REA: korean_vocabulary.txt (245k lines) read once, straight from its bytes, into what the
 *  lookups need, the words as sorted 64-bit hashes (as Swift keeps them for the iOS keyboard).
 *  ponytail: a word off the list hashing onto one on it is a 1 in 10^14 chance per lookup. */
struct Lists {
    std::vector<uint64_t> vocabulary, rare;
    std::vector<int> counts, rareCounts;
    std::unordered_set<std::u16string> oneSyllableNouns;
    WordList stems{{}};
    std::vector<bool> syllables = std::vector<bool>(0x10000), rareSyllables = std::vector<bool>(0x10000);
};

static const Lists& lists() {
    static const Lists lists = [] {
        Lists out;
        std::vector<std::u16string> stems;
        std::vector<std::pair<uint64_t, int>> vocabulary, rare;
        std::unordered_map<std::u16string, std::unordered_set<std::u16string>> byParticles;
        std::vector<std::pair<std::u16string, std::optional<bool>>> extraParticles(std::begin(particles), std::end(particles));
        extraParticles.emplace_back(u"로", std::nullopt);
        auto addNouns = [&](const std::u16string& word) {
            for (auto& [particle, needsFinal] : extraParticles) {
                if (!endsWith(word, particle) || word.size() != 1 + particle.size()) continue;
                auto stem = dropLast(word, particle.size());
                char16_t ch = stem[0];
                if (!isSyllable(ch)) continue;
                int offset = ch - u'가', choseong = offset / 588, jong = offset % 28;
                if (choseong == 1 || choseong == 4 || choseong == 8 || choseong == 10 || choseong == 13) continue;
                if (jong == 0 && stem != u"애") continue;
                if (particle == u"으로" && (jong == 0 || jong == 8)) continue;
                if (particle == u"로" && jong != 0 && jong != 8) continue;
                if (needsFinal && *needsFinal != (jong != 0)) continue;
                byParticles[stem].insert(particle);
            }
        };
        auto addStems = [&](const std::u16string& word) {
            for (auto& [particle, needsFinal] : particles) {
                if (!endsWith(word, particle)) continue;
                auto stem = dropLast(word, particle.size());
                if (stem.size() < 2 || !isSyllable(stem.back())) continue;
                int jong = (stem.back() - 0xAC00) % 28;
                if (particle == u"으로" && jong == 8) continue;
                bool hasFinal = jong != 0;
                if (!needsFinal || *needsFinal == hasFinal) stems.push_back(stem);
            }
        };
        auto addSyllables = [](std::vector<bool>& to, const std::u16string& word) { for (char16_t c : word) if (isSyllable(c)) to[c] = true; };
        for (auto& word : corpusWords().all()) { addStems(word); addNouns(word); addSyllables(out.syllables, word); }
        std::ifstream file(Resources::directory / "korean_vocabulary.txt", std::ios::binary);
        if (Resources::directory.empty()) file.setstate(std::ios::failbit);
        std::string line;
        while (std::getline(file, line)) {
            auto tab = line.find('\t');
            if (tab == std::string::npos || tab == 0) continue;
            auto n = toInt(utf16(line.substr(tab + 1)));
            if (!n) continue;
            auto word = utf16(line.substr(0, tab));
            addStems(word);
            addNouns(word);
            if (*n >= KoreanModel::COMMON_COUNT) {
                vocabulary.emplace_back(hash(std::string_view(line).substr(0, tab)), *n);
                addSyllables(out.syllables, word);
            } else {
                rare.emplace_back(hash(std::string_view(line).substr(0, tab)), *n);
                addSyllables(out.rareSyllables, word);
            }
        }
        std::sort(vocabulary.begin(), vocabulary.end());
        std::sort(rare.begin(), rare.end());
        for (auto& [hash, count] : vocabulary) { out.vocabulary.push_back(hash); out.counts.push_back(count); }
        for (auto& [hash, count] : rare) { out.rare.push_back(hash); out.rareCounts.push_back(count); }
        for (auto& [stem, endings] : byParticles) if (endings.size() >= 5) out.oneSyllableNouns.insert(stem);
        for (auto noun : {u"행", u"열", u"칸", u"탭", u"앱", u"웹", u"값", u"항", u"절", u"영"}) out.oneSyllableNouns.insert(noun);
        out.stems = WordList(std::move(stems));
        return out;
    }();
    return lists;
}

struct CorpusCounts {
    std::unordered_map<char16_t, int> syllables;
    std::unordered_map<uint32_t, int> bigrams;
};

/** Read once: every model makes the same table from it. */
static const std::optional<CorpusCounts>& corpusCounts() {
    static const auto counts = []() -> std::optional<CorpusCounts> {
        auto lines = Resources::lines("korean_syllables.txt");
        if (!lines) return std::nullopt;
        CorpusCounts counts;
        for (auto& line : *lines) {
            auto tab = line.find(u'\t');
            if (tab == std::u16string::npos || tab == 0 || line.find(u'\t', tab + 1) != std::u16string::npos) continue;
            auto n = toInt(line.substr(tab + 1));
            if (!n) continue;
            if (tab == 1) counts.syllables[line[0]] = *n;
            else if (tab == 2) counts.bigrams[bigramKey(line[0], line[1])] = *n;
        }
        return counts;
    }();
    return counts;
}

KoreanModel::KoreanModel() : tiers(SYLLABLES, std::numeric_limits<double>::quiet_NaN()) {
    // The hand-curated frequency tiers (KoreanSyllables.h).
    const std::pair<const char16_t*, double> sources[] = {
        {KoreanSyllables::TIER3, TIER3_LOG_P}, {KoreanSyllables::TIER2, TIER2_LOG_P}, {KoreanSyllables::TIER1, TIER1_LOG_P}};
    for (auto [syllables, logP] : sources) {
        for (const char16_t* s = syllables; *s; s++) if (isSyllable(*s)) tiers[*s - u'가'] = logP; // later (more frequent) tiers overwrite earlier ones
    }
    // Counts from Korean sentences (Data/korean_syllables.txt, Tatoeba, CC-BY 2.0 FR): whichever rates a syllable higher.
    if (auto& counts = corpusCounts()) {
        bigrams = counts->bigrams;
        long long sum = 0;
        for (auto& [_, n] : counts->syllables) sum += n;
        double total = double(sum);
        double smoothing = 0.5;
        double possible = 11172.0;
        for (auto& [s, n] : counts->syllables) {
            if (!isSyllable(s)) continue;
            double logP = std::log((n + smoothing) / (total + smoothing * possible));
            double old = tiers[s - u'가'];
            tiers[s - u'가'] = std::isnan(old) ? logP : std::max(old, logP);
        }
    }
}

bool KoreanModel::isKnownWord(const std::u16string& hangul) const { return corpusWords().contains(hangul); }

static const std::unordered_set<std::u16string>& loanwords() {
    static const auto list = rea::words(uR"(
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
    )");
    static const std::unordered_set<std::u16string> set(list.begin(), list.end());
    return set;
}

bool KoreanModel::isVocabularyWord(const std::u16string& hangul) const {
    return corpusWords().contains(hangul) || rea::contains(lists().vocabulary, hangul) || loanwords().count(hangul); // REA: hashes
}

bool KoreanModel::isRareVocabularyWord(const std::u16string& hangul) const { return rea::contains(lists().rare, hangul); } // REA: hashes

bool KoreanModel::isKnownStem(const std::u16string& hangul) const { return lists().stems.contains(hangul); }

int KoreanModel::vocabularyCount(const std::u16string& hangul) const {
    auto h = hash(utf8(hangul));
    const auto& data = lists();
    auto common = std::lower_bound(data.vocabulary.begin(), data.vocabulary.end(), h);
    if (common != data.vocabulary.end() && *common == h) return data.counts[common - data.vocabulary.begin()];
    auto rare = std::lower_bound(data.rare.begin(), data.rare.end(), h);
    return rare != data.rare.end() && *rare == h ? data.rareCounts[rare - data.rare.begin()] : 0;
}

bool KoreanModel::isOneSyllableNoun(const std::u16string& hangul) const { return lists().oneSyllableNouns.count(hangul); }

bool KoreanModel::hasAttestedBigram(const std::u16string& hangul) const {
    for (size_t i = 1; i < hangul.size(); i++) if (bigrams.count(bigramKey(hangul[i - 1], hangul[i]))) return true;
    return false;
}

bool KoreanModel::knowsSyllable(char16_t syllable) const {
    return (isSyllable(syllable) && !std::isnan(tiers[syllable - u'가'])) || lists().syllables[syllable];
}

bool KoreanModel::knowsSyllableIncludingRare(char16_t syllable) const {
    return knowsSyllable(syllable) || lists().rareSyllables[syllable]; // REA: lists
}

double KoreanModel::syllableLogProbability(char16_t syllable) const {
    if (!isSyllable(syllable)) return UNKNOWN_SYLLABLE_LOG_P;
    double p = tiers[syllable - u'가'];
    return std::isnan(p) ? UNKNOWN_SYLLABLE_LOG_P : p;
}

std::optional<KoreanModel::Score> KoreanModel::score(const std::u16string& keys, bool partial) const {
    auto composition = HangulComposer::compose(keys);
    if (!composition) return std::nullopt;
    if (keys.empty()) return std::nullopt;
    double total = logProbability(*composition, partial, true);
    // The consonant typed last may have joined the syllable before as its final (개 + ㅎ
    // shows 갷) while it is the next syllable's first (소개하는): score that reading too. Only
    // on 2-set: 3-set has its own keys for finals.
    if (partial && !isSebeolsik() && !composition->isChat()) {
        auto last = DubeolsikLayout::jamo(keys.back());
        if (last && Jamo::isConsonant(*last) && !composition->units.empty() && composition->units.back().isSyllable) {
            auto before = HangulComposer::compose(dropLast(keys, 1));
            if (before && before->units.size() == composition->units.size() && before->units.back().isSyllable) {
                total = std::max(total, logProbability(*before, false, true) + PENDING_CONSONANT_LOG_P - PENDING_FINAL_PENALTY);
            }
        }
    }
    return Score{total / double(keys.size()), *composition};
}

KoreanModel::Score KoreanModel::score(const HangulComposer::Result& composition, int keyCount) const {
    return Score{logProbability(composition, false, false) / double(keyCount), composition};
}

bool KoreanModel::hasAttestedOpenStem(char16_t syllable) const {
    if (!isSyllable(syllable)) return false;
    int offset = syllable - u'가', final = offset % 28, jung = (offset / 28) % 21;
    if (final == 16 && (jung == 2 || jung == 6 || jung == 12 || jung == 17)) return false;
    int stem;
    switch (final) {
        case 4: case 8: case 16: case 17: case 20: stem = 0; break;
        case 10: stem = 8; break;
        default: return false;
    }
    return knowsSyllableIncludingRare(char16_t(syllable - final + stem));
}

double KoreanModel::scoringSyllableLogProbability(char16_t syllable) const {
    if (isSyllable(syllable) && !std::isnan(tiers[syllable - u'가'])) return tiers[syllable - u'가'];
    if (knowsSyllable(syllable) || hasAttestedOpenStem(syllable)) return UNKNOWN_SYLLABLE_LOG_P;
    return UNATTESTED_SYLLABLE_LOG_P;
}

double KoreanModel::logProbability(const HangulComposer::Result& composition, bool partial, bool useBigrams) const {
    auto& units = composition.units;
    bool allChat = composition.isChat();
    auto syllables = composition.syllables();
    bool multiSyllable = syllables.size() >= 2;
    double total = 0.0;
    for (size_t i = 0; i < units.size(); i++) {
        auto& unit = units[i];
        char16_t s = unit.character;
        if (unit.isSyllable) {
            total += multiSyllable && std::isnan(tiers[s - u'가']) && lists().rareSyllables[s]
                ? UNKNOWN_SYLLABLE_LOG_P : scoringSyllableLogProbability(s);
        } else if (allChat) total += CHAT_JAMO_LOG_P;
        else if (partial && i == units.size() - 1 && Jamo::isConsonant(s)) total += PENDING_CONSONANT_LOG_P;
        else total += STRAY_JAMO_LOG_P;
    }
    if (useBigrams && !bigrams.empty() && composition.strayJamo().empty() && multiSyllable) {
        int attestedPairs = 0;
        for (size_t i = 1; i < syllables.size(); i++) if (bigrams.count(bigramKey(syllables[i - 1], syllables[i]))) attestedPairs++;
        if (attestedPairs > 0) {
            total += attestedPairs * 0.45;
            auto start = bigrams.find(bigramKey(u'^', syllables.front()));
            if (start != bigrams.end() && start->second >= 10) total += 0.2;
            auto end = bigrams.find(bigramKey(syllables.back(), u'$'));
            if (!partial && end != bigrams.end() && end->second >= 10) total += 0.2;
        } else if (!isVocabularyWord(composition.text()) && !isRareVocabularyWord(composition.text()) && !isKnownStem(composition.text())) {
            total -= 1.5;
        }
    }
    return total;
}

} // namespace rea
