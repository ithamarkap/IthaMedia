import AVKit
import SwiftUI

struct IPTVRequest {
    let store: IPTVStore
    let channels: [Channel]
    let index: Int
    let programme: Programme?
    /// Opened by its address alone; the playlist may still be loading.
    var isSaved = false
}

/// Plays a channel live, or from the provider's archive.
@MainActor @Observable
final class IPTVPlayback {
    enum Source: Equatable { case live, archive(from: Date, to: Date) }

    let player = AVPlayer()
    let store: IPTVStore
    private(set) var channels: [Channel]
    private(set) var index: Int
    private(set) var source = Source.live
    private(set) var failed = false
    private(set) var loading = false
    /// Paused by `togglePause`, where the system player shows no sign of it.
    private(set) var paused = false
    /// What is on screen by the guide.
    private(set) var programme: Programme?
    var channel: Channel { channels[index] }
    var isLive: Bool { source == .live }

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var isSaved: Bool
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var notifications: [NSObjectProtocol] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// Rewraps the stream where Apple's player cannot show it as it comes.
    @ObservationIgnored private var relay: StreamRelay?
    @ObservationIgnored private var leftAt: Date?
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var channelReady: ((Bool) -> Void)?

    init(request: IPTVRequest, library: Library) {
        store = request.store
        channels = request.channels
        index = request.index
        self.library = library
        isSaved = request.isSaved
        if let programme = request.programme { source = Self.archive(from: programme.start, programme.end) }
    }

