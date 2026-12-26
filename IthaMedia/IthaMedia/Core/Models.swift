import CryptoKit
import Foundation

struct MediaItem: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case tv, radio, episode, iptv, video }

    let id: String
    let title: String
    let subtitle: String
    let url: URL
    let kind: Kind
    let artwork: URL?
    /// The season an on-demand episode belongs to, so the next one can be found from anywhere, such as recently watched.
    var series: Series?

    struct Series: Codable, Hashable, Sendable { let show: Show; let season: String }

    init(title: String, subtitle: String = "", url: URL, kind: Kind, artwork: URL? = nil) {
        // Hashed so IDs can be stored anywhere without exposing credentials embedded in IPTV URLs.
        id = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        self.title = title
        self.subtitle = subtitle
        self.url = url
        self.kind = kind
        self.artwork = artwork
    }

    /// Live channels and stations, as opposed to what can be watched at any time.
    var isLive: Bool {
        switch kind {
        case .tv, .radio: true
        case .episode, .video: false
        case .iptv: !Self.isFilm(url)
        }
    }

    /// Playlists mix films with live channels. Live streams have no file type, or the types used for streaming.
    static func isFilm(_ url: URL) -> Bool {
        ["mp4", "mkv", "avi", "mov", "m4v", "wmv", "flv"].contains(url.pathExtension.lowercased()) || url.pathComponents.contains("movie") || url.pathComponents.contains("series")
    }

    var isAudio: Bool { kind == .radio || kind == .episode }
    /// Own playlists mix live channels with films, which only the stream's length can tell apart.
    func isResumable(duration: Double) -> Bool {
        kind == .episode || kind == .video || (kind == .iptv && duration.isFinite && duration > 600)
    }
}

struct Catalog: Sendable {
    struct Entry: Decodable {
        let title: String
        let subtitle: String
        let url: URL
        /// Names the pictures "logo-….jpg" in the app and "tile-….jpg" in the home screen extension.
        let logo: String?
        /// The channel's key in the programme guide.
        let guide: String?
    }
    private struct File: Decodable { let tv: [Entry]; let radio: [Entry]; let podcasts: [Entry] }

    struct Podcast: Hashable, Identifiable, Sendable {
        let title: String
        let subtitle: String
        let feed: URL
        let logo: String?
        var id: URL { feed }
    }

    let tv: [MediaItem]
    let radio: [MediaItem]
    let podcasts: [Podcast]
    /// The built-in channels by item ID, so items saved before logos existed get theirs too.
    let channels: [String: Entry]

    /// The catalog ships inside the app, so failing to read it is a build mistake.
    static let builtIn = try! Catalog(data: Data(contentsOf: Bundle.main.url(forResource: "catalog", withExtension: "json")!))

    init(data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        tv = file.tv.map { MediaItem(title: $0.title, subtitle: $0.subtitle, url: $0.url, kind: .tv) }
        radio = file.radio.map { MediaItem(title: $0.title, subtitle: $0.subtitle, url: $0.url, kind: .radio) }
        channels = Dictionary(zip(tv + radio, file.tv + file.radio).map { ($0.id, $1) }) { first, _ in first }
        podcasts = file.podcasts.map { Podcast(title: $0.title, subtitle: $0.subtitle, feed: $0.url, logo: $0.logo) }
    }
}

struct Playlist: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let url: URL
    /// A programme guide to use instead of the provider's own.
    var guide: URL?

    init(name: String, url: URL, guide: URL? = nil) {
        id = UUID()
        self.name = name
        self.url = url
        self.guide = guide
    }

    /// Accepts "example.com/list.m3u" as well as full addresses.
    static func webURL(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host()?.isEmpty == false else { return nil }
        return url
    }

    /// Xtream servers expose the account as an M3U. HLS output is requested because AVPlayer cannot play raw MPEG-TS.
    static func xtreamURL(server: String, user: String, password: String) -> URL? {
        guard !user.isEmpty, !password.isEmpty, let base = webURL(server),
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = "/get.php"
        parts.queryItems = [
            .init(name: "username", value: user), .init(name: "password", value: password),
            .init(name: "type", value: "m3u_plus"), .init(name: "output", value: "m3u8"),
        ]
        // URLComponents leaves "+" alone, but servers read it as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }
}
