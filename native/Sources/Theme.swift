import SwiftUI

enum Theme {
    static let accent = Color(red: 0.48, green: 0.36, blue: 0.96)

    private static func c(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r / 255, green: g / 255, blue: b / 255) }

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

struct Backdrop: View {
    var colors = Theme.home

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.08, green: 0.08, blue: 0.19), Color(red: 0.03, green: 0.04, blue: 0.09)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [colors[0].opacity(0.22), .clear], center: .topTrailing, startRadius: 0, endRadius: 560)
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

    /// Liquid Glass on iOS/macOS 26; a frosted, lit-edge imitation on older systems.
    @ViewBuilder
    func glass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            #if os(macOS)
            self
                .background { shape.fill(Color(red: 0.17, green: 0.14, blue: 0.27).opacity(0.92)) }
                .overlay { shape.stroke(.white.opacity(0.18), lineWidth: 1).allowsHitTesting(false) }
            #else
            self
                .background { shape.fill(.ultraThinMaterial) }
                .overlay { shape.stroke(.white.opacity(0.18), lineWidth: 1).allowsHitTesting(false) }
            #endif
        }
    }
    func card(_ radius: CGFloat = 18) -> some View {
        glass(RoundedRectangle(cornerRadius: radius, style: .continuous))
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
            Color.white.opacity(0.06)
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
