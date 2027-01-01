import SwiftUI

enum Theme {
    static let accent = Color(red: 0.48, green: 0.36, blue: 0.96)

    private static func c(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r / 255, green: g / 255, blue: b / 255) }

    static let idle = Color.primary.opacity(0.45)
    static let home = [c(123, 91, 245), c(72, 84, 200)]
    static let search = [c(0, 184, 169), c(41, 121, 255)]
    static let settings = [c(88, 101, 242), c(0, 172, 193)]
    static func colors(_ kind: Kind) -> [Color] {
        switch kind {
        case .live: return [c(255, 82, 82), c(255, 152, 0)]
        case .movie: return [c(41, 121, 255), c(0, 188, 212)]
        case .series: return [c(233, 30, 140), c(156, 39, 176)]
        }
    }
    static let palette = [home, colors(.movie), colors(.live), colors(.series), search,
                          [c(67, 160, 71), c(38, 198, 218)], [c(255, 112, 67), c(236, 64, 122)]]
}

struct DarkGlass<S: Shape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let shape: S

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(
                Glass.clear.tint(scheme == .dark ? Color.black.opacity(0.62) : Color.white.opacity(0.7)).interactive(),
                in: shape)
        } else {
            content.glass(shape)
        }
        #else
        content.glass(shape)
        #endif
    }
}

extension ToolbarContent {
    /// Drops the system's own glass behind a toolbar item, so only ours shows.
    @ToolbarContentBuilder
    func ownBackground() -> some ToolbarContent {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

struct Backdrop: View {
    @Environment(\.colorScheme) private var scheme
    var colors = Theme.home

    var body: some View {
        ZStack {
            if scheme == .dark {
                Color(red: 0.047, green: 0.047, blue: 0.063)
            } else {
                Color(red: 0.965, green: 0.965, blue: 0.976)
            }
        }
        .ignoresSafeArea()
    }
}

/// Cards rise a little under the pointer.
struct HoverLift: ViewModifier {
    @State private var over = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(over ? 1.03 : 1)
            .animation(.easeOut(duration: 0.12), value: over)
            .onHover { over = $0 }
    }
}

extension View {
    func hoverLift() -> some View { modifier(HoverLift()) }

    /// The app's one glass recipe: Liquid Glass on iOS/macOS 26, a frosted
    /// imitation below that. `tint` overrides the theme's own glass colour.
    func glass<S: Shape>(_ shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(GlassSurface(shape: shape, interactive: interactive, tint: tint))
    }
    /// Clear Liquid Glass under a fixed black tint, so posters behind never turn it pale.
    func liquidGlass<S: Shape>(_ shape: S) -> some View {
        modifier(DarkGlass(shape: shape))
    }
    func card(_ radius: CGFloat = 18) -> some View {
        glass(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// Dark glass on a dark screen, light glass on a light one, so both themes keep the same look.
struct GlassSurface<S: Shape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let shape: S
    var interactive = false
    var tint: Color?

    private var fill: Color {
        if let tint = tint { return tint }
        return scheme == .dark ? Color.black.opacity(0.45) : Color.white.opacity(0.5)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            content
                .background { shape.fill(fill.opacity(0.55)) }
                .glassEffect(glassStyle(fill, interactive), in: shape)
        } else {
            frosted(content)
        }
        #else
        frosted(content)
        #endif
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, macOS 26.0, *)
    private func glassStyle(_ tint: Color, _ interactive: Bool) -> Glass {
        let base = Glass.regular.tint(tint)
        return interactive ? base.interactive() : base
    }
    #endif

    /// The same look without the iOS 26 API: a material, the tint behind it, and a lit edge.
    @ViewBuilder
    private func frosted(_ content: Content) -> some View {
        #if os(macOS)
        content
            .background { shape.fill(Color(red: 0.17, green: 0.14, blue: 0.27).opacity(0.92)) }
            .background { shape.fill(fill) }
            .overlay { shape.stroke(.white.opacity(0.18), lineWidth: 1).allowsHitTesting(false) }
        #else
        content
            .background { shape.fill(.ultraThinMaterial) }
            .background { shape.fill(fill) }
            .overlay { shape.stroke(.white.opacity(0.18), lineWidth: 1).allowsHitTesting(false) }
        #endif
    }
}

struct RemoteImage: View {
    let url: String
    var fill = true
    var placeholder = "photo"
    /// Longest side in pixels that the picture is decoded at.
    var size = 420
    @State private var loaded: (url: String, image: CGImage)?

    var body: some View {
        Group {
            if let image = ImageCache.cached(url, size) ?? (loaded?.url == url ? loaded?.image : nil) {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                Image(systemName: placeholder).font(.title).foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            if let image = await ImageCache.load(url, size) { loaded = (url, image) }
        }
    }
}

struct Poster: View {
    @EnvironmentObject var store: Store
    let item: MediaItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.primary.opacity(0.06)
                .aspectRatio(item.kind == .live ? 1.3 : 0.67, contentMode: .fit)
                .overlay {
                    RemoteImage(url: item.image, fill: item.kind != .live, placeholder: item.kind.icon)
                        .padding(item.kind == .live ? 10 : 0)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if store.isFavorite(item) {
                        Image(systemName: "heart.fill").foregroundStyle(.pink).padding(6).glass(Circle()).padding(4)
                    }
                }
            Text(item.name).font(.caption).lineLimit(2, reservesSpace: true)
        }
        .contentShape(Rectangle())
    }
}

struct FavoriteButton: View {
    @EnvironmentObject var store: Store
    let item: MediaItem

    var body: some View {
        Button { store.toggleFavorite(item) } label: {
            Label(store.isFavorite(item) ? L("شيل من المفضلة", "Remove from favorites") : L("ضيف للمفضلة", "Add to favorites"),
                  systemImage: store.isFavorite(item) ? "heart.fill" : "heart")
        }
    }
}
