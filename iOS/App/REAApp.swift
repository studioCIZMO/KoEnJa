import SwiftUI

@main
struct REAApp: App {
    var body: some Scene {
        WindowGroup { RootView() }
    }
}

/// The plan's colors (docs/design/app-mockup.html): cream paper, dark green, an orange selected tab.
enum Theme {
    private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        func ui(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        }
        return Color(UIColor { $0.userInterfaceStyle == .dark ? ui(dark) : ui(light) })
    }
    static let paper = color(0xf6f3ea, 0x101714)
    static let card = color(0xfffdf6, 0x1b2521)
    static let ink = color(0x16211d, 0xf6f3ea)
    static let line = color(0xe4dfd0, 0x2f3b36)
    /// Filled buttons and badges (white text on top).
    static let green = color(0x1f4a3d, 0x2f6b58)
    /// Green as a foreground: icons and the cursor.
    static let leaf = color(0x1f4a3d, 0x9fd0bb)
    static let mint = color(0xdcebd2, 0x2a3b33)
    static let dim = color(0x7b8079, 0x9aa39d)
    static let orange = Color(red: 0xe8 / 255, green: 0x67 / 255, blue: 0x2c / 255)
    /// The intro's own dark page, the same in light and dark mode.
    static let night = Color(red: 0x16 / 255, green: 0x21 / 255, blue: 0x1d / 255)
    static let cream = Color(red: 0xf6 / 255, green: 0xf3 / 255, blue: 0xea / 255)
}

extension View {
    /// A card of the mockup.
    func card(padding: CGFloat = 16) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line))
    }

    /// Room at the bottom of a scrolling screen for the floating tab bar.
    func barSpace() -> some View { safeAreaInset(edge: .bottom) { Color.clear.frame(height: 76) } }

    /// A screen's own page: a scroll view on paper, not wider than a phone on iPad.
    func page() -> some View {
        frame(maxWidth: 600).frame(maxWidth: .infinity).background(Theme.paper.ignoresSafeArea())
    }

    /// A List or Form on paper with the mockup's cards for rows.
    func themedList() -> some View {
        scrollContentBackground(.hidden).background(Theme.paper.ignoresSafeArea()).scrollDismissesKeyboard(.interactively).barSpace()
    }
}

struct Title: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text).font(.largeTitle.weight(.heavy)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
    }
}

/// The wide button at the end of a card or a page.
struct WideButton: ButtonStyle {
    var fill = Theme.green, text = Color.white
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(text)
            .frame(maxWidth: .infinity).padding(.vertical, 15)
            .background(fill.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 14))
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case home, dictionary, practice, settings
    var id: String { rawValue }
    var title: LocalizedStringKey { ["home": "홈", "dictionary": "사전", "practice": "연습", "settings": "설정"][rawValue]! }
    var icon: String { ["home": "house.fill", "dictionary": "character.book.closed.fill", "practice": "keyboard", "settings": "gearshape.fill"][rawValue]! }
}

/// The first run (intro, then the setup choice) and after it the four tabs under a floating bar.
struct RootView: View {
    /// `-focusTry` (debug launches): opens the keyboard in the try field, for screenshots and typing tests.
    static let focusTry = ProcessInfo.processInfo.arguments.contains("-focusTry")

    private enum Stage { case intro, setup, tabs }
    /// `-firstRun` (debug launches): the intro and the guide again, for screenshots (UITests/AppShots).
    /// `introDone` lives in the app's own defaults: the App Group's can outlive a delete and reinstall.
    @State private var stage: Stage = {
        if ProcessInfo.processInfo.arguments.contains("-firstRun") {
            for key in ["guideDismissed", "introDone"] { UserDefaults.standard.removeObject(forKey: key) }
        }
        return UserDefaults.standard.bool(forKey: "introDone") ? .tabs : .intro
    }()
    @State private var tab: AppTab = RootView.focusTry ? .practice : .home
    @State private var keyboardUp = false

