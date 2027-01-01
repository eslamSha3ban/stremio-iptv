import SwiftUI
#if os(iOS)
import UIKit
import AVFoundation

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientations: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        if UIDevice.current.userInterfaceIdiom == .pad { Self.orientations = .all }
        Self.applyDirection(UserDefaults.standard.string(forKey: "lang") ?? "ar")
        return true
    }
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientations
    }

    /// UIKit takes its direction from the app's bundle (Arabic), not from the language picked
    /// inside the app, which left the back arrow pointing the wrong way in English.
    static func applyDirection(_ language: String) {
        let english = language == "en"
        let attribute: UISemanticContentAttribute = english ? .forceLeftToRight : .forceRightToLeft
        UIView.appearance().semanticContentAttribute = attribute
        UINavigationBar.appearance().semanticContentAttribute = attribute
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                window.traitOverrides.layoutDirection = english ? .leftToRight : .rightToLeft
                window.semanticContentAttribute = attribute
            }
        }
    }

    /// Rotates the screen from code, so it works even with the system rotation lock on.
    static func rotate(to mask: UIInterfaceOrientationMask) {
        orientations = mask
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}
#endif

@main
struct MadarApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #endif
    @StateObject private var store = Store()
    @AppStorage("theme") private var theme = "dark"

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(theme == "light" ? .light : .dark)
                .tint(Theme.accent)
                .fontDesign(.rounded)
                #if os(macOS)
                .frame(minWidth: 900, minHeight: 600)
                #endif
        }
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        #endif
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var phase
    @AppStorage("lang") private var language = "ar"
    #if os(macOS)
    @StateObject private var updater = Updater()
    #endif
    private let ticker = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    var body: some View {
        content
            // Rebuild every screen when the language changes.
            .id(language)
            .environment(\.layoutDirection, language == "en" ? .leftToRight : .rightToLeft)
            .environment(\.locale, Locale(identifier: language))
            #if os(iOS)
            .onAppear { AppDelegate.applyDirection(language) }
            .onChange(of: language) { _, value in AppDelegate.applyDirection(value) }
            #endif
            .task { await store.syncNow() }
            .onChange(of: phase) { _, value in
                if value == .active {
                    Task {
                        await store.syncNow()
                        await store.refreshIfStale()
                    }
                }
            }
            // Pick up what the other device watched without pressing anything.
            .onReceive(ticker) { _ in
                if store.playing == nil {
                    Task {
                        await store.syncNow()
                        await store.refreshIfStale()
                    }
                }
            }
            #if os(macOS)
            .environmentObject(updater)
            .overlay {
                if updater.busy {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(updater.message)
                    }
                    .padding(26)
                    .glass(RoundedRectangle(cornerRadius: 20))
                }
            }
            .task { await updater.check() }
            .alert(L("فيه تحديث جديد", "Update available"),
                   isPresented: Binding(get: { updater.available != nil && store.playing == nil && !updater.busy },
                                        set: { if !$0 { updater.available = nil } })) {
                Button(L("حدّث دلوقتي", "Update now")) { Task { await updater.install() } }
                Button(L("بعدين", "Later"), role: .cancel) {}
            }
            #endif
    }

    private var content: some View {
        ZStack {
            if store.account == nil {
                LoginView()
            } else {
                MainView()
            }
            if let video = store.playing {
                PlayerScreen(video: video)
                    .id(video.id)
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        #if os(iOS)
        .onChange(of: store.playing == nil) { _, closed in
            let pad = UIDevice.current.userInterfaceIdiom == .pad
            AppDelegate.rotate(to: closed ? (pad ? .all : .portrait) : .landscape)
            UIApplication.shared.isIdleTimerDisabled = !closed
        }
        #endif
    }
}
