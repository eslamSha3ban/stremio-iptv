import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The Stremio palette: a near-black canvas, soft grey surfaces, one purple accent.
/// Every colour is a pair, so the light theme keeps working.
enum Theme {
    static let accent = Color(red: 0.478, green: 0.353, blue: 0.973)   // #7A5AF8

    static let bg = dual(0x0A0A0C, 0xF3F3F6)
    static let surface = dual(0x15151A, 0xFFFFFF)
    static let raised = dual(0x1D1D23, 0xFFFFFF)
    static let dockFill = dual(0x1A1A20, 0xFBFBFD)
    static let line = dual(0x2A2A31, 0xE4E4EA)
    static let dimText = dual(0x8E8E98, 0x6E6E78)

    static func dual(_ dark: UInt32, _ light: UInt32) -> Color {
        #if canImport(UIKit)
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? rgb(dark) : rgb(light)
        })
        #else
        return rgb(dark)
        #endif
    }

    #if canImport(UIKit)
    static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    #else
    static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }
    #endif

    // Tints kept for the pages that colour themselves by content type.
    static let home = [accent, Color(red: 0.33, green: 0.22, blue: 0.85)]
    static let search = [Color(red: 0.24, green: 0.42, blue: 0.95), accent]
    static let settings = [Color(red: 0.36, green: 0.35, blue: 0.95), Color(red: 0.16, green: 0.55, blue: 0.85)]
    static func colors(_ kind: Kind) -> [Color] {
        switch kind {
        case .live: return [Color(red: 0.95, green: 0.32, blue: 0.36), Color(red: 0.90, green: 0.53, blue: 0.15)]
        case .movie: return [Color(red: 0.24, green: 0.47, blue: 0.95), accent]
        case .series: return [Color(red: 0.72, green: 0.25, blue: 0.85), accent]
        }
    }
    static let palette = [home, colors(.movie), colors(.live), colors(.series), search,
                          [Color(red: 0.24, green: 0.62, blue: 0.42), Color(red: 0.15, green: 0.60, blue: 0.68)],
                          [Color(red: 0.93, green: 0.42, blue: 0.29), Color(red: 0.85, green: 0.25, blue: 0.50)]]
}

struct Backdrop: View {
    var colors = Theme.home

    var body: some View {
        Theme.bg.ignoresSafeArea()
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
        background(Theme.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct RemoteImage: View {
    let url: String
    var fill = true
    var placeholder = "photo"
    /// Longest side in pixels that the picture is decoded at.
    var size = 420
    /// Only used by the stand-in artwork of the screenshot build.
    var title = ""
    @State private var loaded: (url: String, image: CGImage)?

    var body: some View {
        Group {
            if url.hasPrefix("shot://") {
                ShotArt(seed: url, title: title)
            } else if let image = ImageCache.cached(url, size) ?? (loaded?.url == url ? loaded?.image : nil) {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                Image(systemName: placeholder).font(.title).foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            guard !url.hasPrefix("shot://") else { return }
            if let image = await ImageCache.load(url, size) { loaded = (url, image) }
        }
    }
}

/// Stand-in artwork, so the screenshot build shows the shape of a poster without a server.
/// Nothing in the app the user installs ever asks for a `shot://` picture.
struct ShotArt: View {
    let seed: String
    var title = ""

    private var hue: Double {
        var value = 5381
        for byte in seed.utf8 { value = (value &* 33) &+ Int(byte) }
        return Double(abs(value) % 360) / 360
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hue: hue, saturation: 0.52, brightness: 0.58),
                                    Color(hue: (hue + 0.10).truncatingRemainder(dividingBy: 1),
                                          saturation: 0.72, brightness: 0.28)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if !title.isEmpty {
                Text(title)
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(.white.opacity(0.92))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .minimumScaleFactor(0.6)
                    .padding(10)
            }
        }
    }
}

/// A card: the poster only, rounded, landscape for channels and portrait for films.
struct Poster: View {
    @EnvironmentObject var store: Store
    let item: MediaItem
    var width: CGFloat

    private var ratio: CGFloat { item.kind == .live ? 16.0 / 9.0 : 2.0 / 3.0 }

    var body: some View {
        RemoteImage(url: item.image, fill: true, placeholder: item.kind.icon,
                    size: Int(width * 3), title: item.name)
            .frame(width: width, height: width / ratio)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.line.opacity(0.55), lineWidth: 0.6)
            }
            .overlay(alignment: .topTrailing) {
                if store.isFavorite(item) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(Circle().fill(Theme.accent))
                        .padding(7)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct FavoriteButton: View {
    @EnvironmentObject var store: Store
    let item: MediaItem

    var body: some View {
        Button { store.toggleFavorite(item) } label: {
            Label(store.isFavorite(item) ? L("شيل من المفضلة", "Remove from library") : L("ضيف للمكتبة", "Add to library"),
                  systemImage: store.isFavorite(item) ? "heart.fill" : "heart")
        }
    }
}