    var body: some View {
        switch stage {
        case .intro: IntroView { stage = .setup }
        case .setup:
            SetupView(order: LanguagePreferences.isConfigured ? LanguagePreferences.load().order : LanguagePreferences.presets[0].order) { order in
                var preferences = LanguagePreferences.load()
                preferences.order = order
                preferences.save()
                UserDefaults.standard.set(true, forKey: "introDone")
                stage = .tabs
            }
        case .tabs:
            Group {
                switch tab {
                case .home: HomeView(tab: $tab)
                case .dictionary: DictionaryView()
                case .practice: PracticeView()
                case .settings: SettingsView()
                }
            }
            // Under the keyboard the bar would ride up over the page: it waits below instead.
            .overlay(alignment: .bottom) { if !keyboardUp { TabBar(tab: $tab) } }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        }
    }
}

/// The menu that is always up: a pill over the page, the tab shown in orange.
struct TabBar: View {
    @Binding var tab: AppTab

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppTab.allCases) { item in
                Button { tab = item } label: {
                    VStack(spacing: 2) {
                        Image(systemName: item.icon).font(.system(size: 17, weight: .semibold))
                        Text(item.title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity).frame(minHeight: 48)
                    .foregroundStyle(tab == item ? Color.white : Theme.dim)
                    .background(tab == item ? Theme.orange : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tab.\(item.rawValue)")
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Theme.card.opacity(0.96), in: Capsule())
        .overlay(Capsule().stroke(Theme.line))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 6)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(maxWidth: 420)
        .padding(.horizontal, 16).padding(.bottom, 6)
    }
}

// MARK: - First run

/// Once, before anything is set up: what the keyboard does, typed out in place of a video.
struct IntroView: View {
    let start: () -> Void
    /// Keys and what they become; one after another, over and over.
    static let demo = TypingExample.all.prefix(3).map { ($0.keys, $0.text) }
    /// Ticks a line stays after its word came out, and the three before they start again.
    private static let hold = 5, rest = 14
    @State private var tick = 0
    @Environment(\.accessibilityReduceMotion) private var still
    private let timer = Timer.publish(every: 0.11, on: .main, in: .common).autoconnect()

    /// How many keys of line `index` are typed at `tick`, or nil once its word is out.
    private func typed(_ index: Int) -> Int? {
        let before = Self.demo.prefix(index).reduce(0) { $0 + $1.0.count + Self.hold }
        let count = tick - before
        return still || count > Self.demo[index].0.count ? nil : max(count, 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            Text(verbatim: "한영일\n韓英日").font(.system(size: 24, weight: .black)).multilineTextAlignment(.center)
                .foregroundStyle(Theme.night).frame(width: 96, height: 96)
                .background(Theme.cream, in: RoundedRectangle(cornerRadius: 22))
                .accessibilityLabel(Text(verbatim: "한영일"))
            Text("한국어 · 영어 · 일본어를\n전환 없이 한 자판으로").font(.title2.weight(.heavy)).multilineTextAlignment(.center)
                .padding(.top, 28)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(Self.demo.enumerated()), id: \.offset) { index, line in
                    let count = typed(index)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: String(line.0.prefix(count ?? line.0.count)) + (count == nil || count == 0 ? "" : "▏"))
                            .font(.callout.monospaced()).foregroundStyle(Color(red: 0.62, green: 0.70, blue: 0.66))
                        Text(verbatim: line.1).font(.title3.weight(.bold)).opacity(count == nil ? 1 : 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                }
            }
            .padding(18)
            .background(Color(red: 0x22 / 255, green: 0x31 / 255, blue: 0x2b / 255), in: RoundedRectangle(cornerRadius: 18))
            .padding(.top, 28)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: Self.demo.map { "\($0.0) → \($0.1)" }.joined(separator: ", ")))
            Spacer(minLength: 24)
            Button("시작하기", action: start).buttonStyle(WideButton(fill: Theme.cream, text: Theme.night))
        }
        .foregroundStyle(Theme.cream)
        .padding(24)
        .frame(maxWidth: 520).frame(maxWidth: .infinity)
        .background(Theme.night.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onReceive(timer) { _ in
            let end = Self.demo.reduce(0) { $0 + $1.0.count + Self.hold } + Self.rest
            tick = tick >= end ? 0 : tick + 1
        }
    }
}

