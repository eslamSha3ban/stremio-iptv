import SwiftUI

/// The play that starts where the button is: black, the purple tile growing out of the button into
/// the middle of the screen, the logo staying put behind it, then the tile dissolving into the player.
struct PlayTransitionView: View {
    let request: PendingPlay
    @EnvironmentObject var store: Store

    @State private var tile: CGRect = .zero
    @State private var corner: CGFloat = 12
    @State private var shade = 0.0
    @State private var tileAlpha = 1.0
    @State private var logoAlpha = 0.9
    @State private var started = false

    /// The screenshot build slows the whole thing down so a frame can be captured.
    private var speed: Double {
        #if DEBUG
        return Shot.freezePlay ? 1 : (Shot.slowPlay ? 6 : 1)
        #else
        return 1
        #endif
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let side = min(size.width, size.height) * 0.62
            let big = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2,
                             width: side, height: side)
            ZStack {
                Color.black.opacity(shade).ignoresSafeArea()
                RemoteImage(url: request.logo, fill: false, placeholder: "tv", size: 360, title: request.title)
                    .frame(width: 104, height: 104)
                    .opacity(logoAlpha)
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(Theme.accent)
                    .frame(width: tile.width, height: tile.height)
                    .position(x: tile.midX, y: tile.midY)
                    .opacity(tileAlpha)
            }
            .onAppear {
                guard !started else { return }
                started = true
                run(big: big)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(true)
    }

    private func run(big: CGRect) {
        let origin = request.rect.width > 8 ? request.rect : CGRect(
            x: big.midX - 22, y: big.midY - 22, width: 44, height: 44)
        tile = origin
        corner = min(origin.width, origin.height) / 2

        withAnimation(.easeOut(duration: 0.18 * speed)) { shade = 1 }

        after(0.16 * speed) {
            withAnimation(.easeInOut(duration: 0.44 * speed)) {
                tile = big
                corner = 46
            }
        }
        after(0.64 * speed) {
            #if DEBUG
            if Shot.freezePlay { return }
            #endif
            store.commitPending()
            withAnimation(.easeOut(duration: 0.30 * speed)) {
                tileAlpha = 0
                logoAlpha = 0
                shade = 0
            }
        }
        after(0.98 * speed) {
            #if DEBUG
            if Shot.freezePlay { return }
            #endif
            store.finishPending()
        }
    }

    private func after(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
