import SwiftUI

/// 설정: what used to be one long form, by group, each on a page of its own.
struct SettingsView: View {
    enum Page: Hashable { case languages, input, suggestions, shape, feedback, shortcuts, typoHelp, slipLog, guide, about }

    @State private var preferences = LanguagePreferences.load()
    /// For the rows' summaries, as of the last time this page came up.
    @State private var shortcutCount = 0
    @State private var shapeIsDefault = true

    var body: some View {
        NavigationStack {
            List {
                Section("키보드") {
                    row("주 사용 언어", .languages, detail: Text(verbatim: preferences.order.map(\.mark).joined(separator: " · ")))
                    row("입력 옵션", .input)
                    row("추천과 교정", .suggestions)
                    row("키보드 모양", .shape, detail: shapeIsDefault ? Text("기본") : nil)
                    row("진동과 소리", .feedback)
                }
                Section("개인 설정") {
                    row("텍스트 단축어", .shortcuts, detail: shortcutCount > 0 ? Text(verbatim: "\(shortcutCount)") : nil)
                    row("오타 도움", .typoHelp)
                    row("오타 기록", .slipLog)
                }
                Section("지원") {
                    row("키보드 켜는 법", .guide)
                    row("개인정보 · 라이선스", .about)
                }
            }
            .themedList()
            .navigationTitle("설정")
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .languages: LanguageSettings(preferences: $preferences)
                case .input: InputSettings(preferences: $preferences)
                case .suggestions: SuggestionSettings(preferences: $preferences)
                case .shape: ShapeSettings()
                case .feedback: FeedbackSettings()
                case .shortcuts: ShortcutSettings()
                case .typoHelp: TypoSettings(preferences: $preferences)
                case .slipLog: SlipLogView()
                case .guide: ScrollView { GuideView().padding(20) }.barSpace().page().navigationBarTitleDisplayMode(.inline)
                case .about: AboutView()
                }
            }
            .onChange(of: preferences) { $0.save() }
            .onAppear {
                shortcutCount = Shortcuts.load().count
                shapeIsDefault = KeyShape.load() == KeyShape()
            }
        }
        .tint(Theme.leaf)
    }

    private func row(_ title: LocalizedStringKey, _ page: Page, detail: Text? = nil) -> some View {
        NavigationLink(value: page) {
            HStack {
                Text(title).foregroundStyle(Theme.ink)
                Spacer()
                detail?.foregroundStyle(Theme.dim)
            }
        }
        .listRowBackground(Theme.card)
        .accessibilityIdentifier("settings.\(page)") // the label has the summary in it
    }
}

struct LanguageSettings: View {
    @Binding var preferences: LanguagePreferences
    @State private var choosingSetup = false

    var body: some View {
        Form {
            Section {
                ForEach(Array(preferences.order.enumerated()), id: \.element) { rank, language in
                    HStack {
                        Text("\(rank + 1)").foregroundStyle(.secondary).monospacedDigit()
                        Text(language.name)
                    }
                    .deleteDisabled(language == .english)
                }
                .onMove { preferences.order.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { preferences.order.remove(atOffsets: $0) }
                ForEach(LanguagePreferences.Language.allCases.filter { !preferences.order.contains($0) }) { language in
                    Button("\(language.name) 추가", systemImage: "plus.circle") { preferences.order.append(language) }
                }
                Button("주 사용 환경 다시 고르기") { choosingSetup = true }
            } footer: {
                Text("위에 있는 언어일수록 애매한 단어(go → 해)가 그 언어로 입력됩니다. 영어는 항상 켜져 있습니다.")
            }
            .listRowBackground(Theme.card)
            .environment(\.editMode, .constant(.active))
        }
        .themedList()
        .navigationTitle("주 사용 언어")
        .sheet(isPresented: $choosingSetup) {
            SetupView(order: preferences.order) { order in
                preferences.order = order
                choosingSetup = false
            }
        }
    }
}

struct InputSettings: View {
    @Binding var preferences: LanguagePreferences

