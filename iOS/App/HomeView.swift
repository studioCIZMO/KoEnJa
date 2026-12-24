import SeamtypeCore
import SwiftUI

/// 홈: how much was typed with the keyboard and the newest words of the dictionary. Until the
/// keyboard is on, the guide to turning it on lies over it.
struct HomeView: View {
    @Binding var tab: AppTab
    /// The guide was closed with ✕; it stays under 설정 › 키보드 켜는 법.
    @AppStorage("guideDismissed") private var guideDismissed = false
    @State private var keyboardOn = keyboardIsOn
    /// The keyboard saved nothing for three days (KeyboardSaved), as of the last time the app came to the front.
    @State private var keyboardStale = false
    @State private var counts: [LanguagePreferences.Language: Int] = [:]
    @State private var words: [UserDictionary.Entry] = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if keyboardStale {
                    Label("키보드가 최근 3일 동안 아무것도 저장하지 않았습니다. 그동안 한영일을 썼다면 설정에서 한영일의 전체 접근 허용을 껐다가 다시 켜 주세요. 저장되지 않는 동안에는 터치 학습과 고친 단어가 남지 않습니다.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Theme.orange).card()
                }
                if !keyboardOn && !guideDismissed {
                    GuideView { guideDismissed = true }
                } else {
                    summary
                }
            }
            .padding(.horizontal, 20).padding(.top, 20)
        }
        .barSpace()
        .page()
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { if $0 == .active { refresh() } }
    }

    private func refresh() {
        keyboardOn = keyboardIsOn
        keyboardStale = KeyboardSaved.isStale
        counts = Dictionary(uniqueKeysWithValues: LanguagePreferences.Language.allCases.map { ($0, WordCounts.count($0)) })
        words = Array(DictionaryView.listed(SharedDictionary.load()?.entries ?? []).suffix(5).reversed())
    }

    @ViewBuilder private var summary: some View {
        Title("한영일")
        Text("잘 사용하고 계신가요?").foregroundStyle(Theme.dim)
        VStack(alignment: .leading, spacing: 6) {
            Text("지금까지 입력한 단어").font(.subheadline).foregroundStyle(Theme.dim)
            Text(verbatim: counts.values.reduce(0, +).formatted()).font(.system(size: 44, weight: .heavy)).foregroundStyle(Theme.ink)
                .minimumScaleFactor(0.5).lineLimit(1)
            HStack(spacing: 8) {
                ForEach([LanguagePreferences.Language.korean, .japanese, .english]) { language in
                    VStack(spacing: 2) {
                        Text(verbatim: (counts[language] ?? 0).formatted(.number.notation(.compactName))).font(.headline)
                        Text(language.name).font(.caption).foregroundStyle(Theme.dim)
                    }
                    .foregroundStyle(Theme.ink).frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .card()
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("사전").font(.headline).foregroundStyle(Theme.ink)
                Spacer()
                Button { tab = .dictionary } label: { Text("모두 보기 ›").font(.subheadline).foregroundStyle(Theme.dim) }
                    .accessibilityIdentifier("allWords")
            }
            .padding(.bottom, 8)
            if words.isEmpty {
                Text("아직 단어가 없습니다. 사전에서 단어를 넣거나, 한あA 키로 같은 단어를 두 번 고치면 여기에 쌓입니다.")
                    .font(.footnote).foregroundStyle(Theme.dim)
            }
            ForEach(words) { entry in
                Divider().overlay(Theme.line)
                WordRow(entry: entry, tag: true).padding(.vertical, 11)
            }
        }
        .card()
    }
}

/// A word of the dictionary: ✦ learned by the keyboard, ✎ added by hand.
struct WordRow: View {
    let entry: UserDictionary.Entry
    var tag = false
    private var learned: Bool { entry.source == .learned }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: entry.source == .learned ? "sparkle" : "pencil").font(.footnote.weight(.bold))
                .foregroundStyle(Theme.leaf).frame(width: 20)
                .accessibilityLabel(Text(learned ? "자동 추가" as LocalizedStringKey : "직접 추가"))
            Text(verbatim: SharedDictionary.display(entry)).foregroundStyle(Theme.ink)
            Spacer()
            if tag { Text(learned ? "자동" as LocalizedStringKey : "직접").font(.caption).foregroundStyle(Theme.dim).accessibilityHidden(true) }
        }
    }
}

/// 연습: a field to try the keyboard in, and words to follow with the keys that type them.
struct PracticeView: View {
    @State private var text = ""
    @State private var example: TypingExample?
    @FocusState private var trying: Bool
    private let languages = LanguagePreferences.load().order

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Title("연습")
                    Spacer()
                    // The tab bar waits under the keyboard: this brings it back.
                    if trying { Button("완료") { trying = false }.tint(Theme.leaf).accessibilityIdentifier("doneTyping") }
                }
                TextField("dkssudgktpdy / hello / kanjihenkan", text: $text, axis: .vertical)
                    .accessibilityIdentifier("tryField")
                    .focused($trying)
                    .font(.title3).tint(Theme.leaf).foregroundStyle(Theme.ink)
                    .padding(.vertical, 10)
                    .overlay(alignment: .bottom) { Theme.leaf.frame(height: 2) }
                Text("따라 쳐 보기").font(.footnote).foregroundStyle(Theme.dim).padding(.top, 10)
                Chips {
                    ForEach(TypingExample.all.filter { languages.contains($0.language) }, id: \.self) { item in
                        Button { example = item; trying = true } label: {
                            Text(verbatim: item.text).font(.subheadline).foregroundStyle(Theme.ink)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(Theme.mint, in: Capsule())
                                .overlay(Capsule().stroke(example == item ? Theme.leaf : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let example {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("이렇게 치세요").font(.footnote).foregroundStyle(Theme.dim)
                        Text(verbatim: example.keys).font(.title3.monospaced()).foregroundStyle(Theme.ink).textSelection(.enabled)
                    }
                    .card(padding: 14)
                    .accessibilityElement(children: .combine).accessibilityIdentifier("exampleKeys")
                }
            }
            .padding(.horizontal, 20).padding(.top, 20)
        }
        .scrollDismissesKeyboard(.interactively)
        .barSpace()
        .page()
        .onAppear { trying = RootView.focusTry }
    }
}

/// Chips that wrap onto the next line.
struct Chips: Layout {
    var spacing: CGFloat = 8

    private func rows(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width { (x, y, rowHeight) = (0, y + rowHeight + spacing, 0) }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            (x, rowHeight) = (x + size.width + spacing, max(rowHeight, size.height))
        }
        return (frames, y + rowHeight)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        return CGSize(width: proposal.width ?? 0, height: rows(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, rows(subviews, width: bounds.width).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(width: min(frame.width, bounds.width), height: frame.height))
        }
    }
}
