import AVKit
import SwiftUI

@MainActor @Observable
final class Playback {
    let player = AVPlayer()
    private(set) var index: Int
    private(set) var failed = false
    private(set) var finished = false
    /// The next episode, while it is being suggested.
    private(set) var suggestion: MediaItem?
    private(set) var items: [MediaItem]
    var item: MediaItem { items[index] }

    /// None of the channels publishes where the credits start, so the end is recognized by the time left.
    /// In sampled episodes the credits start 15 to 25 seconds before the end.
    private static let suggestionLead = 20.0

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var notifications: [NSObjectProtocol] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var queueing: Task<Void, Never>?
    @ObservationIgnored private var nextEpisode: MediaItem?
    @ObservationIgnored private var declined = false

    init(request: PlayRequest, library: Library) {
        items = request.items
        index = request.index
        self.library = library
    }

    func start() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 1), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        load()
    }

    func stop() {
        savePosition()
        queueing?.cancel()
        clearItem()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
    }

    func step(_ offset: Int) {
        guard items.count > 1 else { return }
        savePosition()
        index = (index + offset + items.count) % items.count
        load()
    }

    func load() {
        clearItem()
        failed = false
        declined = false
        let media = item
        findNextEpisode(after: media)
        // Some dead servers never answer, and AVPlayer would show a spinner for a minute or more.
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            if !Task.isCancelled { self?.fail() }
        }
        opening = Task { [weak self] in
            let url = try? await VOD.stream(for: media.url)
            guard !Task.isCancelled else { return }
            if let url { self?.open(media, at: url) } else { self?.fail() }
        }
    }

    private func open(_ media: MediaItem, at url: URL) {
        let playerItem = AVPlayerItem(url: url)
        playerItem.externalMetadata = [
            Self.metadata(.commonIdentifierTitle, media.title),
            Self.metadata(.iTunesMetadataTrackSubTitle, media.subtitle),
        ]
        statusObservation = playerItem.observe(\.status) { [weak self] observed, _ in
            let status = observed.status
            Task { @MainActor in self?.statusChanged(status, for: media) }
        }
        notifications = [
            NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fail() }
            },
            NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.ended(media) }
            },
        ]
        if let seconds = library.position(for: media) {
            playerItem.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), completionHandler: nil)
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.replaceCurrentItem(with: playerItem)
        player.play()
    }

    private func statusChanged(_ status: AVPlayerItem.Status, for media: MediaItem) {
        guard media.id == item.id else { return }
        switch status {
        case .readyToPlay:
            timeout?.cancel()
            library.addRecent(media)
        case .failed: fail()
        default: break
        }
    }

    private func ended(_ media: MediaItem) {
        library.setPosition(nil, for: media)
        if nextEpisode != nil, !declined { playNextEpisode() } else { finished = true }
    }

    private func fail() {
        clearItem()
        failed = true
    }

    private func clearItem() {
        timeout?.cancel()
        opening?.cancel()
        statusObservation = nil
        notifications.forEach(NotificationCenter.default.removeObserver)
        notifications = []
        suggestion = nil
        player.replaceCurrentItem(with: nil)
    }

    /// Runs every second, and at once on a pause or a jump.
    private func tick() {
        guard let current = player.currentItem, current.status == .readyToPlay else { return }
        let seconds = current.currentTime().seconds, left = current.duration.seconds - seconds
        if player.rate == 0 || Int(seconds) % 10 == 0 { savePosition() }
        // Infinite or unknown while live, so nothing is suggested there.
        let ending = left.isFinite && left < Self.suggestionLead && current.duration.seconds > 300
        let wanted = ending && !declined ? nextEpisode : nil
        if suggestion?.id != wanted?.id { suggestion = wanted }
    }

    func playNextEpisode() {
        guard let nextEpisode, let position = items.firstIndex(where: { $0.id == nextEpisode.id }) else { return }
        savePosition()
        index = position
        load()
    }

    func declineSuggestion() {
        declined = true
        suggestion = nil
    }

    /// The list being played may be the recents, so an episode's real neighbours come from its show.
    private func findNextEpisode(after media: MediaItem) {
        queueing?.cancel()
        nextEpisode = nil
        guard media.series != nil else { return }
        queueing = Task { [weak self] in
            guard let queue = try? await VOD.queue(for: media), !Task.isCancelled, let self,
                  let position = queue.firstIndex(where: { $0.id == media.id }) else { return }
            items = queue
            index = position
            nextEpisode = position + 1 < queue.count ? queue[position + 1] : nil
        }
    }

    func savePosition() {
        guard let current = player.currentItem, current.status == .readyToPlay, item.isResumable(duration: current.duration.seconds) else { return }
        let seconds = current.currentTime().seconds
        guard seconds.isFinite, seconds > 5 else { return }
        let nearEnd = current.duration.seconds.isFinite && current.duration.seconds - seconds < 30
        library.setPosition(nearEnd ? nil : seconds, for: item)
    }

    private static func metadata(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.extendedLanguageTag = "und"
        return item
    }
}

