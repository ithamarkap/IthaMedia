import Foundation
import Observation

/// Favorites, recents, playlists and watch positions.
@MainActor @Observable
final class Library {
    private(set) var favorites: [MediaItem]
    private(set) var recents: [MediaItem] { didSet { ShelfWriter.update(recents) } }
    private(set) var playlists: [Playlist]
    private(set) var reminders: [Reminder]
    /// Set when the keychain refuses a write, so the user knows a change will not survive a restart.
    var saveFailed = false
    /// Goes up with every reset, so the screens can start over too.
    private(set) var resets = 0

    private var positions: [String: Double]

    init() {
        favorites = SecureStore.load([MediaItem].self, key: "favorites") ?? []
        recents = SecureStore.load([MediaItem].self, key: "recents") ?? []
        playlists = SecureStore.load([Playlist].self, key: "playlists") ?? []
        reminders = (SecureStore.load([Reminder].self, key: "reminders") ?? []).filter { $0.start > .now }
        // Kept with the recents: the keychain outlives reinstalling the app, while user defaults, used by version 1.0, do not.
        positions = SecureStore.load([String: Double].self, key: "positions")
            ?? UserDefaults.standard.dictionary(forKey: "positions") as? [String: Double] ?? [:]
        ShelfWriter.update(recents)
    }

    func isFavorite(_ item: MediaItem) -> Bool { favorites.contains { $0.id == item.id } }

    func toggleFavorite(_ item: MediaItem) {
        if isFavorite(item) { favorites.removeAll { $0.id == item.id } } else { favorites.append(item) }
        save(favorites, "favorites")
    }

    func addRecent(_ item: MediaItem) {
        // Live and on-demand items are shown apart, so one kind must not push out the other.
        let all = [item] + recents.filter { $0.id != item.id }
        let kept = Set((all.filter(\.isLive).prefix(20) + all.filter { !$0.isLive }.prefix(20)).map(\.id))
        recents = all.filter { kept.contains($0.id) }
        save(recents, "recents")
    }

    func removeRecent(_ item: MediaItem) {
        recents.removeAll { $0.id == item.id }
        save(recents, "recents")
    }

    func add(_ playlist: Playlist) {
        playlists.append(playlist)
        save(playlists, "playlists")
    }

    func remove(_ playlist: Playlist) {
        playlists.removeAll { $0.id == playlist.id }
        save(playlists, "playlists")
        SecureStore.remove(key: IPTVPreferences.key(playlist))
    }

    func update(_ playlist: Playlist) {
        guard let position = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        playlists[position] = playlist
        save(playlists, "playlists")
    }

    func toggleReminder(_ reminder: Reminder) {
        if reminders.contains(reminder) { reminders.removeAll { $0 == reminder } } else { reminders.append(reminder) }
        save(reminders, "reminders")
    }

    /// The next reminder whose programme is starting. Those missed by more than 10 minutes are dropped.
    func takeDueReminder() -> Reminder? {
        let due = reminders.filter { $0.start <= .now + 5 }.sorted { $0.start < $1.start }
        guard !due.isEmpty else { return nil }
        let next = due.first { $0.start > .now - 600 }
        reminders.removeAll { $0 == next || $0.start <= .now - 600 }
        save(reminders, "reminders")
        return next
    }

    func position(for item: MediaItem) -> Double? { positions[item.id] }

    func setPosition(_ seconds: Double?, for item: MediaItem) {
        guard positions[item.id] != seconds else { return }
        positions[item.id] = seconds
        SecureStore.save(positions, key: "positions")
    }

    /// Back to how the app is after a first install.
    func reset() {
        let erased = SecureStore.eraseAll()
        UserDefaults.standard.removeObject(forKey: "positions")
        // Downloaded playlists are cached under their address, which can contain the account password.
        URLCache.shared.removeAllCachedResponses()
        HTTPCookieStorage.shared.removeCookies(since: .distantPast)
        favorites = []
        positions = [:]
        playlists = []
        reminders = []
        TVGuide.eraseSaved()
        recents = []
        ShelfWriter.eraseTiles()
        resets += 1
        if !erased { saveFailed = true }
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if !SecureStore.save(value, key: key) { saveFailed = true }
    }
}