    var body: some View {
        Form {
            Section {
                Toggle("Return은 입력 중인 단어만 확정", isOn: $preferences.returnConfirmsOnly)
                Toggle("일본어 뒤 숫자를 전각으로 (１２３)", isOn: $preferences.fullWidthDigits)
                Toggle("일본어 뒤 스페이스를 전각으로", isOn: $preferences.fullWidthSpace)
                Toggle("일본어 라이브 변환", isOn: $preferences.liveConversion)
            } footer: {
                Text("Mac용 Seamtype과 같은 옵션입니다. 라이브 변환을 켜면 치는 동안 한자로 바뀌고, 끄면 위쪽 막대에서 한자를 고릅니다.")
            }
            .listRowBackground(Theme.card)
            Section {
                Toggle("장음 키 (ー)", isOn: $preferences.longVowelKey)
            } footer: {
                Text("L 옆에 장음 키를 두어 글자 줄의 배치와 크기가 iPhone의 일본어 로마지 키보드와 같아집니다.")
            }
            .listRowBackground(Theme.card)
        }
        .themedList()
        .navigationTitle("입력 옵션")
    }
}

struct SuggestionSettings: View {
    @Binding var preferences: LanguagePreferences

    var body: some View {
        Form {
            Section {
                Toggle("추천 단어", isOn: $preferences.suggestions)
                Toggle("자동 고침", isOn: $preferences.autocorrect)
                Toggle("가장자리 터치 보정", isOn: $preferences.touchCorrection)
                Toggle("다음 단어 예측 (일본어)", isOn: $preferences.nextWords)
            } footer: {
                Text("키를 칠 때마다 계산합니다. 입력이 느리게 느껴지면 꺼 보세요. 끈 기능은 계산하지 않고, 추천 단어와 자동 고침을 둘 다 끄면 맞춤법 사전도 읽지 않습니다.")
            }
            .listRowBackground(Theme.card)
            Section {
                Toggle("내 사전 사용", isOn: $preferences.dictionary)
            } footer: {
                Text("끄면 키보드가 사전 탭의 단어를 읽지도 찾지도 않고, 새로 배우지도 않습니다. 단어는 지워지지 않고 다시 켜면 돌아옵니다.")
            }
            .listRowBackground(Theme.card)
        }
        .themedList()
        .navigationTitle("추천과 교정")
    }
}

struct TypoSettings: View {
    @Binding var preferences: LanguagePreferences

    var body: some View {
        Form {
            Section {
                Toggle("주변 키 후보", isOn: $preferences.nearbyKeys)
                Toggle("내 터치에 맞추기", isOn: $preferences.adaptToTouch)
                Toggle("위로 쓸어 기호 입력", isOn: $preferences.swipeSymbols)
                Button("터치 학습 지우기", role: .destructive) { TouchCalibration.clear() }
            } footer: {
                Text("주변 키 후보: 옆 키 쪽을 누른 단어에 그 키로 만든 단어를 후보로 보여 줍니다(자동으로 바꾸지는 않습니다). 내 터치에 맞추기: 고른 후보로 키마다 내가 누르는 위치를 배웁니다. 스페이스를 누른 채 좌우로 밀면 커서가 움직입니다.")
            }
            .listRowBackground(Theme.card)
        }
        .themedList()
        .navigationTitle("오타 도움")
    }
}

struct FeedbackSettings: View {
    @AppStorage(KeyFeedback.soundKey, store: LanguagePreferences.defaults) private var sound = true
    @AppStorage(KeyFeedback.hapticsKey, store: LanguagePreferences.defaults) private var haptics = true

    var body: some View {
        Form {
            Section {
                Toggle("키 소리", isOn: $sound)
                Toggle("햅틱", isOn: $haptics)
            } footer: {
                Text("소리는 무음 모드에서 나지 않습니다. 햅틱은 전체 접근 허용이 필요합니다.")
            }
            .listRowBackground(Theme.card)
        }
        .themedList()
        .navigationTitle("진동과 소리")
    }
}

struct ShapeSettings: View {
    @State private var shape = KeyShape.load()

