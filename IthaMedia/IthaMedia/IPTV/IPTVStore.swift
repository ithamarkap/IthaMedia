import Foundation
import Observation

/// One playlist while it is open: its channels as arranged by the user, and its guide.
@MainActor @Observable
final class IPTVStore {
    enum Group: Hashable, Identifiable {
        case favorites, recents, all, named(String)
        var id: Self { self }
        var title: String {
            switch self {
            case .favorites: "מועדפים"
            case .recents: "נצפו לאחרונה"
            case .all: "כל הערוצים"
            case .named(let name): name
            }
        }
    }

    enum GuideState: Equatable { case loading, ready, missing, failed(String) }

    private(set) var playlist: Playlist
    private(set) var list: IPTVList?
    private(set) var error: String?
    private(set) var guideState = GuideState.loading
    /// Visible categories in the user's order.
    private(set) var groups: [String] = []
    /// All categories in the user's order, for the settings screen.
    private(set) var allGroups: [String] = []
    private(set) var channels: [Channel] = []
    var preferences: IPTVPreferences {
        didSet {
            arrange()
            SecureStore.save(preferences, key: IPTVPreferences.key(playlist))
        }
    }

    private var byGroup: [String: [Channel]] = [:]
    private var byItem: [String: Channel] = [:]
    private var guide = TVGuide()
    private var keys: [String: String] = [:]
    @ObservationIgnored private var loadedAt = Date.distantPast
    @ObservationIgnored private var guideAt = Date.distantPast
    @ObservationIgnored private var loading = false

    init(playlist: Playlist) {
        self.playlist = playlist
        preferences = SecureStore.load(IPTVPreferences.self, key: IPTVPreferences.key(playlist)) ?? IPTVPreferences()
    }

    // MARK: Loading

    /// Loads what is missing or old. Runs on its own, so leaving the screen does not stop a long download.
    func refresh(force: Bool = false) {
        guard !loading else { return }
        loading = true
        error = nil
        Task {
            defer { loading = false }
            if force || list == nil || Date.now.timeIntervalSince(loadedAt) > 12 * 3600 {
                do {
                    let loaded = try await Loader.playlist(playlist)
                    list = loaded
                    loadedAt = .now
                    arrange()
                } catch {
                    // An old list is better than none.
                    if list == nil { self.error = error.localizedDescription; return }
                }
            }
            if force || Date.now.timeIntervalSince(guideAt) > 8 * 3600 { await loadGuide(fresh: force) }
        }
    }

    private func loadGuide(fresh: Bool) async {
        guard let list, !list.guides.isEmpty, !list.channels.isEmpty else { guideState = .missing; return }
        if keys.isEmpty { guideState = .loading }
        var merged = TVGuide(), failure: String?
        for url in list.guides {
            do { merged.merge(try await TVGuide.load(url, for: list.channels, fresh: fresh)) } catch { failure = error.localizedDescription }
        }
        guard !merged.programmes.isEmpty else {
            if keys.isEmpty { guideState = failure.map(GuideState.failed) ?? .missing }
            return
        }
        let ready = merged, channels = list.channels
        keys = await Task.detached { Dictionary(channels.compactMap { channel in ready.key(for: channel).map { (channel.id, $0) } }) { first, _ in first } }.value
        guide = merged
        guideAt = .now
        guideState = keys.isEmpty ? .missing : .ready
    }

    func replace(_ playlist: Playlist) {
        self.playlist = playlist
        keys = [:]
        refresh(force: true)
    }

    // MARK: Arranging

    private func arrange() {
        guard let list else { return }
        allGroups = preferences.arrange(list.groups)
        groups = allGroups.filter { !preferences.hiddenGroups.contains($0) }
        byGroup = Dictionary(grouping: list.channels, by: \.group).mapValues(preferences.arrange)
        channels = preferences.arrange(list.channels.filter { !preferences.hiddenGroups.contains($0.group) })
        byItem = Dictionary(list.channels.map { ($0.item.id, $0) }) { first, _ in first }
    }

