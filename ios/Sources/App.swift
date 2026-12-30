import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientations: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : Self.orientations
    }

    /// Turns the screen for the player even when rotation is locked on the phone.
    static func rotate(to mask: UIInterfaceOrientationMask) {
        orientations = mask
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}

@main
struct MadarApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var bridge = Bridge()
    @Environment(\.scenePhase) private var phase
    @State private var wasInBackground = false

    var body: some Scene {
        WindowGroup {
            WebScreen(bridge: bridge)
                .ignoresSafeArea()
                .background(Color(red: 0.05, green: 0.04, blue: 0.14).ignoresSafeArea())
                .preferredColorScheme(.dark)
                .fullScreenCover(item: $bridge.video) { video in
                    PlayerScreen(video: video, bridge: bridge)
                }
        }
        .onChange(of: phase) { _, now in
            if now == .background { wasInBackground = true }
            if now == .active && wasInBackground {
                wasInBackground = false
                MadarResume()
            }
        }
    }
}