    var body: some View {
        Form {
            Section {
                ForEach(KeyShape.settings, id: \.key) { setting in
                    let (lo, hi, step) = setting.range
                    VStack(alignment: .leading) {
                        let value = shape[keyPath: setting.path]
                        Text("\(NSLocalizedString(Self.shapeNames[setting.key]!, comment: ""))  \(["kbHeight", "kbSideKeys"].contains(setting.key) ? String(format: "×%.2f", value) : String(format: "%.0f pt", value))")
                        Slider(value: Binding(get: { shape[keyPath: setting.path] }, set: {
                            shape[keyPath: setting.path] = $0
                            LanguagePreferences.defaults?.set($0, forKey: setting.key)
                        }), in: lo...hi, step: step)
                    }
                }
                VStack(alignment: .leading) {
                    Text("색  \(shape.hue.map { "\(Int($0))°" } ?? String(localized: "기본"))")
                    // 0: the system keyboard's grays; then every 10° of hue
                    Slider(value: Binding(get: { shape.hue.map { $0 / 10 + 1 } ?? 0 }, set: {
                        shape.hue = $0 < 0.5 ? nil : ($0.rounded() - 1) * 10
                        LanguagePreferences.defaults?.set(shape.hue ?? -1, forKey: KeyShape.hueKey)
                    }), in: 0...36, step: 1)
                }
                Button("모양 기본값으로") { KeyShape.reset(); shape = KeyShape() }
            } footer: {
                Text("키보드를 다음에 열 때 바뀝니다.")
            }
            .listRowBackground(Theme.card)
        }
        .themedList()
        .navigationTitle("키보드 모양")
    }

    private static let shapeNames = ["kbHeight": "키 높이", "kbBottom": "아래 여백", "kbGap": "키 간격",
                                     "kbRowGap": "줄 간격", "kbRadius": "모서리", "kbSideKeys": "Shift·삭제 키 폭"]
}

struct ShortcutSettings: View {
    @State private var shortcuts = Shortcuts.load().map { Shortcut(keys: $0.keys, phrase: $0.phrase) }
    @State private var newKeys = ""
    @State private var newPhrase = ""

    struct Shortcut: Hashable { var keys, phrase: String }

    var body: some View {
        Form {
            Section {
                ForEach(shortcuts, id: \.self) { s in
                    HStack { Text(s.keys).monospaced(); Spacer(); Text(s.phrase).foregroundStyle(.secondary).lineLimit(1) }
                }
                .onDelete { shortcuts.remove(atOffsets: $0); saveShortcuts() }
                TextField("줄임말 (예: brb)", text: $newKeys)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("문구 (예: Be right back)", text: $newPhrase)
                Button("추가") {
                    let keys = newKeys.trimmingCharacters(in: .whitespaces).lowercased()
                    shortcuts.removeAll { $0.keys == keys }
                    shortcuts.append(Shortcut(keys: keys, phrase: newPhrase))
                    saveShortcuts()
                    (newKeys, newPhrase) = ("", "")
                }
                .disabled(!Shortcuts.isValid(newKeys.trimmingCharacters(in: .whitespaces).lowercased()) || newPhrase.trimmingCharacters(in: .whitespaces).isEmpty)
            } footer: {
                Text("줄임말을 치면 문구가 후보 맨 앞에 나옵니다. 줄임말은 영문 소문자 32자까지입니다. iOS 설정의 텍스트 대치도 그대로 쓸 수 있습니다.")
            }
            .listRowBackground(Theme.card)
        }
        .themedList()
        .navigationTitle("텍스트 단축어")
    }

