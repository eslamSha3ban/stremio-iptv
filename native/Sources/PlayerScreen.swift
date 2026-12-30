import SwiftUI
#if os(macOS)
import AppKit
#endif

struct PlayerScreen: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var phase
    let video: Playable

    @StateObject private var model = PlayerModel()
    @State private var controls = true
    @State private var locked = false
    @State private var fill = false
    @State private var scrubbing: Double?
    @State private var programs: [Program] = []
    @State private var hideTask: Task<Void, Never>?
    @State private var portrait = false
    @State private var lastSaved = 0
    @State private var lastSynced = Date()
    @State private var showList = false
    @State private var listSeason = 0
    @AppStorage("autoplayNext") private var autoplay = true

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                VideoSurface(view: model.surface)
                    .scaleEffect(fill ? fillScale(geo.size) : 1)
                    .allowsHitTesting(false)
                tapAreas
                if model.buffering && !model.failed { ProgressView().controlSize(.large).tint(.white) }
                if model.failed { failure }
            }
            .clipped()
        }
        .ignoresSafeArea()
        .overlay { if model.ended { endCard } }
        .overlay { if (controls && !showList && !model.ended) || model.failed { controlsLayer } }
        .overlay(alignment: .trailing) { if showList { listPanel } }
        #if os(macOS)
        .background(shortcuts)
        .onContinuousHover { _ in
            if !controls && !showList {
                withAnimation { controls = true }
                scheduleHide()
            }
        }
        #endif
        .environment(\.layoutDirection, .leftToRight)
        #if os(iOS)
        .statusBarHidden(!controls)
        .persistentSystemOverlays(.hidden)
        #endif
        .onAppear(perform: begin)
        .onDisappear(perform: end)
        .onChange(of: model.position) { _, value in
            if abs(value - lastSaved) > 5_000 {
                save()
                if !video.isLive && Date().timeIntervalSince(lastSynced) > 60 {
                    lastSynced = Date()
                    store.scheduleSync(after: 0)
                }
            }
        }
        .onChange(of: model.ended) { _, done in if done { finished() } }
        .onChange(of: phase) { _, value in
            if value != .active {
                save()
                store.scheduleSync(after: 0)
            }
        }
        .task {
            await store.fillQueue(for: video)
            await loadGuide()
        }
    }

    private var hasQueue: Bool { store.queue.count > 1 }

    private func fillScale(_ area: CGSize) -> CGFloat {
        let v = model.videoSize
        guard v.width > 0, v.height > 0, area.width > 0, area.height > 0 else { return 1 }
        let a = area.width / area.height, b = v.width / v.height
        return max(a / b, b / a)
    }

    private var tapAreas: some View {
        HStack(spacing: 0) {
            tapArea(seconds: -10)
            tapArea(seconds: 10)
        }
        #if os(iOS)
        .modifier(SwipeLevels(locked: locked))
        #endif
    }
    private func tapArea(seconds: Int) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { if !locked && !video.isLive { model.skip(seconds) } }
            .onTapGesture { toggleControls() }
    }

    private var failure: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle)
            Text(L("مش قادر أشغّل الفيديو ده", "Can't play this video"))
            Button(L("حاول تاني", "Try again")) { model.retry() }.buttonStyle(.borderedProminent)
        }
        .padding(24)
        .card()
    }

    @ViewBuilder
    private var controlsLayer: some View {
        if locked {
            VStack {
                Spacer()
                circle("lock.fill") { locked = false; scheduleHide() }
            }
            .padding()
        } else {
            VStack {
                topBar
                Spacer()
                if !model.failed { centerButtons }
                Spacer()
                bottomBar
            }
            .padding()
            #if os(macOS)
            .padding(.top, 20) // clear of the window buttons
            #endif
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            circle("xmark") { close() }
            VStack(alignment: .leading, spacing: 2) {
                Text(video.title).font(.headline).lineLimit(1)
                if let now = programs.first {
                    Text(L("دلوقتي: ", "Now: ") + now.title).font(.caption).lineLimit(1)
                }
                if programs.count > 1 {
                    Text(L("بعده: ", "Next: ") + programs[1].title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .card(14)
            Spacer()
            if hasQueue {
                circle("list.bullet") {
                    listSeason = video.season
                    showList = true
                }
            }
            circle(store.isFavorite(video.item) ? "heart.fill" : "heart") { store.toggleFavorite(video.item) }
            tracksMenu
            circle(fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { fill.toggle() }
            #if os(iOS)
            circle("rotate.right") {
                portrait.toggle()
                AppDelegate.rotate(to: portrait ? .portrait : .landscape)
            }
            circle("lock.open") { locked = true; scheduleHide() }
            #else
            circle("macwindow") { toggleFullScreen() }
            #endif
        }
    }

    private var tracksMenu: some View {
        Menu {
            Menu(L("الصوت", "Audio")) {
                ForEach(model.audioTracks) { track in
                    Button(track.name) { model.selectAudio(track.id) }
                }
            }
            Menu(L("الترجمة", "Subtitles")) {
                ForEach(model.subtitleTracks) { track in
                    Button(track.name) { model.selectSubtitle(track.id) }
                }
            }
            if !video.isLive {
                Menu(L("السرعة", "Speed")) {
                    ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { value in
                        Button(String(format: "%gx", Double(value)) + (value == model.rate ? " ✓" : "")) { model.setRate(value) }
                    }
                }
            }
        } label: {
            Image(systemName: "captions.bubble").frame(width: 40, height: 40).glass(Circle(), interactive: true)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var centerButtons: some View {
        HStack(spacing: 36) {
            if hasQueue { circle("backward.end.fill", size: 52) { store.step(-1) } }
            if !video.isLive { circle("gobackward.10", size: 56) { model.skip(-10) } }
            circle(model.isPlaying ? "pause.fill" : "play.fill", size: 72) { model.toggle() }
            if !video.isLive { circle("goforward.10", size: 56) { model.skip(10) } }
            if hasQueue { circle("forward.end.fill", size: 52) { store.step(1) } }
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        if video.isLive {
            Label(L("مباشر", "Live"), systemImage: "dot.radiowaves.left.and.right")
                .font(.caption.bold()).foregroundStyle(.red)
                .padding(.horizontal, 14).padding(.vertical, 8).card(20)
        } else if model.duration > 0 {
            HStack(spacing: 12) {
                Text(clock(Int(scrubbing ?? Double(model.position))))
                Slider(value: Binding(get: { scrubbing ?? Double(min(model.position, model.duration)) },
                                      set: { scrubbing = $0 }),
                       in: 0...Double(model.duration)) { editing in
                    if editing {
                        hideTask?.cancel()
                    } else {
                        if let target = scrubbing { model.seek(to: Int(target)) }
                        scrubbing = nil
                        scheduleHide()
                    }
                }
                Text(clock(model.duration))
            }
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 16).padding(.vertical, 8)
            .card(24)
        }
    }

    private func circle(_ icon: String, size: CGFloat = 40, action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleHide()
        } label: {
            Image(systemName: icon)
                .font(.system(size: size * 0.42, weight: .semibold))
                .frame(width: size, height: size)
                .contentShape(Circle())
                .glass(Circle(), interactive: true)
        }
        .buttonStyle(.plain)
    }

    #if os(macOS)
    private func toggleFullScreen() { NSApp.keyWindow?.toggleFullScreen(nil) }

    /// Keyboard control that works even while the on-screen buttons are hidden.
    private var shortcuts: some View {
        ZStack {
            Button("") { if showList { showList = false } else { close() } }.keyboardShortcut(.cancelAction)
            Button("") { model.toggle() }.keyboardShortcut(.space, modifiers: [])
            Button("") { if !video.isLive { model.skip(-10) } }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { if !video.isLive { model.skip(10) } }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { toggleFullScreen() }.keyboardShortcut("f", modifiers: [])
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
    #endif

    // MARK: Episodes / channels list

    private var listSeasons: [Int] { Array(Set(store.queue.map { $0.season })).sorted() }

    private var listPanel: some View {
        let isSeries = video.episodeID != nil
        let list = isSeries ? store.queue.filter { $0.season == listSeason } : store.queue
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(isSeries ? L("الحلقات", "Episodes") : L("القنوات", "Channels")).font(.title3.bold())
                Spacer()
                circle("xmark") { showList = false }
            }
            if isSeries {
                Toggle(L("شغّل التالية لوحدها", "Autoplay next"), isOn: $autoplay)
                if listSeasons.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(listSeasons, id: \.self) { number in
                                Button(L("الموسم", "Season") + " \(number)") { listSeason = number }
                                    .buttonStyle(.bordered)
                                    .tint(number == listSeason ? Theme.accent : .gray)
                            }
                        }
                    }
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(list) { entry in listRow(entry) }
                    }
                }
                .onAppear { proxy.scrollTo(video.id, anchor: .center) }
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(.ultraThinMaterial)
        .environment(\.layoutDirection, Lang.isEnglish ? .leftToRight : .rightToLeft)
    }

    private func listRow(_ entry: Playable) -> some View {
        Button {
            if entry.id != video.id { store.playing = entry }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(entry.episodeID != nil ? L("الحلقة", "Episode") + " \(entry.number)" : entry.title).lineLimit(1)
                    Spacer()
                    if entry.id == video.id { Image(systemName: "speaker.wave.2.fill") }
                    else if store.progress[entry.id]?.finished == true { Image(systemName: "checkmark.circle.fill") }
                }
                if let saved = store.progress[entry.id] { ProgressView(value: saved.fraction) }
            }
            .padding(12)
            .contentShape(Rectangle())
            .background(entry.id == video.id ? Theme.accent.opacity(0.35) : Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .id(entry.id)
    }

    // MARK: End of video

    private var nextEntry: Playable? {
        guard video.episodeID != nil, let i = store.queue.firstIndex(where: { $0.id == video.id }),
              i + 1 < store.queue.count else { return nil }
        return store.queue[i + 1]
    }

    private var endCard: some View {
        VStack(spacing: 14) {
            Text(L("الحلقة خلصت", "Episode finished")).font(.headline)
            if let next = nextEntry {
                Button(L("الحلقة التالية", "Next episode")) { store.playing = next }
                    .buttonStyle(.borderedProminent)
            }
            Button(L("اقفل", "Close")) { close() }.buttonStyle(.bordered)
        }
        .padding(28)
        .card()
    }

    private func clock(_ ms: Int) -> String {
        let s = ms / 1000
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func toggleControls() {
        withAnimation { controls.toggle() }
        if controls { scheduleHide() }
    }
    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled && model.isPlaying {
                withAnimation { controls = false }
                #if os(macOS)
                NSCursor.setHiddenUntilMouseMoves(true)
                #endif
            }
        }
    }

    private func begin() {
        let saved = store.progress[video.id]
        let resumeAt = (saved?.finished ?? true) ? 0 : saved?.position ?? 0
        model.start(urls: video.urls, isLive: video.isLive, resumeAt: resumeAt)
        scheduleHide()
    }
    private func save() {
        lastSaved = model.position
        store.record(video, position: model.position, duration: model.duration)
    }
    private func end() {
        save()
        hideTask?.cancel()
        model.stop()
        store.scheduleSync()
    }
    private func close() { store.playing = nil }

    /// Marks the video watched, then plays the next episode if autoplay is on.
    private func finished() {
        store.record(video, position: model.duration, duration: model.duration)
        model.position = model.duration
        store.scheduleSync()
        if let next = nextEntry {
            if autoplay { store.playing = next }
        } else {
            close()
        }
    }

    private func loadGuide() async {
        guard video.isLive, let api = store.api else { return }
        programs = (try? await api.epg(video.item.streamID))?.filter { $0.end > Date() } ?? []
    }
}
