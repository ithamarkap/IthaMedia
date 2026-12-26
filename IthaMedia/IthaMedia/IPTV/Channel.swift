import Foundation

struct Channel: Hashable, Identifiable, Sendable {
    let item: MediaItem
    let number: Int
    let group: String
    /// The channel's ID and name in the programme guide.
    let guideID: String?
    let guideName: String
    /// Seconds to add to the guide's times.
    var guideShift: TimeInterval = 0
    var archive: Archive?

    /// The same stream may be listed in several categories.
    var id: String { group + "\u{1}" + item.id }
    var title: String { item.title }
}

extension Channel {
    /// A channel from the history or the favorites, before its playlist is loaded.
    init(saved item: MediaItem) {
        self.init(item: item, number: 0, group: item.subtitle, guideID: nil, guideName: item.title)
    }
}

struct SeriesEntry: Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    let category: String
    let artwork: URL?
}

/// Everything a playlist or an account offers.
struct IPTVList: Sendable {
    var channels: [Channel] = []
    /// Category names in the provider's order.
    var groups: [String] = []
    var films: [ChannelGroup] = []
    var series: [SeriesEntry] = []
    var guides: [URL] = []
    var expires: Date?
}

/// How one playlist is arranged. Kept with the playlists, in the keychain.
struct IPTVPreferences: Codable, Sendable {
    enum Sort: String, Codable, CaseIterable, Sendable { case playlist, number, name }

    var channelSort = Sort.playlist
    var sortsGroupsByName = false
    var hiddenGroups: Set<String> = []
    /// Categories the user moved, in their new order. Empty until one is moved.
    var groupOrder: [String] = []
    var guideHours = 0
    var lastGroup: String?

    static func key(_ playlist: Playlist) -> String { "iptv-" + playlist.id.uuidString }

    func arrange(_ names: [String]) -> [String] {
        var names = names
        if sortsGroupsByName {
            names.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        } else if !groupOrder.isEmpty {
            let places = Dictionary(groupOrder.enumerated().map { ($1, $0) }) { first, _ in first }
            // Categories the provider added since go last.
            names = names.enumerated().sorted { (places[$0.element] ?? .max, $0.offset) < (places[$1.element] ?? .max, $1.offset) }.map(\.element)
        }
        return names
    }

    func arrange(_ channels: [Channel]) -> [Channel] {
        switch channelSort {
        case .playlist: channels
        case .number: channels.enumerated().sorted { ($0.element.number, $0.offset) < ($1.element.number, $1.offset) }.map(\.element)
        case .name: channels.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }
}