    func start() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 1), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.adopt(); self?.describe() }
        }
        load()
    }

    func stop() {
        clearItem()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
    }

    /// Once the playlist is loaded, a channel opened from the history gets its archive, guide and neighbours.
    private func adopt() {
        guard isSaved, store.list != nil else { return }
        isSaved = false
        guard let full = store.channel(for: channel.item) else { return }
        let position = store.channels.firstIndex(of: full)
        channels = position == nil ? [full] : store.channels
        index = position ?? 0
        programme = nil
    }

    // MARK: Choosing what to play

    func neighbour(_ offset: Int) -> Channel { channels[(index + offset + channels.count) % channels.count] }

    func step(_ offset: Int, ready: ((Bool) -> Void)? = nil) {
        guard channels.count > 1 else { ready?(false); return }
        open((index + offset + channels.count) % channels.count, ready: ready)
    }

    func open(_ position: Int, ready: ((Bool) -> Void)? = nil) {
        index = position
        source = .live
        load()
        channelReady = ready
    }

    func goLive() { source = .live; load() }

    func startOver() { if let programme, channel.canReplay(programme) { replay(programme) } }

    func replay(_ programme: Programme) { source = Self.archive(from: programme.start, programme.end); load() }

    /// Goes back from what is on screen now, further than the stream itself keeps.
    func rewind(minutes: Int) { play(from: position - Double(minutes) * 60) }

    private func play(from date: Date) {
        guard let archive = channel.archive else { return }
        if Date.now.timeIntervalSince(date) < 90 { return goLive() }
        let start = max(date, .now - Double(archive.days) * 86400 + 60)
        source = Self.archive(from: start, store.programme(on: channel, at: start).end)
        load()
    }

    /// Asks only for what was already broadcast. The rest follows when this part ends.
    private static func archive(from start: Date, _ end: Date) -> Source { .archive(from: start, to: max(start + 60, min(end, .now))) }

    /// The broadcast time of the picture on screen.
    var position: Date {
        let seconds = player.currentTime().seconds
        if relay != nil, let date = player.currentItem?.currentDate() { return date }
        switch source {
        case .archive(let start, _): return start + (seconds.isFinite ? seconds : 0)
        case .live:
            if let date = player.currentItem?.currentDate() { return date }
            guard let end = player.currentItem?.seekableTimeRanges.last?.timeRangeValue.end.seconds, end.isFinite, seconds.isFinite else { return .now }
            return .now - max(0, end - seconds)
        }
    }

    // MARK: Playing

    func load() {
        clearItem()
        failed = false
        programme = nil
        let url: URL? = switch source {
        case .live: channel.item.url
        case .archive(let start, let end): channel.archive?.url(live: channel.item.url, from: start, to: end)
        }
        guard let url else { failed = true; return }
        loading = true
        guard let stream = StreamRelay.source(for: url) else { return open(url) }
        var programme: StreamRelay.Programme?
        if case .archive(let start, let end) = source, let archive = channel.archive {
            let begins = archive.begins(start), live = channel.item.url
            programme = .init(begins: begins, length: end.timeIntervalSince(begins)) { archive.url(live: live, from: $0, to: end) }
        }
        let relay = StreamRelay(source: stream, programme: programme)
        self.relay = relay
        limit()
        opening = Task { [weak self] in
            let answer = await relay.start()
            guard !Task.isCancelled, let self else { return }
            switch answer {
            case .ready(let local): open(local)
            case .native: openNative(url)
            }
        }
    }

    private func openNative(_ url: URL) {
        relay?.stop()
        relay = nil
        open(url)
    }

    private func limit() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            if !Task.isCancelled { self?.fail() }
        }
    }

    private func open(_ url: URL) {
        limit()
        let playerItem = AVPlayerItem(url: url)
        observations = [
            playerItem.observe(\.status) { [weak self] observed, _ in
                let status = observed.status
                Task { @MainActor in self?.statusChanged(status, playerItem) }
            },
            player.observe(\.timeControlStatus) { [weak self] observed, _ in
                let status = observed.timeControlStatus
                Task { @MainActor in self?.playingChanged(status) }
            },
        ]
        notifications = [
            NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.broke() }
            },
            NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.ended() }
            },
        ]
        try? AVAudioSession.sharedInstance().setActive(true)
        player.replaceCurrentItem(with: playerItem)
        describe()
        player.play()
    }

    private func statusChanged(_ status: AVPlayerItem.Status, _ playerItem: AVPlayerItem) {
        guard playerItem === player.currentItem else { return }
        switch status {
        case .readyToPlay:
            timeout?.cancel()
            loading = false
            library.addRecent(channel.item)
            answer(true)
        case .failed: fail()
        default: break
        }
    }

    private var kept: Double { player.currentItem?.seekableTimeRanges.last?.timeRangeValue.duration.seconds ?? 0 }

    /// The system player does not pause live streams that keep only a few seconds.
    var pausesItself: Bool { isLive && player.currentItem?.status == .readyToPlay && kept < 60 }

    func togglePause() {
        paused.toggle()
        if paused { player.pause() } else { player.play() }
    }

    /// After a pause longer than the stream keeps, continue from the archive instead of jumping ahead.
    private func playingChanged(_ status: AVPlayer.TimeControlStatus) {
        guard isLive, player.currentItem?.status == .readyToPlay else { return }
        if status == .paused {
            if pausedAt == nil { pausedAt = position }
        } else if let since = pausedAt {
            pausedAt = nil
            paused = false
            if channel.archive != nil, Date.now.timeIntervalSince(since) > (relay == nil ? max(kept, 30) : StreamRelay.window - 60) { play(from: since) }
        }
    }

    /// The archive continues with the next part until it catches up with the broadcast.
    private func ended() {
        guard case .archive(let start, let end) = source else { return fail() }
        // Some servers send less than was asked for.
        let reached = position
        play(from: reached > start + 60 && reached < end - 60 ? reached : end)
    }

    /// An archive that ran out early continues with what follows.
    private func broke() {
        if case .archive(let start, let end) = source, position > start + 60, end.timeIntervalSince(position) < 120 { ended() } else { fail() }
    }

    /// The system stops the app's own server while another app is on screen.
    func left() { if relay != nil, player.currentItem != nil { leftAt = position } }

    func returned() {
        guard let since = leftAt else { return }
        leftAt = nil
        if isLive { load() } else { play(from: since) }
    }

    private func fail() {
        clearItem()
        failed = true
    }

    private func clearItem() {
        answer(false)
        timeout?.cancel()
        opening?.cancel()
        relay?.stop()
        relay = nil
        loading = false
        observations = []
        notifications.forEach(NotificationCenter.default.removeObserver)
        notifications = []
        pausedAt = nil
        paused = false
        player.replaceCurrentItem(with: nil)
    }

    private func answer(_ success: Bool) {
        channelReady?(success)
        channelReady = nil
    }

    /// Keeps the title in step with the guide.
    private func describe() {
        guard let playerItem = player.currentItem else { return }
        let current = store.programme(on: channel, at: position)
        guard current != programme || playerItem.externalMetadata.isEmpty else { return }
        programme = current
        func metadata(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item
        }
        playerItem.externalMetadata = [
            metadata(.commonIdentifierTitle, current.isBlank ? channel.title : current.title),
            metadata(.iTunesMetadataTrackSubTitle, current.isBlank ? channel.group : "\(channel.title) · \(isLive ? "" : Programme.day(current.start) + " ")\(current.times)"),
            metadata(.commonIdentifierDescription, current.details),
        ]
    }
}