    func move(_ group: String, by offset: Int) {
        var order = allGroups
        guard let from = order.firstIndex(of: group), order.indices.contains(from + offset) else { return }
        order.swapAt(from, from + offset)
        var changed = preferences
        changed.sortsGroupsByName = false
        changed.groupOrder = order
        preferences = changed
    }

    func setHidden(_ group: String, _ hidden: Bool) {
        if hidden { preferences.hiddenGroups.insert(group) } else { preferences.hiddenGroups.remove(group) }
    }

    /// The full channel of a saved item, once the list is loaded.
    func channel(for item: MediaItem) -> Channel? { byItem[item.id] }

    func channels(in group: Group, library: Library) -> [Channel] {
        switch group {
        // Saved items know only their address, so look up the full channel.
        case .favorites: library.favorites.compactMap { byItem[$0.id] }
        case .recents: library.recents.compactMap { byItem[$0.id] }
        case .all: channels
        case .named(let name): byGroup[name] ?? []
        }
    }

    // MARK: Guide

    private func shift(_ channel: Channel) -> TimeInterval { channel.guideShift + Double(preferences.guideHours) * 3600 }
    func hasGuide(_ channel: Channel) -> Bool { keys[channel.id] != nil }

    func programme(on channel: Channel, at date: Date) -> Programme {
        let shift = shift(channel)
        return Self.moved(TVGuide.block(in: base(channel), at: date - shift), shift)
    }

    func programmes(on channel: Channel, from start: Date, to end: Date) -> [Programme] {
        let shift = shift(channel)
        let blocks = TVGuide.blocks(in: base(channel), from: start - shift, to: end - shift)
        return shift == 0 ? blocks : blocks.map { Self.moved($0, shift) }
    }

    private func base(_ channel: Channel) -> [Programme] { keys[channel.id].flatMap { guide.programmes[$0] } ?? [] }

    private static func moved(_ programme: Programme, _ shift: TimeInterval) -> Programme {
        shift == 0 ? programme : Programme(start: programme.start + shift, end: programme.end + shift, title: programme.title, details: programme.details)
    }

    /// Programmes on now or later whose name matches, soonest first.
    func search(_ text: String) -> [(channel: Channel, programme: Programme)] {
        let now = Date.now
        var found: [(channel: Channel, programme: Programme)] = [], seen = Set<String>()
        for channel in channels {
            // Copies of a channel in other qualities share a guide.
            guard let key = keys[channel.id], seen.insert(key).inserted else { continue }
            let shift = shift(channel)
            for programme in guide.programmes[key] ?? [] where programme.end + shift > now && programme.title.localizedCaseInsensitiveContains(text) {
                found.append((channel, Self.moved(programme, shift)))
            }
        }
        return Array(found.sorted { $0.programme.start < $1.programme.start }.prefix(60))
    }
}

extension Channel {
    /// Whether the provider still keeps this programme.
    func canReplay(_ programme: Programme, now: Date = .now) -> Bool {
        guard let archive else { return false }
        return programme.start < now && programme.start > now - Double(archive.days) * 86400
    }
}

extension Programme {
    var name: String { isBlank ? "אין מידע" : title }
    var times: String { "\(Self.clock(start))–\(Self.clock(end))" }
    func progress(at date: Date) -> Double { min(1, max(0, date.timeIntervalSince(start) / max(1, end.timeIntervalSince(start)))) }

    static func clock(_ date: Date) -> String { date.formatted(Date.FormatStyle(locale: Locale(identifier: "he")).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }
    static func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "היום" }
        if Calendar.current.isDateInYesterday(date) { return "אתמול" }
        if Calendar.current.isDateInTomorrow(date) { return "מחר" }
        return date.formatted(Date.FormatStyle(locale: Locale(identifier: "he")).weekday(.wide).day().month(.defaultDigits))
    }
}
