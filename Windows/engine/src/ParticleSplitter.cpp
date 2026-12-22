#include "ParticleSplitter.h"

#include <algorithm>
#include <limits>
#include <tuple>

#include "HangulComposer.h"
#include "Jamo.h"
#include "JapaneseSegmenter.h"
#include "RomajiComposer.h"
#include "Text.h"

namespace rea {

static constexpr double NEGATIVE_INFINITY = -std::numeric_limits<double>::infinity();

std::u16string ParticleSplitter::text(const Split& split) {
    if (auto korean = std::get_if<Korean>(&split)) return korean->mixed.text();
    auto& japanese = std::get<Japanese>(split);
    return japanese.english + japanese.particle;
}

ParticleSplitter::ParticleSplitter(const EnglishModel& english, std::shared_ptr<KoreanModel> korean,
                                   const JapaneseModel* japanese)
    : english(english), korean(std::move(korean)), japanese(japanese) {}

std::optional<ParticleSplitter::Split> ParticleSplitter::split(const std::u16string& keys, bool japaneseOn, std::optional<Language> previousLanguage,
                                                               bool koreanOn) const {
    auto s = scored(keys, japaneseOn, previousLanguage, koreanOn);
    if (!s || s->lead < weights.margin) return std::nullopt;
    return s->split;
}

std::optional<ParticleSplitter::Scored> ParticleSplitter::scored(const std::u16string& keys, bool japaneseOn, std::optional<Language> previousLanguage,
                                                                 bool koreanOn) const {
    const size_t n = keys.size();
    if (n < 3 || english.isKnownWord(keys)) return std::nullopt;
    std::optional<Split> best;
    double bestScore = 0.0;
    // An acronym before the particle, in capitals Shift held on would explain too (RNA까지 as
    // RNARkwl, 꿈까지): the keys aren't read as Korean throughout.
    bool acronymFront = false;
    const auto& nameParticles = previousLanguage == Language::KOREAN ? koreanContextNameParticles() : afterNameParticles();
    auto offer = [&](Split split, const std::u16string& front, double particle, const std::u16string* korean = nullptr) {
        if (korean && *korean == u"야") {
            bool vowelFront = isAcronym(front) ? MixedWord::finalSoundOfAcronym(front) == MixedWord::FinalSound::Vowel
                : english.isCommonWord(front) && !front.empty() && contains(u"aeiouyw", lowercase(front).back());
            if (!vowelFront) return;
        }
        auto w = frontScore(front, korean && nameParticles.count(*korean), korean != nullptr);
        if (!w) return;
        if (korean && *w == weights.acronym &&
            MixedWord::particleAgrees(*korean, MixedWord::finalSoundOfAcronym(front)) == true) {
            particle += weights.agreement;
        }
        double score = (*w + particle - weights.switchCost) / double(n);
        if (!best || score > bestScore) { best = std::move(split); bestScore = score; }
    };
    for (size_t start = 2; start < (koreanOn ? n : 2); start++) {
        auto tail = keys.substr(start);
        if (!DubeolsikLayout::startsSyllable(tail[0])) continue;
        auto composed = HangulComposer::compose(tail);
        if (!composed || !composed->strayJamo().empty()) continue;
        auto text = composed->text();
        if (!MixedWord::suffixes().count(text)) continue;
        auto front = keys.substr(0, start);
        if (isHeldShiftAcronym(front, tail, text, keys)) acronymFront = true;
        offer(Korean{MixedWord{front, tail, text}}, front,
              coreKorean().count(text) ? weights.coreParticle : weights.otherParticle, &text);
    }
    if (japaneseOn && japanese) {
        for (size_t start = std::max<size_t>(2, n >= 4 ? n - 4 : 0); start < n; start++) {
            auto tail = RomajiComposer::compose(keys.substr(start));
            if (!tail.isClean() || !JapaneseSegmenter::trailingParticles().count(tail.text)) continue;
            auto front = keys.substr(0, start);
            offer(Japanese{front, tail.text}, front,
                  coreJapanese().count(tail.text) ? weights.coreParticle : weights.otherParticle);
        }
    }
    auto wholeRomaji = RomajiComposer::compose(keys);
    auto wholeHangul = koreanOn ? HangulComposer::compose(keys) : std::nullopt;
    double w = NEGATIVE_INFINITY;
    std::optional<WordSplit> word;
    if (koreanOn) std::tie(w, word) = englishThenKoreanWord(keys, &wholeRomaji, wholeHangul);
    if (!best && !word) return std::nullopt;
    double k = acronymFront || !koreanOn ? NEGATIVE_INFINITY : koreanScore(keys, wholeHangul);
    double e = english.averageLogProbability(keys) - weights.unknownWord / double(n);
    auto enSplit = best ? std::get_if<Japanese>(&*best) : nullptr;
    bool commonLongEnglishFront = false;
    if (enSplit && enSplit->english.size() >= 5 && english.isCommonWord(enSplit->english)) {
        auto frontKana = RomajiComposer::compose(lowercase(enSplit->english));
        commonLongEnglishFront = !frontKana.isClean() || !japanese || !japanese->isKnownWord(frontKana.text);
    }
    auto rawJa = japaneseOn && !commonLongEnglishFront ? rawJapaneseScore(keys, wholeRomaji) : std::nullopt;
    double j = NEGATIVE_INFINITY;
    if (rawJa) {
        bool heuristicPicksJa = wholeRomaji.isClean() && (*rawJa + 0.5 >= english.averageLogProbability(keys) || isUpperCase(keys.front()));
        j = *rawJa + (heuristicPicksJa ? weights.japaneseOffset : 0.5);
    }
    double whole = std::max({k, e, j});
    // English + Korean word is a split too, and the particle split has to beat it, but not by
    // `margin`, which is for splitting at all (funeral로 over funer + 미로).
    auto detail = format("split=%.2f ko=%.2f en=%.2f ja=%.2f en+ko=%.2f", best ? bestScore : NEGATIVE_INFINITY, k, e, j, w);
    if (best && bestScore >= w) return Scored{*best, std::min(bestScore - whole, bestScore - w + weights.margin), detail};
    if (!word) return std::nullopt;
    return Scored{Korean{word->word}, word->score - whole, detail};
}

std::pair<double, std::optional<ParticleSplitter::WordSplit>> ParticleSplitter::englishThenKoreanWord(const std::u16string& keys, const RomajiComposer::Result* wholeRomaji,
    const std::optional<HangulComposer::Result>& wholeHangul) const {
    const size_t n = keys.size();
    bool englishOnlyCapital = DubeolsikLayout::hasEnglishOnlyCapital(keys);
    // Clean romaji (hasansowo, はさんそを) is Japanese, and keys that read as Korean throughout
    // are Korean, unless a capital no lingering Shift explains says otherwise (ThkT is 쐈).
    bool romajiClean = (wholeRomaji ? *wholeRomaji : RomajiComposer::compose(keys)).isClean();
    bool wholeKorean = wholeHangul ? readsAsKorean(*wholeHangul) : readsAsKorean(keys);
    bool mayStand = !romajiClean && (englishOnlyCapital || !wholeKorean);
    double best = NEGATIVE_INFINITY;
    std::optional<WordSplit> split;
    for (size_t start = 2; start + 1 < n; start++) {
        auto front = keys.substr(0, start), back = keys.substr(start);
        if (!DubeolsikLayout::startsSyllable(back[0])) continue;
        auto composed = HangulComposer::compose(back);
        if (!composed || !composed->strayJamo().empty() || composed->syllables().size() < 2 ||
            MixedWord::suffixes().count(composed->text())) continue;
        bool knownKorean = isKoreanWordOrWordWithParticle(composed->text());
        if (!(knownKorean || readsAsKorean(*composed))) continue;
        auto reading = frontReading(front);
        if (!reading) continue;
        auto [w, capitals] = *reading;
        double k = koreanScore(back, composed) * double(back.size());
        double cost = capitals ? weights.switchCost : weights.wordSwitchCost;
        double score = (w + k - cost) / double(n);
        best = std::max(best, score);
        if (!mayStand || (capitals && !mayStandAsWord(front, englishOnlyCapital, knownKorean))) continue;
        if (!split || score > split->score) split = WordSplit{MixedWord{front, back, composed->text()}, score};
    }
    return {best, split};
}

bool ParticleSplitter::isHeldShiftAcronym(const std::u16string& front, const std::u16string& tail, const std::u16string& particle,
                                          const std::u16string& keys) const {
    if (!EnglishModel::acronyms().count(front) || !DubeolsikLayout::hasHeldOverCapital(keys) ||
        !all(tail, [](char16_t c) { return !isUpperCase(c) || DubeolsikLayout::isKoreanShiftKey(c); })) return false;
    return !readsAsKorean(front)
        || MixedWord::particleAgrees(particle, MixedWord::finalSoundOfAcronym(front)) != false;
}

bool ParticleSplitter::mayStandAsWord(const std::u16string& front, bool englishOnlyCapital, bool knownKorean) const {
    return englishOnlyCapital || !isAcronym(front) || (knownKorean && !spellsSeenKorean(front));
}

bool ParticleSplitter::spellsSeenKorean(const std::u16string& keys) const {
    auto composed = HangulComposer::compose(keys);
    if (!composed || !composed->strayJamo().empty()) return false;
    return all(composed->syllables(), [&](char16_t s) { return korean->knowsSyllable(s); });
}

bool ParticleSplitter::readsAsKorean(const std::u16string& keys) const {
    auto composed = HangulComposer::compose(keys);
    return composed && readsAsKorean(*composed);
}

bool ParticleSplitter::readsAsKorean(const HangulComposer::Result& composed) const {
    if (!composed.strayJamo().empty()) return false;
    return all(composed.syllables(), [&](char16_t s) { return korean->syllableLogProbability(s) > KoreanModel::UNKNOWN_SYLLABLE_LOG_P; });
}

std::optional<double> ParticleSplitter::frontScore(const std::u16string& front, bool asName, bool forKoreanParticle) const {
    auto reading = frontReading(front, asName, forKoreanParticle);
    if (!reading) return std::nullopt;
    return reading->first;
}

std::optional<std::pair<double, bool>> ParticleSplitter::frontReading(const std::u16string& front, bool asName, bool forKoreanParticle) const {
    if (front.size() < 2 || !all(front, isAsciiLetter)) return std::nullopt;
    // Capitals that are all shifted jamo in keys that spell clean Hangul are Korean typed
    // with shift (akffkRod: 말라깽, tkrlRns: 사기꾼), not an acronym or a name. So are capitals
    // in runs that each start on a Korean shift key, in two syllables or more people use:
    // Shift held on (RKFRMA, 깔끔 of 깔끔하다; rjtQNS, 것뿐). One syllable is still an acronym
    // (RNA, not 꿈), and so is one whose syllables nobody writes (TOEIC, not 썌땿).
    auto composed = HangulComposer::compose(front);
    bool held = DubeolsikLayout::capitalRunsStartOnShiftKeys(front) && composed && composed->syllables().size() >= 2
        && readsAsKorean(*composed);
    bool korean = (held || all(front, [](char16_t c) { return !isUpperCase(c) || DubeolsikLayout::isKoreanShiftKey(c); }))
        && composed && composed->strayJamo().empty();
    // A listed acronym is one at any length (WYSIWYG, FORTRAN), not only of 2 to 6 capitals.
    if (!korean && (isAcronym(front) || EnglishModel::acronyms().count(front))) return std::pair(weights.acronym, true);
    // A name scores lower the rarer its last part: macOS + 문서에서, not macOSans (Sans) + 서에서.
    if (!korean) {
        if (auto level = nameLevel(front)) return std::pair(weights.name - weights.perLevel * double(std::max(0, *level - 10)), true);
    }
    // Consonant-only two-letter acronyms and names can take Korean particles.
    if (front.size() == 2) {
        if (!forKoreanParticle || korean) return std::nullopt;
        double spelling = english.averageLogProbability(front) * 2;
        auto upper = front;
        for (auto& c : upper) if (isLowerCase(c)) c -= 0x20;
        auto noVowels = [](const std::u16string& s) { return !any(s, [](char16_t c) { return contains(u"aeiou", c); }); };
        if (all(front, isLowerCase) && noVowels(front) && EnglishModel::acronyms().count(upper))
            return std::pair(spelling - weights.unknownWord, false);
        if (asName && isUpperCase(front.front()) && all(drop(front, 1), isLowerCase) && noVowels(lowercase(front)))
            return std::pair(spelling - weights.unknownWord, false);
        return std::nullopt;
    }
    // Lowercase (or a capital at the start: a name, or the start of a sentence) needs
    // 3 letters: so + が, me + で are Japanese.
    if (front.size() < 3) return std::nullopt;
    double spelling = english.averageLogProbability(front) * double(front.size());
    auto level = english.level(front);
    if (level && *level <= EnglishModel::KNOWN_LEVEL) {
        return std::pair(std::max(spelling, weights.knownBase - weights.perLevel * *level), false);
    }
    bool name = asName && isUpperCase(front.front()) && all(drop(front, 1), isLowerCase);
    return std::pair(spelling - weights.unknownWord - (name ? 0.0 : weights.unknownFront), false);
}

std::optional<int> ParticleSplitter::nameLevel(const std::u16string& front) const {
    if (!any(drop(front, 1), isUpperCase) || !any(front, isLowerCase)) return std::nullopt;
    int last = -1;
    for (int i = int(front.size()) - 1; i >= 0; i--) if (isUpperCase(front[i])) { last = i; break; }
    if (last < 0) return std::nullopt;
    if (last == int(front.size()) - 1) {
        // Ends in capitals (macOS): the run of them is the last part.
        int start = last;
        while (start > 0 && isUpperCase(front[start - 1])) start -= 1;
        return int(front.size()) - start >= 2 ? std::optional(10) : std::nullopt;
    }
    // The last part starts at the last capital (Code of VSCode, Idm of APIdm).
    auto part = front.substr(last);
    if (part.size() < 3 || !english.isKnownWord(part)) return std::nullopt;
    return english.level(part);
}

double ParticleSplitter::koreanScore(const std::u16string& keys) const {
    return koreanScore(keys, HangulComposer::compose(keys));
}

double ParticleSplitter::koreanScore(const std::u16string& keys, const std::optional<HangulComposer::Result>& composed) const {
    if (SplittingEngine::hasEnglishOnlyCapital(keys) || !composed || keys.empty()) return NEGATIVE_INFINITY;
    auto score = korean->score(*composed, int(keys.size()));
    if (composed->strayJamo().empty() && isKoreanWordOrWordWithParticle(composed->text(), true)) {
        return std::max(score.averageLogProbability, weights.koreanWordFloor);
    }
    if (!composed->strayJamo().empty() && !composed->syllables().empty())
        return score.averageLogProbability - weights.brokenKorean / double(keys.size());
    return score.averageLogProbability;
}

double ParticleSplitter::japaneseScore(const std::u16string& keys) const {
    if (any(drop(keys, 1), isUpperCase)) return NEGATIVE_INFINITY;
    auto score = japanese ? japanese->score(keys) : std::nullopt;
    if (!score) return NEGATIVE_INFINITY;
    return score->averageLogProbability + weights.japaneseOffset;
}

std::optional<double> ParticleSplitter::rawJapaneseScore(const std::u16string& keys, const RomajiComposer::Result& composed) const {
    if (any(drop(keys, 1), isUpperCase) || !japanese || !JapaneseModel::canScoreKeys(keys)) return std::nullopt;
    return japanese->score(composed, int(keys.size()), false).averageLogProbability;
}

bool ParticleSplitter::isKoreanWordOrWordWithParticle(const std::u16string& hangul, bool allowOneSyllableNoun) const {
    if (korean->isVocabularyWord(hangul) || korean->isKnownWord(hangul)
        || (allowOneSyllableNoun && korean->isOneSyllableNoun(hangul))) return true;
    static const auto nounParticles = [] {
        auto set = coreKorean();
        for (const auto* particle : {u"처럼", u"보다", u"까지", u"부터", u"한테"}) set.erase(particle);
        return set;
    }();
    for (size_t cut = 1; cut < hangul.size(); cut++) {
        auto stem = hangul.substr(0, cut), particle = hangul.substr(cut);
        bool valid = ((korean->isVocabularyWord(stem) || korean->isKnownWord(stem)) && MixedWord::suffixes().count(particle))
            || (allowOneSyllableNoun && stem.size() == 1 && korean->isOneSyllableNoun(stem) && nounParticles.count(particle));
        if (!valid) continue;
        auto final = MixedWord::finalSound(hangul[cut - 1]);
        if (!final || MixedWord::particleAgrees(particle, *final) != false) return true;
    }
    return false;
}

const std::unordered_set<std::u16string>& ParticleSplitter::coreJapanese() {
    static const std::unordered_set<std::u16string> set = {u"で", u"に", u"を", u"は", u"が", u"の", u"と", u"も"};
    return set;
}

const std::unordered_set<std::u16string>& ParticleSplitter::coreKorean() {
    static const auto list = words(u"에 에서 에게 을 를 은 는 이 가 도 로 으로 와 과 의 만 까지 부터 랑 이랑 한테 처럼 보다");
    static const std::unordered_set<std::u16string> set(list.begin(), list.end());
    return set;
}

const std::unordered_set<std::u16string>& ParticleSplitter::afterNameParticles() {
    static const auto set = [] {
        auto s = coreKorean();
        for (const auto* p : {u"도", u"나", u"이"}) s.erase(p);
        return s;
    }();
    return set;
}

const std::unordered_set<std::u16string>& ParticleSplitter::koreanContextNameParticles() {
    static const auto set = [] {
        auto s = coreKorean();
        s.insert(u"나"); s.insert(u"이나");
        return s;
    }();
    return set;
}

bool ParticleSplitter::isAcronym(const std::u16string& front) {
    return front.size() >= 2 && front.size() <= 6 && all(front, isUpperCase);
}

} // namespace rea
