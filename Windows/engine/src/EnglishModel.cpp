#include "EnglishModel.h"

#include <algorithm>
#include <cmath>

#include "Resources.h"
#include "Text.h"

namespace rea {

WordList::WordList(std::vector<std::u16string> words) : sorted(std::move(words)) {
    std::sort(sorted.begin(), sorted.end());
    sorted.erase(std::unique(sorted.begin(), sorted.end()), sorted.end());
}

int WordList::indexOf(std::u16string_view word) const {
    auto it = std::lower_bound(sorted.begin(), sorted.end(), word);
    return it != sorted.end() && *it == word ? int(it - sorted.begin()) : -1;
}

static std::u16string withoutApostrophes(const std::u16string& s) { return filter(s, [](char16_t c) { return c != u'\''; }); }

static WordList makeWords(const std::unordered_map<std::u16string, int>& levels) {
    std::vector<std::u16string> keys;
    keys.reserve(levels.size());
    for (auto& [word, _] : levels) keys.push_back(word);
    return WordList(std::move(keys));
}

static const std::unordered_set<std::u16string>& contractionPossessives() {
    static const std::unordered_set<std::u16string> set = {
        u"it's", u"let's", u"that's", u"what's", u"who's", u"where's", u"there's", u"here's", u"how's", u"he's", u"she's", u"one's",
    };
    return set;
}

static std::pair<std::unordered_map<std::u16string, int>, std::unordered_map<std::u16string, int>>
wordLevels(const std::unordered_map<std::u16string, int>& raw) {
    std::unordered_map<std::u16string, int> levels, apostrophe;
    levels.reserve(raw.size() * 2);
    auto add = [](auto& map, const auto& word, int level) {
        auto old = map.find(word);
        map[word] = old == map.end() ? level : std::min(old->second, level);
    };
    for (auto& [rawWord, level] : raw) {
        auto lower = lowercase(rawWord);
        auto word = withoutApostrophes(lower);
        if (word.empty() || !all(word, isAsciiLetter)) continue;
        int plainLevel = level;
        if (lower.find(u'\'') != std::u16string::npos) {
            add(apostrophe, lower, level);
            if (endsWith(lower, u"'s") && !contractionPossessives().count(lower)) plainLevel = std::max(level, EnglishModel::KNOWN_LEVEL);
        }
        if (word.size() > 2 || EnglishModel::shortWords().count(word)) add(levels, word, plainLevel);
    }
    return {std::move(levels), std::move(apostrophe)};
}

EnglishModel::EnglishModel(const std::unordered_map<std::u16string, int>& raw, const std::vector<std::u16string>* spelling,
                           const std::vector<std::u16string>& extraWords)
    : words(std::vector<std::u16string>{}) {
    const int n = SYMBOLS;
    auto [levels, apostrophes] = wordLevels(raw);
    // Keep original stem levels only where extra words override them.
    std::unordered_map<std::u16string, int> extra;
    for (auto& word : extraWords) {
        auto lower = lowercase(word);
        extra[lower] = everydayTechWords().count(lower) ? COMMON_LEVEL : EXTRA_LEVEL;
    }
    auto [extras, extraApostrophes] = wordLevels(extra);
    for (auto& [word, target] : extras) {
        auto old = levels.find(word);
        stemLevels[word] = old == levels.end() ? std::nullopt : std::optional(old->second);
        levels[word] = old == levels.end() ? target : std::min(old->second, target);
    }
    for (auto& [word, target] : extraApostrophes) {
        auto old = apostrophes.find(word);
        apostrophes[word] = old == apostrophes.end() ? target : std::min(old->second, target);
    }
    apostropheLevels = std::move(apostrophes);
    auto train = [&](const std::u16string& word) {
        if (word.empty() || !all(word, isAsciiLetter)) return;
        int a = 0, b = 0, c = 0;
        auto step = [&](int d) {
            int bc = b * n + c;
            trigrams[bc * n + d] += 1.0f;
            contexts[bc] += 1.0f;
            int abc = a * n * n + bc;
            fourgrams[abc * n + d] += 1.0f;
            fourContexts[abc] += 1.0f;
            a = b; b = c; c = d;
        };
        for (char16_t ch : lowercase(word)) step(ch - u'a' + 1);
        step(0);
    };
    if (spelling) for (auto& word : *spelling) train(word);
    else for (auto& [word, _] : levels) train(word);
    words = makeWords(levels);
    this->levels.assign(words.size(), 0);
    for (auto& [word, level] : levels) this->levels[words.indexOf(word)] = (signed char)level;
}

std::optional<int> EnglishModel::levelOf(std::u16string_view word) const {
    int i = words.indexOf(word);
    if (i < 0) return std::nullopt;
    return int(levels[i]);
}

double EnglishModel::averageLogProbability(const std::u16string& token) const {
    const int n = SYMBOLS;
    int a = 0, b = 0, c = 0, letters = 0;
    bool hasUpper = false;
    double total3 = 0.0, total4 = 0.0;
    auto step = [&](int d) {
        int bc = b * n + c;
        float p3 = (trigrams[bc * n + d] + smoothing) / (contexts[bc] + smoothing * float(n));
        total3 += std::log(double(p3));
        int abc = a * n * n + bc;
        float p4 = (fourgrams[abc * n + d] + smoothing) / (fourContexts[abc] + smoothing * float(n));
        total4 += std::log(double(p4));
        a = b; b = c; c = d;
    };
    for (char16_t ch : token) {
        if (ch >= u'a' && ch <= u'z') { letters++; step(ch - u'a' + 1); }
        else if (ch >= u'A' && ch <= u'Z') { hasUpper = true; letters++; step(ch - u'A' + 1); }
    }
    if (letters <= 1) return -10.0;
    step(0);
    double avg3 = total3 / double(letters + 1);
    if (letters < 5 || hasUpper) return avg3;
    double avg4 = total4 / double(letters + 1);
    return avg3 + std::clamp(0.35 * (avg4 - avg3), -0.25, 0.25);
}

std::optional<int> EnglishModel::level(const std::u16string& token) const {
    const auto lower = lowercase(token);
    if (lower.find(u'\'') != std::u16string::npos) {
        if (endsWith(lower, u"'s") && !contractionPossessives().count(lower)) {
            auto stem = dropLast(lower, 2);
            if (stem.size() >= 2 && stem.find(u'\'') == std::u16string::npos) {
                auto stemLevel = level(stem);
                auto exactLevel = apostropheLevels.find(lower);
                if (stemLevel && exactLevel != apostropheLevels.end()) return std::min(*stemLevel, exactLevel->second);
                if (stemLevel) return stemLevel;
            }
        }
        auto exact = apostropheLevels.find(lower);
        if (exact != apostropheLevels.end()) return exact->second;
    }
    const auto lowered = withoutApostrophes(lower);
    const std::u16string_view w = lowered;
    if (auto l = levelOf(w)) return l;
    bool matched = false;
    // SCOWL lists the inflections of its words, so a guessed one counts only for a stem the
    // list itself ranks above its rarest known level: thru (50, and 35 only as one of
    // [commonWords]) + s is no word, and thrus is 소견.
    auto consider = [&](std::u16string_view stem) {
        // REA: stemLevels holds only the words [commonWords] changed.
        auto listed = stemLevels.find(std::u16string(stem));
        auto l = listed != stemLevels.end() ? listed->second : levelOf(stem);
        if (l && *l < KNOWN_LEVEL) matched = true;
    };
    // Stems of 3+ letters: ths isn't the+s, ehs isn't eh+s.
    for (std::u16string_view suffix : {u"es", u"ed", u"ing", u"er", u"ers", u"est"}) {
        if (w.size() <= suffix.size() + 2 || !w.ends_with(suffix)) continue;
        auto stem = w.substr(0, w.size() - suffix.size());
        consider(stem);
        consider(std::u16string(stem) + u"e");
        // running → run, stopped → stop
        if (stem.size() >= 2 && stem[stem.size() - 2] == stem.back()) consider(stem.substr(0, stem.size() - 1));
    }
    // Only vowel-initial suffixes restore silent e or undo a doubled consonant.
    for (std::u16string_view suffix : {u"s", u"ly"}) {
        if (w.size() > suffix.size() + 2 && w.ends_with(suffix)) consider(w.substr(0, w.size() - suffix.size()));
    }
    // stories → story, denied → deny, heavier → heavy
    for (std::u16string_view suffix : {u"ies", u"ied", u"ier", u"iest", u"iers"}) {
        if (w.size() > suffix.size() + 1 && w.ends_with(suffix)) consider(std::u16string(w.substr(0, w.size() - suffix.size())) + u"y");
    }
    return matched ? std::optional(KNOWN_LEVEL) : std::nullopt;
}

bool EnglishModel::isKnownWord(const std::u16string& token) const {
    auto l = level(token);
    return l && *l <= KNOWN_LEVEL;
}

bool EnglishModel::isCommonWord(const std::u16string& token) const {
    auto l = level(token);
    return l && *l <= COMMON_LEVEL;
}

const EnglishModel& EnglishModel::shared() {
    static const EnglishModel model = load(spellingListPath());
    return model;
}

std::optional<std::filesystem::path> EnglishModel::spellingListPath() {
    std::error_code error;
    if (!Resources::directory.empty() && std::filesystem::is_regular_file(Resources::directory / SPELLING_LIST, error)) {
        return Resources::directory / SPELLING_LIST;
    }
#ifdef _WIN32
    return std::nullopt;
#else
    return SPELLING_LIST_PATH;
#endif
}

EnglishModel EnglishModel::load(const std::optional<std::filesystem::path>& spellingPath) {
    std::unordered_map<std::u16string, int> levels;
    if (auto lines = Resources::lines("english_words.txt")) {
        for (auto& line : *lines) {
            auto tab = line.find(u'\t');
            if (tab == std::u16string::npos || line.find(u'\t', tab + 1) != std::u16string::npos) continue;
            if (auto level = toInt(line.substr(tab + 1))) levels[line.substr(0, tab)] = *level;
        }
    }
    // REA: the extra words go in in the constructor, not into a copy of the 119k-word list.
    auto lines = spellingPath ? Resources::fileLines(*spellingPath) : std::nullopt;
    if (!lines) return EnglishModel(levels, nullptr, commonWords());
    std::vector<std::u16string> spelling;
    spelling.reserve(lines->size() + commonWords().size());
    for (auto& line : *lines) spelling.push_back(lowercase(line));
    spelling.insert(spelling.end(), commonWords().begin(), commonWords().end());
    return EnglishModel(levels, &spelling, commonWords());
}

const std::unordered_set<std::u16string>& EnglishModel::acronyms() {
    static const auto set = [] {
        auto lines = Resources::lines("english_acronyms.txt");
        if (!lines) fprintf(stderr, "KoEnJa: English acronym list missing\n");
        return lines ? std::unordered_set<std::u16string>(lines->begin(), lines->end()) : std::unordered_set<std::u16string>();
    }();
    return set;
}

const std::unordered_set<std::u16string>& EnglishModel::shortWords() {
    static const auto list = rea::words(uR"(
        a i ad ah am an as at aw ax be by do eh go ha he hi hm if in is it lo ma me mo my no of oh ok on or ow ox pa
        pc so to tv uh um up us we ya ye yo id ex vs ai ui ux os js ts
    )");
    static const std::unordered_set<std::u16string> set(list.begin(), list.end());
    return set;
}

const std::unordered_set<std::u16string>& EnglishModel::everydayTechWords() {
    static const auto list = rea::words(uR"(
        api apis app apps cli css git github html http https json npm pdf pkg sql ssh url urls usb wifi www xml yaml zsh
    )");
    static const std::unordered_set<std::u16string> set(list.begin(), list.end());
    return set;
}

const std::vector<std::u16string>& EnglishModel::commonWords() {
    static const auto list = rea::words(uR"(
        ok okay hi hey yeah yep nope lol omg btw thx thanks pls please email emails app apps api apis url urls
        http https www github git commit push pull merge branch repo json yaml xml html css js ts swift python java
        kotlin rust golang npm yarn pnpm node react vue svelte docker kubernetes ios macos android iphone ipad mac wifi bluetooth usb
        login logout signup username password online offline website blog vlog youtube google slack notion figma
        debug deploy refactor config backend frontend database cache server client async await todo todos ai llm gpt
        claude chatgpt laptop smartphone selfie emoji internet podcast startup dev devs devops ui ux
        cli sdk cpu gpu ram ssd pdf pkg csv sql jwt oauth cors grpc wasm zig bun deno vite linux ubuntu nginx redis
        postgres mysql sqlite aws gcp azure vercel supabase sudo ssh zsh gps aka nasa gdp araso mojo keychain
        wanna gonna gotta kinda sorta outta lemme gimme dunno yeah yup nah ain cuz tho thru hiya kiddo sayin
        goin doin nothin somethin y'all ya yo hey oi aye
        wouldn couldn shouldn didn doesn isn wasn weren hasn haven hadn needn mustn aren mightn
        makeup brooklyn shakespeare einstein techno pesto americano cosmo promo chemo garde
        kanji kana romaji hiragana katakana ramen sushi sensei tofu karaoke origami tsunami
    )");
    return list;
}

} // namespace rea