    private func saveShortcuts() { Shortcuts.save(shortcuts.map { ($0.keys, $0.phrase) }) }
}

struct AboutView: View {
    private static let licenses = Bundle.main.url(forResource: "Licenses", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        Form {
            Section("개인정보") {
                Text("입력한 내용은 기기 밖으로 보내지 않습니다. 입력한 단어는 개수만 세고, 사전과 오타 기록은 이 기기에만 저장됩니다. 암호 칸의 입력은 세지도 기록하지도 않습니다.")
                    .font(.subheadline)
            }
            .listRowBackground(Theme.card)
            Section {
                NavigationLink("오픈소스 라이선스") {
                    ScrollView {
                        Text(Self.licenses).font(.caption.monospaced()).textSelection(.enabled).padding()
                    }
                    .barSpace()
                    .navigationTitle("오픈소스 라이선스")
                }
            }
            .listRowBackground(Theme.card)
        }
        .themedList()
        .navigationTitle("개인정보 · 라이선스")
    }
}

/// What the keyboard corrected (SlipLog), which keys get mistyped for which on top, to read or
/// share: the field feedback for tuning the touch areas without a debug build.
struct SlipLogView: View {
    @State private var text = SlipLog.read()
    @State private var fixes = PersonalFixes.load()
    @State private var clearing = false

    var body: some View {
        List {
            if !fixes.isEmpty {
                Section {
                    ForEach(fixes, id: \.wrong) { f in
                        HStack {
                            Text("\(f.wrong) → \(f.right)").monospaced()
                            Spacer()
                            Text(f.count >= PersonalFixes.minCount ? "\(f.count)" : "\(f.count)/\(PersonalFixes.minCount)").foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        offsets.map { fixes[$0].wrong }.forEach { PersonalFixes.remove(wrong: $0) }
                        fixes = PersonalFixes.load()
                    }
                } header: {
                    Text("내가 고친 단어")
                } footer: {
                    Text("지우고 다시 친 단어를 키 단위로 기억합니다. 같은 단어를 두 번 고치면 그다음부터 스페이스가 그 단어로 바꾸고 후보에도 먼저 나옵니다. 왼쪽으로 밀어 지울 수 있습니다.")
                }
            }
            let summary = SlipLog.summary(text)
            if !summary.isEmpty {
                Section("자주 빗나간 키") {
                    ForEach(summary.prefix(12), id: \.pair) { row in
                        HStack { Text(row.pair).monospaced(); Spacer(); Text("\(row.count)").foregroundStyle(.secondary) }
                    }
                }
            }
            Section {
                if text.isEmpty {
                    Text("아직 기록이 없습니다. 글자를 지우고 옆 키로 다시 치거나, 후보를 고르거나, 자동 고침이 일어나면 여기에 쌓입니다. 며칠을 써도 비어 있으면 설정에서 한영일의 전체 접근 허용을 껐다가 다시 켜 보세요.").foregroundStyle(.secondary)
                } else {
                    Text(text.split(separator: "\n").suffix(300).joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                }
            } header: {
                Text("기록")
            } footer: {
                Text("이 기기에만 저장되며, 공유 버튼을 눌러야 보내집니다. 암호 칸의 입력은 기록하지 않습니다.")
            }
        }
        .themedList()
        .navigationTitle("오타 기록")
        .toolbar {
            if let url = SlipLog.url, !text.isEmpty {
                ShareLink(item: url) { Label("공유", systemImage: "square.and.arrow.up") }
            }
            Button("비우기", role: .destructive) { clearing = true }
        }
        // The list on top (내가 고친 단어) is not the log: "비우기" asks which, so a clear that left
        // the learned words on screen doesn't read as one that did nothing.
        .confirmationDialog("무엇을 지울까요?", isPresented: $clearing, titleVisibility: .visible) {
            Button("오타 기록만 비우기", role: .destructive) { SlipLog.clear(); text = SlipLog.read() }
            Button("고친 단어까지 모두 지우기", role: .destructive) {
                SlipLog.clear(); PersonalFixes.save([]); PersonalFixes.clearVetoes()
                text = SlipLog.read(); fixes = PersonalFixes.load()
            }
        }
        .refreshable { text = SlipLog.read(); fixes = PersonalFixes.load() }
    }
}
