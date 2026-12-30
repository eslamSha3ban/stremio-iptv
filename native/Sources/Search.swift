import SwiftUI

/// Matching that ignores the differences people do not type: hamzas, taa marbuta,
/// diacritics, accents, Arabic digits, punctuation and spacing.
actor SearchEngine {
    static let shared = SearchEngine()
    private var cache: [String: String] = [:]

    static func normalize(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        for scalar in folded.unicodeScalars {
            switch scalar.value {
            case 0x064B...0x065F, 0x0670, 0x0640: continue
            case 0x0622, 0x0623, 0x0625, 0x0671: result.append("ا")
            case 0x0649, 0x0626: result.append("ي")
            case 0x0629: result.append("ه")
            case 0x0624: result.append("و")
            case 0x0660...0x0669: result.append(Unicode.Scalar(scalar.value - 0x0660 + 48)!)
            default:
                result.append(CharacterSet.alphanumerics.contains(scalar) ? scalar : " ")
            }
        }
        return String(result).split(separator: " ").joined(separator: " ")
    }

    /// Best matches first: the exact name, then names starting with the words, then the rest.
    func search(_ query: String, in items: [MediaItem]) -> [MediaItem] {
        let wanted = Self.normalize(query)
        guard !wanted.isEmpty else { return [] }
        let words = wanted.split(separator: " ").map(String.init)
        let joined = words.joined()
        var found: [(score: Int, length: Int, item: MediaItem)] = []
        for item in items {
            let name: String
            if let known = cache[item.name] { name = known }
            else {
                name = Self.normalize(item.name)
                cache[item.name] = name
            }
            let score: Int
            if name == wanted { score = 0 }
            else if name.hasPrefix(wanted) { score = 1 }
            else if words.allSatisfy({ name.hasPrefix($0) || name.contains(" " + $0) }) { score = 2 }
            else if words.allSatisfy({ name.contains($0) }) { score = 3 }
            else if joined.count > 3 && name.replacingOccurrences(of: " ", with: "").contains(joined) { score = 4 }
            else { continue }
            found.append((score, name.count, item))
        }
        return found.sorted { ($0.score, $0.length) < ($1.score, $1.length) }.map(\.item)
    }
}

struct SearchField: View {
    let prompt: String
    @Binding var text: String
    @FocusState private var focused: Bool
    var autofocus = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .glass(Capsule())
        .padding(.horizontal)
        .onAppear { if autofocus { focused = true } }
    }
}

/// Runs the search shortly after typing stops.
struct SearchResults: View {
    let items: [MediaItem]
    let query: String
    @State private var results: [MediaItem] = []
    @State private var searching = true

    var body: some View {
        Group {
            if searching && results.isEmpty { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { Grid2(items: results) }
        }
        .task(id: query + "|\(items.count)") {
            searching = true
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            let found = await SearchEngine.shared.search(query, in: items)
            if Task.isCancelled { return }
            results = found
            searching = false
        }
    }
}

struct SearchView: View {
    @EnvironmentObject var store: Store
    @State private var query = ""
    @State private var kind: Kind?

    private var items: [MediaItem] {
        (kind.map { [$0] } ?? Kind.allCases).flatMap { store.libraries[$0]?.items ?? [] }
    }

    var body: some View {
        VStack(spacing: 12) {
            SearchField(prompt: L("اسم فيلم، مسلسل أو قناة", "Movie, series or channel"), text: $query, autofocus: true)
            Picker("", selection: $kind) {
                Text(L("الكل", "All")).tag(Kind?.none)
                ForEach(Kind.allCases) { Text($0.title).tag(Kind?.some($0)) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420)
            .padding(.horizontal)
            if query.isEmpty {
                ContentUnavailableView(L("دوّر على أي حاجة", "Find anything"), systemImage: "sparkle.magnifyingglass")
            } else {
                SearchResults(items: items, query: query)
            }
            if !store.loading.isEmpty { ProgressView(L("لسه بيحمّل المحتوى…", "Still loading content…")) }
        }
        .task {
            for kind in Kind.allCases { await store.load(kind) }
        }
    }
}
