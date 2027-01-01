import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if os(iOS)
import PhotosUI
#endif

/// The bar every page carries: the controls sit bare on the background, nothing wraps them.
/// A tab shows the logo on the leading side; a pushed page shows a back chevron instead.
struct TopBar: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    @EnvironmentObject var avatar: Avatar
    /// Shown instead of the route title, when a page wants its own wording.
    var title: String? = nil
    /// When set, a share button takes the trailing side (the channel page).
    var share: String? = nil

    @State private var options = false
    @State private var choosing = false
    #if os(iOS)
    @State private var picked: PhotosPickerItem?
    #endif

    private var route: Route { nav.route }
    private var pushed: Bool { nav.canGoBack }
    private var showsTitle: Bool {
        if case .prefs = route { return false }
        return true
    }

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
            if showsTitle {
                Text(title ?? route.title)
                    .font(.system(size: 18, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 96)
                    .accessibilityAddTraits(.isHeader)
            }
            HStack(spacing: 10) {
                if pushed { backButton } else { logoButton }
                Spacer(minLength: 0)
                if let share {
                    ShareLink(item: share) { circle("square.and.arrow.up") }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("مشاركة", "Share"))
                }
                if !pushed {
                    circleButton("magnifyingglass") { nav.go(.search) }
                        .accessibilityLabel(L("بحث", "Search"))
                    avatarButton
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
        .confirmationDialog(L("صورتك", "Your photo"), isPresented: $options, titleVisibility: .visible) {
            Button(L("اختار صورة", "Choose a photo")) { choosing = true }
            if avatar.picture != nil {
                Button(L("شيل الصورة", "Remove photo"), role: .destructive) { avatar.remove() }
            }
            Button(L("الإعدادات", "Settings")) { nav.go(.settings) }
        }
    }

    private var backButton: some View {
        circleButton("chevron.backward") { nav.back() }
            .accessibilityLabel(L("رجوع", "Back"))
    }

    /// The app's own mark, in a plain circle.
    private var logoButton: some View {
        Button { nav.select(.home) } label: {
            AppLogo(size: 24)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Theme.raised))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Madar")
    }

    private var avatarButton: some View {
        Button { options = true } label: {
            AvatarCircle(avatar: avatar, letter: String((store.account?.username ?? "M").prefix(1)).uppercased())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("صورتك", "Your photo"))
    }

    private func circleButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { circle(name) }
            .buttonStyle(.plain)
    }

    private func circle(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .background(Circle().fill(Theme.raised))
            .overlay(Circle().strokeBorder(Theme.line.opacity(0.55), lineWidth: 0.6))
            .contentShape(Circle())
    }
}

/// The app icon when the system hands it over, a drawn mark otherwise.
struct AppLogo: View {
    var size: CGFloat = 24
    @State private var icon: UIImage?

    var body: some View {
        #if os(iOS)
        Group {
            if let icon {
                Image(uiImage: icon).resizable().aspectRatio(contentMode: .fit)
            } else {
                LogoMark(size: size)
            }
        }
        .onAppear { if icon == nil { icon = UIImage(named: "AppIcon") } }
        #else
        LogoMark(size: size)
        #endif
    }
}

/// A purple play tile, drawn so the bar never depends on an asset being there.
struct LogoMark: View {
    var size: CGFloat = 24

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.45, blue: 1.0), Theme.accent],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: size * 0.4, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: size * 0.03)
            }
    }
}

/// The floating capsule at the bottom. Four items, the selected one purple in icon and label,
/// with no shape behind it.
struct Dock: View {
    @EnvironmentObject var nav: Nav

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Route.tabs, id: \.self) { tab in
                Button { nav.select(tab) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.dockIcon)
                            .font(.system(size: 21, weight: .regular))
                        Text(tab.title)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(nav.tab == tab ? Theme.accent : Theme.dimText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .background(Capsule(style: .continuous).fill(Theme.dockFill))
        .overlay(Capsule(style: .continuous).strokeBorder(Theme.line.opacity(0.7), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 18, x: 0, y: 8)
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
    }
}

/// The dark rounded capsule beside a rail's title.
struct SeeAllButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(L("الكل", "See All"))
                Image(systemName: "chevron.forward").font(.system(size: 11, weight: .bold))
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(Capsule(style: .continuous).fill(Theme.raised))
            .overlay(Capsule(style: .continuous).strokeBorder(Theme.line.opacity(0.6), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A dark capsule with a chevron, for the Discover row.
struct DropdownCapsule: View {
    let title: String
    let open: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(Capsule(style: .continuous).fill(Theme.raised))
            .overlay(Capsule(style: .continuous).strokeBorder(Theme.line.opacity(0.7), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A small rounded label, used for genres and for the "Live" badge.
struct Chip: View {
    let text: String
    var tint: Color?

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(tint == nil ? Color.primary : .white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(tint ?? Theme.raised))
            .overlay(Capsule().strokeBorder(Theme.line.opacity(tint == nil ? 0.7 : 0), lineWidth: 1))
    }
}

/// Reads a view's frame in the window, so a play can start from the button that was tapped.
struct FrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

extension View {
    func readFrame(_ onChange: @escaping (CGRect) -> Void) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: FrameKey.self, value: proxy.frame(in: .global))
        })
        .onPreferenceChange(FrameKey.self) { onChange($0) }
    }
}