struct IPTVPlayerScreen: View {
    @State private var playback: IPTVPlayback
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    init(request: IPTVRequest, library: Library) {
        _playback = State(initialValue: IPTVPlayback(request: request, library: library))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if playback.failed {
                ContentUnavailableView {
                    Label("לא ניתן לנגן את \(playback.channel.title)", systemImage: "play.slash")
                } description: {
                    Text(playback.isLive ? "ייתכן שהשידור אינו זמין כרגע, או שהפורמט אינו נתמך ב-Apple TV." : "ייתכן שהתוכנית אינה בארכיון של הספק, או שהפורמט אינו נתמך ב-Apple TV.")
                } actions: {
                    Button("ניסיון נוסף") { playback.load() }
                    if !playback.isLive { Button("לשידור החי") { playback.goLive() } }
                    if playback.channels.count > 1 { Button("הערוץ הבא") { playback.step(1) } }
                    Button("סגירה") { dismiss() }
                }
            } else {
                IPTVPlayerView(playback: playback, channel: playback.channel, source: playback.source, programme: playback.programme, isFavorite: library.isFavorite(playback.channel.item), library: library, router: router)
                    // Must match the app's declared language; see IthaMediaApp.
                    .environment(\.layoutDirection, .leftToRight)
                    .ignoresSafeArea()
                if playback.loading { ProgressView().scaleEffect(1.5).allowsHitTesting(false) }
                if playback.paused {
                    Image(systemName: "pause.fill").font(.system(size: 90)).padding(50).background(.black.opacity(0.6), in: .circle).allowsHitTesting(false).accessibilityLabel("מושהה")
                }
            }
        }
        .onAppear { playback.start() }
        .onDisappear { playback.stop() }
        .onChange(of: phase) { _, now in
            if now == .background { playback.left() } else if now == .active { playback.returned() }
        }
        .reminders()
    }
}

private struct IPTVPlayerView: UIViewControllerRepresentable {
    let playback: IPTVPlayback
    let channel: Channel
    let source: IPTVPlayback.Source
    let programme: Programme?
    let isFavorite: Bool
    let library: Library
    let router: Router

    func makeCoordinator() -> Coordinator { Coordinator(playback: playback) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = playback.player
        controller.delegate = context.coordinator
        let pause = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pause))
        pause.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
        pause.delegate = context.coordinator
        controller.view.addGestureRecognizer(pause)
        let channels = host(PlayerChannels(playback: playback) { [weak controller] in controller?.dismissOverlay() })
        channels.preferredContentSize = CGSize(width: 0, height: 900)
        controller.customOverlayViewController = channels
        let schedule = host(PlayerSchedule(playback: playback))
        schedule.title = "לוח שידורים"
        schedule.preferredContentSize = CGSize(width: 0, height: 300)
        controller.customInfoViewControllers = [schedule]
        return controller
    }

    private func host(_ view: some View) -> UIViewController {
        let host = UIHostingController(rootView: view.environment(library).environment(router).environment(\.layoutDirection, .rightToLeft).environment(\.locale, Locale(identifier: "he")))
        host.view.backgroundColor = .clear
        return host
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        var items: [UIMenuElement] = []
        if source != .live { items.append(UIAction(title: "לשידור החי", image: UIImage(systemName: "dot.radiowaves.left.and.right")) { _ in playback.goLive() }) }
        if let programme, channel.canReplay(programme) {
            items.append(UIAction(title: "מההתחלה", image: UIImage(systemName: "backward.end")) { _ in playback.startOver() })
        }
        if channel.archive != nil {
            items.append(UIMenu(title: "חזרה בזמן", image: UIImage(systemName: "clock.arrow.circlepath"), children: [("רבע שעה", 15), ("חצי שעה", 30), ("שעה", 60), ("שעתיים", 120)].map { name, minutes in
                UIAction(title: name) { _ in playback.rewind(minutes: minutes) }
            }))
        }
        items.append(UIAction(title: isFavorite ? "הסרה מהמועדפים" : "הוספה למועדפים", image: UIImage(systemName: isFavorite ? "star.fill" : "star")) { _ in library.toggleFavorite(channel.item) })
        if playback.channels.count > 1 {
            items.append(UIAction(title: "הערוץ הקודם", image: UIImage(systemName: "chevron.up")) { _ in playback.step(-1) })
            items.append(UIAction(title: "הערוץ הבא", image: UIImage(systemName: "chevron.down")) { _ in playback.step(1) })
        }
        controller.transportBarCustomMenuItems = items
    }

    @MainActor final class Coordinator: NSObject, @preconcurrency AVPlayerViewControllerDelegate, UIGestureRecognizerDelegate {
        let playback: IPTVPlayback
        init(playback: IPTVPlayback) { self.playback = playback }

        @objc func pause() { playback.togglePause() }
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool { playback.pausesItself }
        // Takes the button before the system player, which would otherwise answer it too.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { true }

        func playerViewController(_ controller: AVPlayerViewController, skipToNextChannel completion: @escaping (Bool) -> Void) { playback.step(1, ready: completion) }
        func playerViewController(_ controller: AVPlayerViewController, skipToPreviousChannel completion: @escaping (Bool) -> Void) { playback.step(-1, ready: completion) }
        func nextChannelInterstitialViewController(for controller: AVPlayerViewController) -> UIViewController { banner(1) }
        func previousChannelInterstitialViewController(for controller: AVPlayerViewController) -> UIViewController { banner(-1) }

        private func banner(_ offset: Int) -> UIViewController {
            let channel = playback.neighbour(offset), now = playback.store.programme(on: channel, at: .now)
            return UIHostingController(rootView: VStack(spacing: 24) {
                ChannelLogo(url: channel.item.artwork).scaleEffect(2).padding(40)
                Text(channel.title).font(.title.bold())
                if !now.isBlank { Text("\(now.title) · \(now.times)").foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black).environment(\.layoutDirection, .rightToLeft))
        }
    }
}