struct PlayerScreen: View {
    @State private var playback: Playback
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(request: PlayRequest, library: Library) {
        _playback = State(initialValue: Playback(request: request, library: library))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if playback.failed {
                ContentUnavailableView {
                    Label("לא ניתן לנגן את \(playback.item.title)", systemImage: "play.slash")
                } description: {
                    Text(playback.item.kind == .video ? "ייתכן שהתוכן הוסר, או שהוא זמין לצפייה בישראל בלבד."
                        : "ייתכן שהשידור אינו זמין כרגע, או שהפורמט אינו נתמך ב-Apple TV.")
                } actions: {
                    Button("ניסיון נוסף") { playback.load() }
                    if playback.items.count > 1 { Button("הבא") { playback.step(1) } }
                    Button("סגירה") { dismiss() }
                }
            } else {
                PlayerView(playback: playback, item: playback.item, suggestion: playback.suggestion, hasSiblings: playback.items.count > 1, isFavorite: library.isFavorite(playback.item)) {
                    library.toggleFavorite(playback.item)
                }
                // Must match the app's declared language; see IthamediaApp.
                .environment(\.layoutDirection, .leftToRight)
                .ignoresSafeArea()
            }
        }
        .onAppear { playback.start() }
        .onDisappear { playback.stop() }
        .onChange(of: playback.finished) { dismiss() }
        // The system may close the app any time after it leaves the screen.
        .onChange(of: scenePhase) { playback.savePosition() }
    }
}

private struct PlayerView: UIViewControllerRepresentable {
    let playback: Playback
    let item: MediaItem
    let suggestion: MediaItem?
    let hasSiblings: Bool
    let isFavorite: Bool
    let toggleFavorite: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = playback.player
        let face = UIHostingController(rootView: AudioFace(item: item))
        face.view.backgroundColor = .clear
        face.view.isUserInteractionEnabled = false
        context.coordinator.face = face
        if let overlay = controller.contentOverlayView {
            controller.addChild(face)
            face.view.frame = overlay.bounds
            face.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.addSubview(face.view)
            face.didMove(toParent: controller)
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.face?.rootView = AudioFace(item: item)
        var actions = [UIAction(title: isFavorite ? "הסרה מהמועדפים" : "הוספה למועדפים", image: UIImage(systemName: isFavorite ? "star.fill" : "star")) { _ in toggleFavorite() }]
        if hasSiblings {
            actions.append(UIAction(title: "הקודם", image: UIImage(systemName: "backward.end")) { _ in playback.step(-1) })
            actions.append(UIAction(title: "הבא", image: UIImage(systemName: "forward.end")) { _ in playback.step(1) })
        }
        controller.transportBarCustomMenuItems = actions
        guard context.coordinator.suggested != suggestion?.id else { return }
        context.coordinator.suggested = suggestion?.id
        // The focus starts on the last one. Longer titles are cut off, so the episode is not named.
        controller.contextualActions = suggestion == nil ? [] : [
            UIAction(title: "לא עכשיו") { _ in playback.declineSuggestion() },
            UIAction(title: "הפרק הבא", image: UIImage(systemName: "forward.end.fill")) { _ in playback.playNextEpisode() },
        ]
    }

    @MainActor final class Coordinator {
        var face: UIHostingController<AudioFace>?
        var suggested: String?
    }
}

/// Radio and podcasts have no picture, so show what is playing.
private struct AudioFace: View {
    let item: MediaItem

    var body: some View {
        if item.isAudio {
            VStack(spacing: 32) {
                if let artwork = item.artwork {
                    AsyncImage(url: artwork) { $0.resizable().scaledToFit() } placeholder: { Color.clear }
                        .frame(width: 440, height: 440).clipShape(.rect(cornerRadius: 24))
                } else {
                    Image(systemName: "waveform").font(.system(size: 180)).foregroundStyle(.secondary)
                }
                Text(item.title).font(.title2.bold()).multilineTextAlignment(.center)
                Text(item.subtitle).foregroundStyle(.secondary)
            }
            .padding(80)
            .environment(\.layoutDirection, .rightToLeft)
        }
    }
}