/// "주로 어떻게 입력하나요?": the usual setups; the order can be fine-tuned in the settings afterwards.
/// The first run's second page, and the settings' "다시 고르기" sheet.
struct SetupView: View {
    @State var order: [LanguagePreferences.Language]
    let done: ([LanguagePreferences.Language]) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Title("주로 어떻게 입력하나요?").padding(.top, 28)
                Text("나중에 설정에서 바꿀 수 있습니다.").foregroundStyle(Theme.dim).padding(.bottom, 6)
                ForEach(LanguagePreferences.presets, id: \.title) { preset in
                    let chosen = preset.order == order
                    Button { order = preset.order } label: {
                        HStack {
                            Text(preset.title).font(.headline).foregroundStyle(Theme.ink)
                            Spacer()
                            if chosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.leaf) }
                        }
                        .card()
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(chosen ? Theme.leaf : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
                Button("다음") { done(order) }.buttonStyle(WideButton()).padding(.top, 14)
            }
            .padding(.horizontal, 20).padding(.bottom, 24)
        }
        .page()
    }
}

// MARK: - Turning the keyboard on

/// iOS lists the keyboards added in AppleKeyboards.
var keyboardIsOn: Bool {
    (UserDefaults.standard.array(forKey: "AppleKeyboards") as? [String])?.contains { $0.hasPrefix("com.cizmo.koenja.keyboard") } ?? false
}

/// "한영일 키보드 켜기": three steps and the way into Settings, with the system's own screens one
/// tap further. Over the home page until the keyboard is on or it is closed (`close`), and under
/// 설정 › 키보드 켜는 법 for good.
struct GuideView: View {
    var close: (() -> Void)?
    @State private var detailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Title("한영일 키보드 켜기")
                Spacer()
                if let close {
                    Button(action: close) {
                        Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Theme.ink)
                            .frame(width: 32, height: 32).background(Theme.ink.opacity(0.1), in: Circle())
                    }
                    .accessibilityLabel(Text("닫기")).accessibilityIdentifier("closeGuide")
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                step(1, "설정에서 한영일 키보드를 켜세요", "키보드 → 한영일")
                step(2, "전체 접근 허용을 켜세요", "언어 설정·단축어·사전·진동에 필요합니다. 입력한 내용은 어디로도 보내지 않습니다.")
                step(3, "🌐 키를 길게 눌러 한영일 선택", "아무 입력 칸에서")
                Button { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) } label: {
                    Label("설정 열기", systemImage: "gearshape.fill")
                }
                .buttonStyle(WideButton())
                .accessibilityIdentifier("openSettings")
            }
            .card()
            VStack(alignment: .leading, spacing: 14) {
                Button { withAnimation { detailed.toggle() } } label: {
                    HStack {
                        Text("조금 더 상세한 설정 방법").font(.headline).foregroundStyle(Theme.ink)
                        Spacer()
                        Image(systemName: detailed ? "chevron.up" : "chevron.down").foregroundStyle(Theme.dim)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if detailed {
                    shot("1. 위의 「설정 열기」를 누르고 「키보드」로 들어갑니다.", image: 1)
                    shot("2. 한영일과 전체 접근 허용을 켭니다.", image: 2)
                    shot("3. 확인 창에서 허용을 누릅니다. 전체 접근 허용은 이 앱의 언어 설정을 키보드가 읽는 데 필요하고, 입력한 내용은 어디로도 보내지 않습니다.")
                    shot("4. 아무 입력 칸에서 🌐 키를 길게 눌러 한영일을 고릅니다.")
                }
            }
            .card()
        }
    }

    private func step(_ number: Int, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: "\(number)").font(.footnote.weight(.bold)).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(Theme.green, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.bold)).foregroundStyle(Theme.ink)
                Text(detail).font(.footnote).foregroundStyle(Theme.dim)
            }
        }
    }

    /// A step with the system's screen for it, captured in the app's language (UITests/SetupShots).
    private func shot(_ text: LocalizedStringKey, image: Int? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.subheadline).foregroundStyle(Theme.ink)
            let language = Bundle.main.preferredLocalizations.first ?? "en"
            if let image, let shot = UIImage(named: "setup_\(image)_\(language)") ?? UIImage(named: "setup_\(image)_en") {
                Image(uiImage: shot).resizable().scaledToFit().frame(maxWidth: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}
