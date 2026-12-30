import SwiftUI
import VLCKitSPM

struct Track: Identifiable {
    let id: Int32
    let name: String
}

#if os(iOS)
typealias PlatformView = UIView
#else
typealias PlatformView = NSView
#endif

@MainActor
final class PlayerModel: ObservableObject {
    let player = VLCMediaPlayer()
    let surface = PlatformView()

    @Published var isPlaying = false
    @Published var buffering = true
    @Published var failed = false
    @Published var ended = false
    @Published var position = 0
    @Published var duration = 0
    @Published var rate: Float = 1
    @Published var audioTracks: [Track] = []
    @Published var subtitleTracks: [Track] = []
    @Published var videoSize = CGSize.zero

    private var urls: [URL] = []
    private var isLive = false
    private var urlIndex = 0
    private var retries = 0
    private var resumeAt = 0
    private var timer: Timer?
    private var stalledTicks = 0
    private var lastTime = -1
    private var userPaused = false
    private var earlyEnds = 0

    func start(urls: [URL], isLive: Bool, resumeAt: Int) {
        self.urls = urls
        self.isLive = isLive
        self.resumeAt = resumeAt
        player.drawable = surface
        open()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func open() {
        guard urls.indices.contains(urlIndex) else { failed = true; return }
        let media: VLCMedia? = VLCMedia(url: urls[urlIndex])
        media?.addOption(":network-caching=1500")
        media?.addOption(":http-reconnect")
        player.media = media
        player.play()
        stalledTicks = 0
        lastTime = -1
        buffering = true
        failed = false
        userPaused = false
    }

    private func tick() {
        let time: VLCTime? = player.time
        let length: VLCTime? = player.media?.length
        let now = Int(time?.intValue ?? 0)
        duration = Int(length?.intValue ?? 0)
        isPlaying = player.isPlaying
        videoSize = player.videoSize

        let moving = now != lastTime && now > 0
        lastTime = now
        if moving {
            position = now
            buffering = false
            stalledTicks = 0
            retries = 0
            if resumeAt > 0 && duration > 0 {
                seek(to: resumeAt)
                resumeAt = 0
            }
        } else if !userPaused && !ended && !failed {
            stalledTicks += 1
            buffering = stalledTicks > 2
        }
        if audioTracks.isEmpty && moving { loadTracks() }

        let state = player.state
        // A failed seek also reports "ended". Only the real end of the file counts.
        if !isLive && state == .ended && !ended && !failed && resumeAt == 0 {
            if duration > 0 ? position >= duration - 15_000 : position > 0 && earlyEnds > 2 {
                ended = true
                buffering = false
            } else if position > 0 {
                earlyEnds += 1
                if earlyEnds > 3 {
                    failed = true
                    buffering = false
                } else {
                    resumeAt = position
                    player.stop()
                    open()
                }
                return
            }
        }
        // Errors, a live stream that stopped, or 20 seconds with no picture.
        if !failed && !ended && !userPaused && (state == .error || (isLive && state == .ended) || stalledTicks > 40) {
            recover()
        }
    }

    private func recover() {
        retries += 1
        if retries > 3 {
            failed = true
            buffering = false
            return
        }
        if urls.count > 1 { urlIndex = (urlIndex + 1) % urls.count }
        if !isLive && position > 0 { resumeAt = position }
        player.stop()
        open()
    }

    func retry() {
        retries = 0
        earlyEnds = 0
        urlIndex = 0
        if !isLive && position > 0 { resumeAt = position }
        player.stop()
        open()
    }

    private func loadTracks() {
        audioTracks = tracks(player.audioTrackIndexes, player.audioTrackNames)
        subtitleTracks = tracks(player.videoSubTitlesIndexes, player.videoSubTitlesNames)
    }
    private func tracks(_ ids: [Any]?, _ names: [Any]?) -> [Track] {
        zip(ids ?? [], names ?? []).compactMap { pair -> Track? in
            guard let id = pair.0 as? NSNumber, let name = pair.1 as? String else { return nil }
            return Track(id: id.int32Value, name: name)
        }
    }

    func toggle() {
        if player.isPlaying {
            userPaused = true
            buffering = false
            player.pause()
        } else {
            userPaused = false
            player.play()
        }
        isPlaying = !userPaused
    }
    func seek(to ms: Int) {
        guard duration > 0 else { return }
        // Stop short of the very end so scrubbing never jumps to the next episode.
        let target = max(0, min(ms, duration - 10_000))
        player.time = VLCTime(int: Int32(target))
        position = target
    }
    func skip(_ seconds: Int) { seek(to: position + seconds * 1000) }
    func setRate(_ value: Float) {
        player.rate = value
        rate = value
    }
    func selectAudio(_ id: Int32) { player.currentAudioTrackIndex = id }
    func selectSubtitle(_ id: Int32) { player.currentVideoSubTitleIndex = id }

    func stop() {
        timer?.invalidate()
        timer = nil
        player.stop()
        player.drawable = nil
    }
}

#if os(iOS)
struct VideoSurface: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView {
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
#else
struct VideoSurface: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif
