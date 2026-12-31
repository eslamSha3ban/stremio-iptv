import SwiftUI
#if os(iOS)
import PhotosUI
#endif

/// One top bar for every page: the title in the same place, the controls in the same order,
/// the same dark glass as the dock. The back chevron only shows when there is somewhere to go.
struct TopBar: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    @ObservedObject var avatar: Avatar
    let route: Route
    /// Discover refreshes only the type it has picked.
    var refreshKinds: [Kind]?

    @State private var options = false
    @State private var choosing = false
    #if os(iOS)
    @State private var picked: PhotosPickerItem?
    #endif

    var body: some View {
        #if os(iOS)
        bar
            .photosPicker(isPresented: $choosing, selection: $picked, matching: .images, photoLibrary: .shared())
            .onChange(of: picked) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) { avatar.set(data) }
                    picked = nil
                }
            }
            #if DEBUG
            .task {
                if Shot.wantsAvatarMenu {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    options = true
                }
            }
            #endif
        #else
        bar
        #endif
    }

    private var bar: some View {
        ZStack {
            Text(route.title)
                .font(.headline)
                .lineLimit(1)
                .padding(.horizontal, 84)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 14) {
                if nav.canGoBack { backButton }
                Spacer(minLength: 0)
                if route.needsRefresh { RefreshButton(kinds: refreshKinds) }
                if route.showsAccount {
                    Button { nav.go(.search) } label: { glyph("magnifyingglass") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.primary)
                        .accessibilityLabel(L("بحث", "Search"))
                    avatarButton
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 52)
        .glass(Capsule(style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 18, x: 0, y: 8)
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .confirmationDialog(L("صورتك", "Your photo"), isPresented: $options, titleVisibility: .visible) {
            Button(L("اختار صورة", "Choose a photo")) { choosing = true }
            if avatar.picture != nil {
                Button(L("شيل الصورة", "Remove photo"), role: .destructive) { avatar.remove() }
            }
            Button(L("الإعدادات", "Settings")) { nav.go(.settings) }
        }
    }

    private var backButton: some View {
        Button { nav.back() } label: { glyph("chevron.backward") }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .accessibilityLabel(L("رجوع", "Back"))
    }

    private var avatarButton: some View {
        Button { options = true } label: {
            AvatarCircle(avatar: avatar, letter: String((store.account?.username ?? "M").prefix(1)).uppercased())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("صورتك", "Your photo"))
    }

    /// The dock's own glyph treatment, so the controls read as one icon system with it.
    private func glyph(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 19, weight: .semibold))
            .frame(width: 30, height: 30)
            .contentShape(Circle())
    }
}

/// The account picture: the chosen photo, or the letter when none is set.
struct AvatarCircle: View {
    @ObservedObject var avatar: Avatar
    var letter: String
    var size: CGFloat = 30

    var body: some View {
        Group {
            if let picture = avatar.picture {
                Image(decorative: picture, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Text(letter)
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.accent.opacity(0.18))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.8) }
        .contentShape(Circle())
    }
}

/// A segmented control made of the dock's own glass: the same capsule, the same inset
/// proportions, and the same dark capsule travelling to the segment being picked.
struct GlassSegments<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String

    @Namespace private var travelling
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.self) { item in segment(item) }
        }
        .frame(height: 44)
        .glass(Capsule(style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 18, x: 0, y: 8)
    }

    private func segment(_ item: Item) -> some View {
        let selected = selection == item
        return Button {
            withAnimation(reduceMotion ? .easeInOut(duration: 0.18) : Nav.motion) { selection = item }
        } label: {
            Text(title(item))
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.55))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .background {
                    if selected { selectionPill }
                }
        }
        .buttonStyle(.plain)
        .animation(Nav.motion, value: selected)
        .accessibilityAddTraits(selected ? AccessibilityTraits.isSelected : [])
    }

    /// The dock's travelling indicator at the control's own scale: dark fill, faint glass edge.
    @ViewBuilder
    private var selectionPill: some View {
        let pill = RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(Theme.selection)
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(.white.opacity(0.10), lineWidth: 0.8)
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 3)
        if reduceMotion {
            pill
        } else {
            pill.matchedGeometryEffect(id: "segmentSelection", in: travelling)
        }
    }
}

/// The Continue watching cards. A plain HStack at a fixed height on purpose: there are only a
/// handful of cards, and a lazy row nested in a vertical scroll measured itself to nothing on
/// the first layout pass, which left the section half empty until the page was dragged.
struct ContinueRow: View {
    let items: [WatchProgress]
    var onPick: (WatchProgress) -> Void
    var onRemove: ((WatchProgress) -> Void)?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(items) { saved in
                    Button { onPick(saved) } label: { ContinueCard(saved: saved) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if let onRemove {
                                Button(L("شيل من القايمة", "Remove from list"), role: .destructive) { onRemove(saved) }
                            }
                        }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 2)
        }
        .frame(height: ContinueCard.height)
    }
}

extension Route {
    /// Pages whose content can be fetched again from the top bar.
    var needsRefresh: Bool {
        switch self {
        case .home, .library, .discover, .details, .section, .list, .grid: return true
        case .search, .settings, .prefs: return false
        }
    }

    /// The search and avatar controls belong to the four tabs.
    var showsAccount: Bool {
        switch self {
        case .home, .discover, .library, .settings: return true
        case .search, .section, .list, .details, .grid, .prefs: return false
        }
    }
}
