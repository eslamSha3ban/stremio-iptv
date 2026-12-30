import SwiftUI
import AVFoundation
import VLCKitSPM

/// VLC plays what iOS alone cannot (MKV, raw TS and so on).
@MainActor
final class PlayerModel: ObservableObject {
    let player = VLCMediaPlayer()
    let surface = UIView()
    @Published var playing = false
    @Published var waiting = true
    @Published var failed = false
    @Published var position = 0
    @Published var duration = 0

    var onTick: (Int, Int) -> Void = { _, _ in }
    var onEnd: () -> Void = {}

    private var timer: Timer?
    private var video: Video?
    private var resume = 0
    private var idleTicks = 0
    private var ticks = 0
    private var finished = false

    func start(_ video: Video) {
        self.video = video
        resume = video.live ? 0 : video.resume
        player.drawable = surface
        open()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func open() {
        guard let video else { return }
        failed = false
        waiting = true
        idleTicks = 0
        let media: VLCMedia? = VLCMedia(url: video.url)
        media?.addOption(":network-caching=1500")
        media?.addOption(":http-reconnect")
        player.media = media
        player.play()
    }

    private func tick() {
        let time = Int(player.time.intValue)
        let length = Int(player.media?.length.intValue ?? 0)
        playing = player.isPlaying
        if time > 0 && time != position {
            waiting = false
            idleTicks = 0
            position = time
            duration = length
            if resume > 0 && length > 0 {
                player.time = VLCTime(int: Int32(min(resume, length - 5000)))
                resume = 0
                return
            }
            ticks += 1
            if ticks % 4 == 0 { onTick(time, max(length, 0)) }
        } else if player.state == .error || player.state == .ended || player.isPlaying {
            idleTicks += 1
        }
        // Only a real end counts: a stream cut in the middle must not skip to
        // the next episode, and nothing is retried on its own (providers ban that).
        if player.state == .ended && !finished && duration > 0 && position > duration - 30_000 {
            finished = true
            onEnd()
        } else if (player.state == .error || player.state == .ended) && idleTicks > 4 || idleTicks > 40 {
            failed = true
            waiting = false
        }
    }

    func toggle() { player.isPlaying ? player.pause() : player.play() }

    func seek(to ms: Int) {
        guard duration > 0 else { return }
        let target = min(max(ms, 0), duration - 2000)
        player.time = VLCTime(int: Int32(target))
        position = target
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player.stop()
    }
}

private struct Surface: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct PlayerScreen: View {
    let video: Video
    let bridge: Bridge
    @StateObject private var model = PlayerModel()
    @State private var controls = true
    @State private var scrub: Double?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Surface(view: model.surface).ignoresSafeArea()
            Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                .onTapGesture { controls.toggle() }
            if model.waiting { ProgressView().controlSize(.large).tint(.white) }
            if model.failed {
                VStack(spacing: 12) {
                    Text("التشغيل وقف").foregroundStyle(.white)
                    Button("حاول تاني") { model.open() }.buttonStyle(.borderedProminent)
                }
            }
            if controls || model.failed { overlay }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            AppDelegate.rotate(to: .landscape)
            UIApplication.shared.isIdleTimerDisabled = true
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            model.onTick = { time, duration in bridge.send(["type": "time", "time": time, "duration": duration]) }
            model.onEnd = { bridge.send(["type": "ended"]) }
            model.start(video)
        }
        .onDisappear {
            model.stop()
            UIApplication.shared.isIdleTimerDisabled = false
            AppDelegate.rotate(to: .portrait)
        }
        .onChange(of: model.playing) { _, playing in bridge.send(["type": "paused", "paused": !playing]) }
    }

    private var overlay: some View {
        VStack {
            HStack {
                button("xmark") {
                    if !video.live && model.duration > 0 {
                        bridge.send(["type": "time", "time": model.position, "duration": model.duration])
                    }
                    bridge.video = nil
                    bridge.send(["type": "close"])
                }
                Text(video.title).font(.headline).lineLimit(1)
                Spacer()
            }
            Spacer()
            HStack(spacing: 44) {
                if !video.live { button("gobackward.10") { model.seek(to: model.position - 10_000) } }
                button(model.playing ? "pause.fill" : "play.fill") { model.toggle() }
                if !video.live { button("goforward.10") { model.seek(to: model.position + 10_000) } }
            }
            Spacer()
            if video.live {
                Label("مباشر", systemImage: "dot.radiowaves.left.and.right").foregroundStyle(.red)
            } else if model.duration > 0 {
                HStack {
                    Text(clock(Int(scrub ?? Double(model.position))))
                    Slider(value: Binding(get: { scrub ?? Double(min(model.position, model.duration)) },
                                          set: { scrub = $0 }),
                           in: 0...Double(model.duration)) { editing in
                        if !editing, let target = scrub {
                            model.seek(to: Int(target))
                            scrub = nil
                        }
                    }
                }
                .font(.caption.monospacedDigit())
            }
        }
        .foregroundStyle(.white)
        .padding()
        .environment(\.layoutDirection, .leftToRight)
    }

    private func button(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title2).frame(width: 54, height: 54)
                .background(.ultraThinMaterial, in: Circle())
        }
    }

    private func clock(_ ms: Int) -> String {
        let s = ms / 1000
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}
