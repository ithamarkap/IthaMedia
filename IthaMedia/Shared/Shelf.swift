import Foundation

/// The recently watched list as the Apple TV home screen sees it. Holds no stream addresses, which can contain
/// account passwords; the home screen sends back only the item's ID.
struct ShelfEntry: Codable {
    let id: String
    let title: String
    let image: URL?
    /// For built-in channels and stations: the logo to show, and the channel's key in the programme guide.
    var logo: String?
    var guide: String?
    /// Missing in lists saved by versions before 1.7.
    var live: Bool?
}

/// Written by the home screen extension each time it runs, so Settings can tell whether the row works.
struct ShelfVisit: Codable {
    let date: Date
    let items: Int
}

/// Passes the list to the home screen extension by every route the signature allows. The App Group is the usual one,
/// but signing with somebody else's profile replaces it, and may leave the keychain as the only shared place.
enum Shelf {
    private static let scheme = "ithamedia"
    private static let listKey = "recents", visitKey = "visit"

    /// The first group this copy is really allowed to use.
    private static let group: (id: String, folder: URL)? = {
        // Must match the App Group in both entitlements files.
        for id in ["group.com.ithamarkap.ithamedia"] + profileGroups() {
            if let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) { return (id, folder) }
        }
        return nil
    }()

    /// A group from a profile can be shared with other apps, hence the app's own folder.
    static var tiles: URL? { group?.folder.appending(path: "Library/Caches/ithamedia-shelf", directoryHint: .isDirectory) }

    static func save(_ entries: [ShelfEntry]) { write(entries, listKey) }
    static func load() -> [ShelfEntry] { read([ShelfEntry].self, listKey) ?? [] }
    static func recordVisit(items: Int) { write(ShelfVisit(date: .now, items: items), visitKey) }
    static func lastVisit() -> ShelfVisit? { read(ShelfVisit.self, visitKey) }

    static func link(_ id: String) -> URL { URL(string: "\(scheme)://play/\(id)")! }
    static func id(from link: URL) -> String? { link.scheme == scheme && link.host() == "play" ? link.lastPathComponent : nil }

    private static func write<T: Encodable>(_ value: T, _ key: String) {
        if let group { UserDefaults(suiteName: group.id)?.set(try? JSONEncoder().encode(value), forKey: "ithamedia." + key) }
        SecureStore.save(value, key: "shelf." + key)
    }

    private static func read<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        if let group, let data = UserDefaults(suiteName: group.id)?.data(forKey: "ithamedia." + key),
           let value = try? JSONDecoder().decode(type, from: data) { return value }
        return SecureStore.load(type, key: "shelf." + key)
    }

    /// The groups listed in the profile the app was signed with: a property list wrapped in a signature.
    private static func profileGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8)), start.lowerBound < end.upperBound,
              let profile = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let rights = profile["Entitlements"] as? [String: Any] else { return [] }
        return (rights["com.apple.security.application-groups"] as? [String] ?? []).sorted()
    }
}