private extension AVPlayerViewController {
    func dismissOverlay() { customOverlayViewController?.dismiss(animated: true) }
}

/// The channel list over the picture. Opens with a swipe up.
private struct PlayerChannels: View {
    let playback: IPTVPlayback
    let close: () -> Void
    @FocusState private var focused: String?

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(playback.channels.enumerated()), id: \.element.id) { position, channel in
                        Button { playback.open(position); close() } label: { ChannelRow(store: playback.store, channel: channel) }
                            .buttonStyle(RowStyle(selected: position == playback.index))
                            .focused($focused, equals: channel.id)
                    }
                }
                .padding(24)
            }
            .onAppear {
                Task {
                    // The list has no size yet when it appears.
                    try? await Task.sleep(for: .milliseconds(100))
                    scroll.scrollTo(playback.channel.id, anchor: .center)
                    try? await Task.sleep(for: .milliseconds(100))
                    focused = playback.channel.id
                }
            }
        }
        .frame(width: 760)
        .background(.black.opacity(0.75), in: .rect(cornerRadius: 24))
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// The channel's programmes, as a tab under the picture.
private struct PlayerSchedule: View {
    let playback: IPTVPlayback
    @State private var choice: ProgrammeChoice?
    @FocusState private var focused: Programme?

    var body: some View {
        let channel = playback.channel, now = Date.now
        let list = playback.store.programmes(on: channel, from: now - Double(channel.archive == nil ? 0 : 24) * 3600, to: now + 24 * 3600)
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 24) {
                    ForEach(list, id: \.self) { programme in
                        Button { choice = ProgrammeChoice(channel: channel, programme: programme) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(programme.contains(now) ? "עכשיו" : "\(Programme.day(programme.start)) \(programme.times)").font(.caption)
                                Text(programme.name).font(.callout.bold()).lineLimit(2)
                                Spacer(minLength: 0)
                                if programme.end <= now, channel.canReplay(programme) { Label("ארכיון", systemImage: "play.circle").font(.caption2) }
                            }
                            .frame(width: 320, height: 150, alignment: .topLeading)
                        }
                        .buttonStyle(RowStyle(selected: programme == playback.programme)).frame(width: 360)
                        .focused($focused, equals: programme)
                        .id(programme)
                    }
                }
                .padding(24)
            }
            .defaultFocus($focused, list.first { $0.contains(playback.position) })
            .task(id: "\(channel.id) \(playback.programme?.start.timeIntervalSince1970 ?? 0)") {
                // The row has no size yet when it appears.
                try? await Task.sleep(for: .milliseconds(100))
                if let current = list.first(where: { $0.contains(playback.position) }) { scroll.scrollTo(current, anchor: .center) }
            }
        }
        .programmeDialog($choice) { $0.map(playback.replay) ?? playback.goLive() }
    }
}
