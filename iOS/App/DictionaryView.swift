import SeamtypeCore
import SwiftUI

/// 사전: the engine's user dictionary (SharedDictionary), the words the keyboard learned from
/// corrections and the ones added here. Search, add (+), delete by swipe or several at once.
struct DictionaryView: View {
    enum Filter: CaseIterable {
        case all, learned, added
        var title: LocalizedStringKey { [.all: "모두", .learned: "자동 추가", .added: "직접 추가"][self]! }
        var icon: String? { [.learned: "sparkle", .added: "pencil"][self] }
    }

    @State private var entries: [UserDictionary.Entry] = []
    /// dictionary.json is there but can't be read: nothing is listed, and nothing written.
    @State private var unreadable = false
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var adding = false
    @Environment(\.scenePhase) private var scenePhase

    /// What the list shows: words added by hand, and learned ones that decide (corrected twice;
    /// one corrected once only nudges and may go again). Newest last, as in the file.
    static func listed(_ entries: [UserDictionary.Entry]) -> [UserDictionary.Entry] {
        entries.filter { $0.source == .user || $0.wins }
    }

    private var shown: [UserDictionary.Entry] {
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        return entries.reversed().filter { entry in
            (filter == .all || (filter == .learned) == (entry.source == .learned))
                && (query.isEmpty || SharedDictionary.display(entry).lowercased().contains(query) || entry.keys.lowercased().contains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Title("사전")
                Spacer()
                if selecting {
                    Button(role: .destructive) { remove(selection) } label: { Text("삭제 (\(selection.count))") }
                        .disabled(selection.isEmpty).accessibilityIdentifier("deleteSelected")
                }
                if !entries.isEmpty {
                    Button(selecting ? "완료" : "선택") { selecting.toggle(); selection = [] }.padding(.leading, 12)
                }
            }
            .tint(Theme.leaf)
            HStack(spacing: 8) {
                ForEach(Filter.allCases, id: \.self) { item in
                    Button { filter = item } label: {
                        HStack(spacing: 4) {
                            if let icon = item.icon { Image(systemName: icon).font(.caption2.weight(.bold)) }
                            Text(item.title).lineLimit(1)
                        }
                        .font(.subheadline).padding(.horizontal, 13).padding(.vertical, 7)
                        .foregroundStyle(filter == item ? Theme.paper : Theme.ink)
                        .background(filter == item ? Theme.ink : Theme.card, in: Capsule())
                        .overlay(Capsule().stroke(filter == item ? Theme.ink : Theme.line))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(filter == item ? .isSelected : [])
                }
            }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
                TextField("검색", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.dim) }
                        .accessibilityLabel(Text("지우기"))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
            list
        }
        .padding(.horizontal, 20).padding(.top, 20)
        .page()
        .overlay(alignment: .bottomTrailing) {
            Button { adding = true } label: {
                Image(systemName: "plus").font(.title2.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 56, height: 56).background(Theme.green, in: Circle())
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
            }
            .accessibilityLabel(Text("단어 추가")).accessibilityIdentifier("addWord")
            .padding(.trailing, 22).padding(.bottom, 84)
        }
        .sheet(isPresented: $adding) {
            AddWordView { entry in
                SharedDictionary.update { $0.add(entry) }
                read(SharedDictionary.load()) // what is in the file, also when the write failed
                adding = false
            }
        }
        .onAppear { read(SharedDictionary.load()) }
        .onChange(of: scenePhase) { if $0 == .active { read(SharedDictionary.load()) } }
    }

    @ViewBuilder private var list: some View {
        let shown = shown
        if shown.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if unreadable {
                    Text("사전 파일을 읽을 수 없습니다.")
                } else if entries.isEmpty {
                    Text("아직 단어가 없습니다. + 를 눌러 단어를 넣거나, 키보드의 한あA 키로 같은 단어를 두 번 고치면 여기에 쌓입니다.")
                    Text("키보드가 배운 단어는 한영일의 전체 접근 허용이 켜져 있어야 여기에 보이고, 여기서 넣은 단어도 그래야 키보드에 적용됩니다.")
                } else {
                    Text("찾는 단어가 없습니다.")
                }
            }
            .font(.footnote).foregroundStyle(Theme.dim).card()
            Spacer(minLength: 0)
        } else {
            List {
                ForEach(shown) { entry in
                    HStack {
                        WordRow(entry: entry)
                        if selecting {
                            Image(systemName: selection.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selection.contains(entry.id) ? Theme.leaf : Theme.dim)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if selecting { selection.formSymmetricDifference([entry.id]) } }
                    .accessibilityAddTraits(selecting && selection.contains(entry.id) ? .isSelected : [])
                    // One card around the rows, as tall as they are: the first and last row round it off.
                    .listRowBackground(Theme.card.clipShape(Corners(
                        corners: [entry.id == shown.first?.id ? [.topLeft, .topRight] : [], entry.id == shown.last?.id ? [.bottomLeft, .bottomRight] : []])))
                    .listRowSeparatorTint(Theme.line)
                    .listRowSeparator(.hidden, edges: entry.id == shown.last?.id ? (entry.id == shown.first?.id ? .all : .bottom) : (entry.id == shown.first?.id ? .top : []))
                }
                .onDelete { offsets in remove(Set(offsets.map { shown[$0].id })) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .barSpace()
        }
    }

    private func read(_ dictionary: UserDictionary?) {
        unreadable = dictionary == nil
        entries = Self.listed(dictionary?.entries ?? [])
    }

    private func remove(_ ids: Set<String>) {
        SharedDictionary.update { dictionary in ids.forEach { dictionary.remove($0) } }
        read(SharedDictionary.load())
        selection = []
        if entries.isEmpty { selecting = false }
    }
}

/// A rectangle with only some corners rounded (the card's radius).
private struct Corners: Shape {
    let corners: UIRectCorner
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: corners, cornerRadii: CGSize(width: 18, height: 18)).cgPath)
    }
}

/// A word written as it should come out. Hangul and Latin letters say their own keys; a
/// Japanese word is given by its romaji, shown as the kana it types.
struct AddWordView: View {
    let add: (UserDictionary.Entry) -> Void
    @State private var word = ""
    @State private var japanese = false
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss

    private var entry: UserDictionary.Entry? { SharedDictionary.entry(for: word, japanese: japanese) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("언어", selection: $japanese) {
                        Text("한국어 · 영어").tag(false)
                        Text("일본어").tag(true)
                    }
                    .pickerStyle(.segmented)
                    TextField(japanese ? "로마자 (예: shinjuku)" as LocalizedStringKey : "단어 (예: 깃허브, CIZMO)", text: $word)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($typing).accessibilityIdentifier("wordField")
                } footer: {
                    Text(japanese ? "일본어 단어는 치는 로마자로 넣습니다. 이 글자들은 항상 일본어로 입력됩니다." as LocalizedStringKey
                         : "한글이나 영문 글자로 된 한 단어를 넣습니다. 이 단어는 항상 그 언어로 입력됩니다.")
                }
                if let entry, let language = entry.language {
                    Section("이렇게 입력됩니다") {
                        HStack {
                            Text(verbatim: UserDictionary.reading(entry.keys, as: language))
                            Spacer()
                            Text(verbatim: entry.keys).font(.callout.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                } else if !word.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section { Text("글자만으로 된 한 단어여야 합니다.").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("단어 추가")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("추가") { entry.map(add) }.disabled(entry == nil).accessibilityIdentifier("confirmAddWord")
                }
            }
            .tint(Theme.leaf)
            .onAppear { typing = true }
        }
    }
}
