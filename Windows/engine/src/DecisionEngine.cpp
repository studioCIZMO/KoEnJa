#include "DecisionEngine.h"

#include <algorithm>
#include <cmath>
#include <limits>
#include <vector>

#include "HangulComposer.h"
#include "JapaneseSegmenter.h"
#include "Jamo.h"
#include "MixedWord.h"
#include "RomajiComposer.h"
#include "Text.h"

namespace rea {

Language sentenceLanguage(Language language) {
    switch (language) {
        case Language::ENGLISH: return Language::ENGLISH;
        case Language::KOREAN: case Language::MIXED: return Language::KOREAN;
        case Language::JAPANESE: return Language::JAPANESE;
    }
    return language;
}

std::u16string raw(Language language) {
    switch (language) {
        case Language::ENGLISH: return u"english";
        case Language::KOREAN: return u"korean";
        case Language::MIXED: return u"mixed";
        case Language::JAPANESE: return u"japanese";
    }
    return u"";
}

Language nextLanguage(Language language, const std::u16string& keys, bool japanese, std::optional<bool> splits, bool korean) {
    std::vector<Language> available;
    const std::vector<Language> order = japanese && RomajiComposer::isArrowAlone(keys)
        ? std::vector<Language>{Language::JAPANESE, Language::KOREAN, Language::ENGLISH, Language::MIXED}
        : std::vector<Language>{Language::ENGLISH, Language::MIXED, Language::KOREAN, Language::JAPANESE};
    for (auto l : order) {
        bool ok = false;
        switch (l) {
            case Language::ENGLISH: ok = true; break;
            case Language::MIXED: ok = korean && (splits ? *splits : MixedWord::split(keys).has_value()); break;
            case Language::KOREAN: ok = korean && HangulComposer::composeEachRun(keys).has_value(); break;
            case Language::JAPANESE: ok = japanese; break;
        }
        if (ok) available.push_back(l);
    }
    std::vector<Language> clean;
    for (auto l : available) {
        bool ok = true;
        if (l == Language::KOREAN) {
            auto runs = HangulComposer::composeEachRun(keys);
            ok = runs && std::all_of(runs->begin(), runs->end(), [](auto& r) { return r.strayJamo().empty() || r.isJamoAbbreviation(); });
        } else if (l == Language::JAPANESE) {
            ok = RomajiComposer::compose(keys).strayLetters == 0;
        }
        if (ok) clean.push_back(l);
    }
    std::vector<Language> cycle;
    if (clean.size() >= 2) {
        for (auto l : available) if (std::find(clean.begin(), clean.end(), l) != clean.end() || l == language) cycle.push_back(l);
    } else {
        cycle = available;
    }
    auto it = std::find(cycle.begin(), cycle.end(), language);
    if (it == cycle.end()) return cycle.empty() ? Language::ENGLISH : cycle.front();
    return cycle[(it - cycle.begin() + 1) % cycle.size()];
}

std::u16string DecisionEngine::render(const std::u16string& keys, Language language) {
    switch (language) {
        case Language::ENGLISH: return keys;
        case Language::KOREAN: {
            auto composed = HangulComposer::compose(keys);
            return composed ? composed->text() : HangulComposer::composeRuns(keys);
        }
        case Language::MIXED: {
            // The engine's own split (hello월드, github에); the particle split for engines without one.
            auto decision = decide(keys, DecisionContext{});
            if (decision.language == Language::MIXED) return decision.output;
            auto split = MixedWord::split(keys);
            return split ? split->text() : keys;
        }
        case Language::JAPANESE: return RomajiComposer::compose(keys).text;
    }
    return keys;
}

HeuristicEngine::HeuristicEngine(const EnglishModel& english, std::shared_ptr<KoreanModel> korean, const JapaneseModel* japanese)
    : english(english), korean(std::move(korean)), japanese(japanese),
      segmenter(japanese ? std::make_shared<JapaneseSegmenter>(english, *japanese) : nullptr) {}

Decision HeuristicEngine::decide(const std::u16string& keys, const DecisionContext& context) {
    // A number is a number.
    if (!keys.empty() && all(keys, isNumber)) return Decision{Language::ENGLISH, 0.99, keys, u"a number"};
    // Shift on a key that has no shifted jamo (e.g. "Hello", "API") is only ever English,
    // unless it lingers from a Korean shift key onto the next key (djEJs 어떤, dPFmf 예를) or
    // is held from one over whole Hangul (RKFRMAgkek 깔끔하다): then the scores decide.
    if (DubeolsikLayout::hasEnglishOnlyCapital(keys)) {
        return Decision{Language::ENGLISH, 0.99, keys, u"uppercase outside QWERTOP"};
    }
    // Held Shift reads as Korean over whole Hangul only. A consonant left over is the next
    // syllable on its way while typing (깔끔ㅎ of 깔끔하다), but a word that ends on one was
    // English: Colemak's GMTs (쓸ㅇ), WYSIWYGs.
    if (!context.partial && DubeolsikLayout::hasHeldOverCapital(keys)) {
        auto composed = HangulComposer::compose(keys);
        if (composed && composed->endsWithPendingConsonant()) {
            return Decision{Language::ENGLISH, 0.99, keys, u"held Shift over a stray consonant"};
        }
    }

    if (japanese && RomajiComposer::isArrowAlone(keys)) {
        return Decision{Language::JAPANESE, 0.99, RomajiComposer::compose(keys).text, u"a z arrow",
                        context.korean ? Language::KOREAN : Language::ENGLISH};
    }

    double e = english.averageLogProbability(filter(keys, isLetter));
    // A Korean shift key inside a word (wOrk → 쟤가) isn't an English capitalization.
    bool known = english.isKnownWord(keys) && !any(drop(keys, 1), [](char16_t c) {
        return isUpperCase(c) && DubeolsikLayout::isKoreanShiftKey(c);
    });
    bool rareEnglish = known && english.level(keys).value_or(0) > EnglishModel::EXTRA_LEVEL;
    if (known) {
        double floor = keys.size() >= 4 ? -1.4 : keys.size() == 3 ? -2.0 : -2.6;
        if (keys.size() == 2 && english.level(keys).value_or(99) <= 10) floor = koreanKnownFloorShort + 0.1;
        if (rareEnglish) floor -= rareWordFloorPenalty;
        e = std::max(e, floor);
    }
    if (!known && any(keys, [](char16_t c) { return !isLetter(c); })) e -= 3;

    std::optional<Language> previous, earlier;
    if (context.previousLanguage) previous = sentenceLanguage(*context.previousLanguage);
    if (context.earlierLanguage) earlier = sentenceLanguage(*context.earlierLanguage);
    bool inKoreanContext = previous == Language::KOREAN || earlier == Language::KOREAN || context.nudge == Language::KOREAN;
    auto k = context.korean ? korean->score(keys, context.partial) : std::nullopt;
    bool shiftedSingleSyllable = !known && keys.size() >= 3 && e < -2.8
        && isUpperCase(keys.front()) && DubeolsikLayout::isKoreanShiftKey(keys.front())
        && all(drop(keys, 1), isLowerCase) && k && k->composition.strayJamo().empty()
        && k->composition.syllables().size() == 1 && korean->knowsSyllable(k->composition.syllables()[0]);
    bool knownKorean = false;
    if (k && k->composition.strayJamo().empty()) {
        auto text = k->composition.text();
        knownKorean = korean->isKnownWord(text) || shiftedSingleSyllable
            || (k->composition.syllables().size() == 1 && korean->isOneSyllableNoun(text)
                && (inKoreanContext || (!known && keys.size() >= 3)))
            || (!known && (korean->isVocabularyWord(text) || korean->isKnownStem(text)));
    }
    bool onlyRareKorean = !knownKorean && !known && k && k->composition.strayJamo().empty()
        && korean->isRareVocabularyWord(k->composition.text());
    // The/To keep their capitalized English floor; Eh also spells the known Korean 또.
    if (known && !keys.empty() && isUpperCase(keys.front()) && all(drop(keys, 1), isLowerCase) && !knownKorean) {
        e = std::max(e, -1.4);
    }
    bool vocabAgainstRareEnglish = false;
    if (!knownKorean && k && k->composition.strayJamo().empty()) {
        auto text = k->composition.text();
        if (korean->isVocabularyWord(text)) {
            vocabAgainstRareEnglish = rareEnglish || (inKoreanContext && known
                && english.level(keys).value_or(0) >= EnglishModel::EXTRA_LEVEL && korean->vocabularyCount(text) >= 50);
        } else {
            vocabAgainstRareEnglish = inKoreanContext && rareEnglish && k->composition.syllables().size() >= 2
                && korean->hasAttestedBigram(text);
        }
    }
    if (k) {
        double floor = -std::numeric_limits<double>::infinity();
        if (knownKorean) {
            floor = k->composition.syllables().size() >= 2 ? koreanKnownFloorLong
                : !known && keys.size() >= 3 ? -1.65 : koreanKnownFloorShort;
        } else if (onlyRareKorean) {
            floor = -2.2;
        } else if (vocabAgainstRareEnglish) {
            floor = (k->composition.syllables().size() >= 2 ? koreanKnownFloorLong : koreanKnownFloorShort)
                - (rareEnglish ? rareWordFloorPenalty + 0.1 : 0.1);
        }
        k->averageLogProbability = std::max(k->averageLogProbability, floor);
    }

    bool inJapaneseContext = previous == Language::JAPANESE || earlier == Language::JAPANESE || context.nudge == Language::JAPANESE;
    bool chat = k && k->composition.isChat();
    auto romajiLower = lowercase(keys);
    bool allSameLetter = keys.size() >= 3 && all(romajiLower, [&](char16_t c) { return c == romajiLower.front(); });
    bool skipJapanese = (!context.partial && keys.size() == 1)
        || (!inJapaneseContext && (romajiLower == u"yi" || romajiLower == u"wu" || allSameLetter));
    bool capital = any(keys, isUpperCase);
    std::optional<JapaneseModel::Score> j;
    if (japanese && !skipJapanese && !capital && JapaneseModel::canScoreKeys(keys)) {
        if (context.partial && !known && !chat) {
            auto partialComposition = RomajiComposer::compose(keys, true);
            j = partialComposition.isOnlySokuon() ? japanese->score(keys, false)
                : japanese->score(partialComposition, int(keys.size()), true);
        } else {
            j = japanese->score(keys, false);
            if (j && j->composition.isOnlySokuon()) j.reset();
        }
    }
    // At least 3 kana are required here; githubで belongs to the particle splitter.
    std::optional<JapaneseSegmenter::Scored> segmented;
    if (j && j->composition.strayLetters > 0 && segmenter) {
        auto candidate = segmenter->scoredSegments(keys);
        if (candidate) {
            size_t kanaCount = 0;
            for (auto& segment : candidate->segments) {
                if (auto kana = std::get_if<JapaneseSegmenter::Japanese>(&segment)) kanaCount += kana->kana.size();
            }
            if (kanaCount >= 3) segmented = candidate;
        }
    }
    // Capitals inside the embedded English word keep the whole phrase eligible.
    if (!j && capital && segmenter) {
        auto s = segmenter->scoredSegments(keys);
        if (s && std::all_of(s->segments.begin(), s->segments.end(), [](auto& segment) {
                auto japanese = std::get_if<JapaneseSegmenter::Japanese>(&segment);
                return !japanese || !any(japanese->keys, isUpperCase);
            })) {
            segmented = s;
        }
    }
    std::optional<double> japaneseScore;
    if (j) japaneseScore = std::max(j->averageLogProbability, segmented ? segmented->score / double(keys.size()) : -std::numeric_limits<double>::infinity());
    else if (segmented) japaneseScore = segmented->score / double(keys.size());

    bool knownJapaneseWord = false;
    if (inJapaneseContext && j && japanese && keys.size() >= 3 && j->composition.strayLetters == 0) {
        auto finished = context.partial && !j->composition.pending.empty() ? RomajiComposer::compose(keys) : j->composition;
        if (finished.isClean()) {
            int level = known ? english.level(keys).value_or(0) : std::numeric_limits<int>::max();
            if (level > EnglishModel::EXTRA_LEVEL) knownJapaneseWord = japanese->isKnownWord(finished.text);
            else if (level > 10) knownJapaneseWord = japanese->isCommonWord(finished.text);
        }
    }

    auto isJapaneseClause = [](const std::u16string& kana) {
        return kana.ends_with(u"て") || kana.ends_with(u"で") || kana.ends_with(u"ば") || kana.starts_with(u"で");
    };
    std::vector<std::pair<Language, double>> scores;
    scores.push_back({Language::ENGLISH, e});
    if (k) scores.push_back({Language::KOREAN, k->averageLogProbability + koreanOffset});
    if (japaneseScore) {
        double ja = *japaneseScore + japaneseOffset;
        if (knownJapaneseWord) ja = std::max(ja, keys.size() >= 4 ? japaneseKnownFloorLong : japaneseKnownFloorShort);
        scores.push_back({Language::JAPANESE, ja});
    }
    auto i = std::find_if(scores.begin(), scores.end(), [&](auto& s) { return previous && s.first == *previous; });
    if (previous && i != scores.end()) {
        double bias = *previous == Language::JAPANESE ? japaneseContextBias : contextBias;
        bool knownEnglish = known && ((!knownKorean && !vocabAgainstRareEnglish && !knownJapaneseWord) || !rareEnglish);
        bool knownJapanese = knownJapaneseWord;
        if (!knownJapaneseWord && !known && j && j->composition.strayLetters == 0) {
            auto finished = context.partial ? japanese->score(keys, false) : j;
            if (finished && finished->composition.isClean()) {
                if (finished->composition.kanaCount >= japanesePhraseKana
                    && finished->averageLogProbability >= (keys.size() >= 6 ? -3.85 : japanesePhraseScore)) {
                    knownJapanese = true;
                } else if (keys.size() >= 6 && finished->composition.kanaCount == 3) {
                    knownJapanese = finished->averageLogProbability >= -2.15
                        || (finished->averageLogProbability >= -2.75 && isJapaneseClause(finished->composition.text));
                }
            }
        }
        const std::pair<Language, bool> knownIn[] = {{Language::ENGLISH, knownEnglish}, {Language::KOREAN, knownKorean}, {Language::JAPANESE, knownJapanese}};
        auto switchingLanguage = [&](Language language) {
            bool knownHere = false, knownElsewhere = false;
            for (auto [l, isKnown] : knownIn) {
                if (l == language) knownHere = isKnown;
                else if (isKnown) knownElsewhere = true;
            }
            return !knownHere && knownElsewhere;
        };
        if (switchingLanguage(*previous)) bias *= switchBiasFactor;
        auto earlierIndex = std::find_if(scores.begin(), scores.end(), [&](auto& s) { return earlier && s.first == *earlier; });
        if (earlier && earlier != previous && earlierIndex != scores.end()) {
            double earlierBias = (*earlier == Language::JAPANESE ? japaneseContextBias : contextBias) * 0.5;
            if (switchingLanguage(*earlier)) earlierBias *= switchBiasFactor;
            i->second += bias * 0.25;
            earlierIndex->second += earlierBias;
        } else {
            i->second += bias;
        }
    }
    if (context.nudge && *context.nudge != Language::MIXED) {
        auto n = std::find_if(scores.begin(), scores.end(), [&](auto& s) { return s.first == *context.nudge; });
        if (n != scores.end()) n->second += correctionBias;
    }
    std::stable_sort(scores.begin(), scores.end(), [](auto& a, auto& b) { return a.second > b.second; });

    bool coreEnglishInJapanese = inJapaneseContext && known && english.level(keys).value_or(99) <= 10
        && !(k && k->composition.strayJamo().empty());
    std::optional<double> shortRomajiInOtherLanguage;
    if (!inJapaneseContext && previous && previous != Language::JAPANESE && j) {
        auto finished = context.partial && !j->composition.pending.empty() ? RomajiComposer::compose(keys) : j->composition;
        if (finished.isClean() && finished.kanaCount <= 3 && !(japanese && japanese->isCommonWord(finished.text))) {
            bool clause = false;
            if (keys.size() >= 6 && finished.kanaCount == 3) {
                auto finishedScore = context.partial ? japanese->score(keys, false) : j;
                double raw = finishedScore ? finishedScore->averageLogProbability : -std::numeric_limits<double>::infinity();
                clause = raw >= -2.15 || isJapaneseClause(finished.text);
            }
            if (!clause) shortRomajiInOtherLanguage = previous == Language::ENGLISH ? 1.0 : 0.25;
        }
    }
    auto englishIndex = std::find_if(scores.begin(), scores.end(), [](auto& s) { return s.first == Language::ENGLISH; }) - scores.begin();
    if (scores[0].first == Language::JAPANESE && englishIndex < long(scores.size())) {
        double gap = scores[0].second - scores[englishIndex].second;
        if ((coreEnglishInJapanese && gap < 0.6) || (known && !inJapaneseContext && gap < englishWordProtection)
            || (shortRomajiInOtherLanguage && gap < *shortRomajiInOtherLanguage)) {
            std::swap(scores[0], scores[englishIndex]);
        }
    }

    auto [language, best] = scores[0];
    std::optional<std::pair<Language, double>> runnerUp;
    if (scores.size() > 1) runnerUp = scores[1];
    double margin = best - (runnerUp ? runnerUp->second : best - 5);
    double confidence = 1 / (1 + std::exp(-margin * 2));
    std::u16string output = keys;
    if (language == Language::KOREAN && k) output = k->composition.text();
    if (language == Language::JAPANESE) {
        if (segmented) output = JapaneseSegmenter::text(segmented->segments);
        else if (j) output = j->composition.text;
    }
    std::u16string detail;
    for (auto& [l, score] : scores) {
        if (!detail.empty()) detail += u" ";
        detail += raw(l).substr(0, 2) + format("=%.2f", score);
    }
    return Decision{language, confidence, output,
                    detail + (known ? u" (dict)" : u"") + format(" margin=%+.2f", margin),
                    runnerUp ? std::optional(runnerUp->first) : std::nullopt};
}

} // namespace rea
