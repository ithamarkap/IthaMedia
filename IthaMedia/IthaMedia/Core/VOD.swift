import Foundation

enum Broadcaster: String, CaseIterable, Codable, Identifiable, Sendable {
    case kan, keshet, reshet
    var id: Self { self }
    var title: String {
        switch self {
        case .kan: "כאן 11"
        case .keshet: "קשת 12"
        case .reshet: "רשת 13"
        }
    }
}

struct Show: Codable, Hashable, Identifiable, Sendable {
    let broadcaster: Broadcaster
    let title: String
    /// The show's page (Kan, Keshet) or series number (Reshet).
    let key: String
    let artwork: URL?
    var id: String { broadcaster.rawValue + key }
}

struct ShowRow: Identifiable, Sendable {
    let title: String
    let shows: [Show]
    var id: String { title }
}

struct Season: Hashable, Identifiable, Sendable {
    let title: String
    let key: String
    /// Nil until loaded.
    var episodes: [MediaItem]?
    /// A film with its trailers and extras, where nothing is a "next episode".
    var isFilm = false
    var id: String { key }
}

struct ShowPage: Sendable {
    let summary: String
    let seasons: [Season]
}

/// The broadcasters' own on-demand catalogs, read the way their public sites publish them.
enum VOD {
    static func rows(_ broadcaster: Broadcaster) async throws -> [ShowRow] {
        let rows = switch broadcaster {
        case .kan: try await Kan.rows()
        case .keshet: try await Keshet.rows()
        case .reshet: try await Reshet.rows()
        }
        guard !rows.isEmpty else { throw LoadError.noShows }
        return rows
    }

    static func page(_ show: Show) async throws -> ShowPage {
        let page = switch show.broadcaster {
        case .kan: try await Kan.page(show)
        case .keshet: try await Keshet.page(show)
        case .reshet: try await Reshet.page(show)
        }
        guard !page.seasons.isEmpty else { throw LoadError.noEpisodes }
        return page
    }

    static func episodes(_ season: Season, of show: Show) async throws -> [MediaItem] {
        let episodes = if let known = season.episodes { known } else { switch show.broadcaster {
        case .kan: try await Kan.episodes(season)
        case .keshet: try await Keshet.episodes(season)
        case .reshet: [MediaItem]()
        } }
        guard !episodes.isEmpty else { throw LoadError.noEpisodes }
        guard !season.isFilm else { return episodes }
        return episodes.map { var item = $0; item.series = .init(show: show, season: season.key); return item }
    }

    /// The season of `item` in viewing order. After its last episode comes the following season, if there is one.
    static func queue(for item: MediaItem) async throws -> [MediaItem] {
        guard let series = item.series else { return [] }
        let seasons = try await page(series.show).seasons
        guard let index = seasons.firstIndex(where: { $0.key == series.season }) else { return [] }
        let current = withoutExtras(try await episodes(seasons[index], of: series.show), keeping: item)
        // Seasons are listed newest first.
        guard current.last?.id == item.id, index > 0,
              let following = try? await episodes(seasons[index - 1], of: series.show) else { return current }
        return current + withoutExtras(following, keeping: item)
    }

    /// In viewing order. Seasons of numbered episodes also hold promos and clips, which nobody means by "next".
    static func withoutExtras(_ episodes: [MediaItem], keeping item: MediaItem) -> [MediaItem] {
        let numbered = episodes.filter { number($0) != nil }
        guard numbered.count * 2 > episodes.count, number(item) != nil else { return inOrder(episodes) }
        return inOrder(numbered)
    }

    /// Shows whose title has every typed word, in any order. Punctuation is ignored, so "זבוטינסקי" finds "ז'בוטינסקי".
    static func search(_ query: String, in rows: [ShowRow]) -> [Show] {
        func words(_ text: String) -> [String] {
            text.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "־" })
                .map { $0.filter { $0.isLetter || $0.isNumber } }.filter { !$0.isEmpty }
        }
        let wanted = words(query)
        guard !wanted.isEmpty else { return [] }
        var seen = Set<String>()
        return rows.flatMap(\.shows).filter { show in
            let title = words(show.title).joined(separator: " ")
            return wanted.allSatisfy(title.contains) && seen.insert(show.id).inserted
        }
    }

    /// Stream addresses expire, so an episode is saved as its page and resolved when it is played.
    static func stream(for url: URL) async throws -> URL {
        if url.scheme == Reshet.scheme { return try await Reshet.stream(url) }
        if Kan.isEpisode(url) { return try await Kan.stream(url) }
        if Keshet.isVideo(url) { return try await Keshet.stream(url) }
        return url
    }

    /// Sites list some seasons newest first or by upload date; "next" should always mean the following episode.
    static func inOrder(_ episodes: [MediaItem]) -> [MediaItem] {
        if let ranks = ranks(episodes) { return zip(episodes, ranks).sorted { $0.1 < $1.1 }.map(\.0) }
        return newestFirst(episodes) ? episodes.reversed() : episodes
    }

    /// The same order as `inOrder`, but still starting from the end the site starts from.
    static func forDisplay(_ episodes: [MediaItem]) -> [MediaItem] {
        newestFirst(episodes) ? inOrder(episodes).reversed() : inOrder(episodes)
    }

    /// Channel 12 writes the number and date under the title: "פרק 10 · 23.12.26".
    private static func number(_ item: MediaItem) -> Int? {
        (HTML.first(#"פרק (\d+)"#, item.title) ?? HTML.first(#"פרק (\d+)"#, item.subtitle)).flatMap { Int($0) }
    }

    /// Year, month and day as one sortable number. Daily shows have a date instead of an episode number.
    private static func date(_ item: MediaItem) -> Int? {
        guard let text = HTML.first(#"(\d{1,2}\.\d{1,2}\.\d{2,4})"#, item.title + " " + item.subtitle) else { return nil }
        let parts = text.split(separator: ".").compactMap { Int($0) }
        return ((parts[2] % 100) * 100 + parts[1]) * 100 + parts[0]
    }

    /// Nil unless every episode can be placed.
    private static func ranks(_ episodes: [MediaItem]) -> [Int]? {
        for rank in [number, date] {
            let ranks = episodes.compactMap(rank)
            if ranks.count == episodes.count, Set(ranks).count == ranks.count { return ranks }
        }
        return nil
    }

    private static func newestFirst(_ episodes: [MediaItem]) -> Bool {
        if let ranks = ranks(episodes), let first = ranks.first, let last = ranks.last { return first > last }
        guard let first = episodes.first.flatMap(number), let last = episodes.last.flatMap(number) else { return false }
        return first > last
    }
}

// MARK: - Kan 11

enum Kan {
    private static let index = URL(string: "https://www.kan.org.il/lobby/kan-box/")!
    /// "/s3/" or "/עונה-3/"
    private static let seasonPattern = #"/(?:s|עונה-)(\d+)/$"#

    static func rows() async throws -> [ShowRow] { rows(html: try await Loader.text(index)) }

    static func rows(html: String) -> [ShowRow] {
        html.components(separatedBy: "<h2").dropFirst().compactMap { section in
            guard let title = HTML.first(#"^[^>]*>([\s\S]*?)</h2>"#, section).map(HTML.plain), !title.isEmpty else { return nil }
            var seen = Set<String>()
            let shows = cards(section, base: index).compactMap { card -> Show? in
                // Rows also hold single episodes; those are reached through their show.
                let path = card.url.path(percentEncoded: false)
                guard path.hasPrefix("/content/"), HTML.first(#"/(\d+)/?$"#, path) == nil, HTML.first(seasonPattern, path) == nil,
                      seen.insert(card.url.absoluteString).inserted else { return nil }
                return Show(broadcaster: .kan, title: card.title, key: card.url.absoluteString, artwork: card.artwork)
            }
            return shows.isEmpty ? nil : ShowRow(title: title, shows: shows)
        }
    }

    static func page(_ show: Show) async throws -> ShowPage {
        guard let url = URL(string: show.key) else { throw LoadError.noEpisodes }
        return page(html: try await Loader.text(url), show: show, url: url)
    }

    static func page(html: String, show: Show, url: URL) -> ShowPage {
        let path = url.path(percentEncoded: false)
        var seasons: [Int: Season] = [:]
        for link in HTML.all(#"href="([^"]+)""#, html) {
            guard let link = URL(string: HTML.decode(link), relativeTo: url)?.absoluteURL, link.host() == url.host() else { continue }
            let linkPath = link.path(percentEncoded: false)
            guard linkPath.hasPrefix(path), let number = HTML.first(seasonPattern, linkPath).flatMap({ Int($0) }),
                  linkPath.dropFirst(path.count).filter({ $0 == "/" }).count == 1 else { continue }
            seasons[number] = Season(title: "עונה \(number)", key: link.absoluteString)
        }
        var list = seasons.keys.sorted(by: >).compactMap { seasons[$0] }
        if list.isEmpty {
            // A single film: one "watch" button, plus trailers and extras.
            var items: [MediaItem] = []
            if let main = HTML.first(#"href="([^"]+)" class="hero-vod-cta"#, html).flatMap({ URL(string: HTML.decode($0), relativeTo: url)?.absoluteURL }) {
                items.append(MediaItem(title: show.title, subtitle: Broadcaster.kan.title, url: main, kind: .video, artwork: show.artwork))
            }
            items += episodes(html: html, under: url).filter { !items.map(\.id).contains($0.id) }
            if !items.isEmpty { list = [Season(title: "לצפייה", key: show.key, episodes: items, isFilm: true)] }
        }
        let summary = HTML.first(#"<meta (?:name|property)="(?:og:)?description" content="([^"]*)""#, html).map { HTML.plain(HTML.decode($0)) } ?? ""
        return ShowPage(summary: summary, seasons: list)
    }

    static func episodes(_ season: Season) async throws -> [MediaItem] {
        guard let url = URL(string: season.key) else { return [] }
        return episodes(html: try await Loader.text(url), under: url)
    }

    static func episodes(html: String, under url: URL) -> [MediaItem] {
        let path = url.path(percentEncoded: false)
        var seen = Set<URL>()
        return cards(html, base: url).compactMap { card in
            let cardPath = card.url.path(percentEncoded: false)
            guard cardPath.hasPrefix(path), Int(cardPath.dropFirst(path.count).trimmingCharacters(in: ["/"])) != nil,
                  seen.insert(card.url).inserted else { return nil }
            return MediaItem(title: card.title, subtitle: card.subtitle, url: card.url, kind: .video, artwork: card.artwork)
        }
    }

    static func isEpisode(_ url: URL) -> Bool {
        ["www.kan.org.il", "www.kankids.org.il"].contains(url.host()) && url.path().hasPrefix("/content/")
    }

    static func stream(_ page: URL) async throws -> URL {
        guard let url = stream(html: try await Loader.text(page)) else { throw LoadError.noStream }
        return url
    }

    static func stream(html: String) -> URL? {
        guard var text = HTML.first(#""contentUrl":\s*"([^"]+\.m3u8[^"]*)""#, html) ?? HTML.first(#""hls":\s*"([^"]+\.m3u8[^"]*)""#, html) else { return nil }
        text = HTML.decode(text.replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "\\u0026", with: "&"))
        if text.hasPrefix("//") { text = "https:" + text }
        return URL(string: text)
    }

    private struct Card { let url: URL; let title: String; let subtitle: String; let artwork: URL? }

    private static func cards(_ html: String, base: URL) -> [Card] {
        html.components(separatedBy: "<a class=\"cr-item").dropFirst().compactMap { chunk in
            let chunk = String(chunk.prefix(3000))
            guard let link = HTML.first(#"href="([^"]+)""#, chunk), let url = URL(string: HTML.decode(link), relativeTo: base)?.absoluteURL,
                  let title = HTML.first(#"aria-label="([^"]*)""#, chunk).map(HTML.decode), !title.isEmpty else { return nil }
            return Card(url: url, title: title,
                        subtitle: HTML.first(#"cr-subtitle[^>]*>([^<]*)"#, chunk).map(HTML.plain) ?? "",
                        artwork: HTML.first(#"<img src="([^"]+)""#, chunk).flatMap { URL(string: HTML.decode($0), relativeTo: base)?.absoluteURL })
        }
    }
}

// MARK: - Keshet 12

enum Keshet {
    private static let site = URL(string: "https://www.mako.co.il")!
    private struct Index: Decodable {
        struct Item: Decodable { let title: String?; let pageUrl: String?; let pic: String? }
        let items: [Item]
    }
    private struct Page: Decodable {
        struct SEO: Decodable { let description: String? }
        struct SeasonLink: Decodable { let seasonTitle: String?; let pageUrl: String? }
        struct Menu: Decodable { let vods: [Video]? }
        struct Video: Decodable {
            struct Picture: Decodable { let picUrl: String? }
            let title: String?; let pageUrl: String?; let extraInfo: String?; let pics: [Picture]?
        }
        let seo: SEO?; let seasons: [SeasonLink]?; let menu: [Menu]?
    }

    static func rows() async throws -> [ShowRow] {
        let index = try await load("/mako-vod-index", as: Index.self)
        var seen = Set<String>()
        let shows = index.items.compactMap { item -> Show? in
            guard let title = item.title, let page = item.pageUrl, page.hasPrefix("/"), seen.insert(page).inserted else { return nil }
            return Show(broadcaster: .keshet, title: title, key: page, artwork: item.pic.flatMap { URL(string: $0) })
        }
        return shows.isEmpty ? [] : [ShowRow(title: "כל התוכניות", shows: shows)]
    }

    static func page(_ show: Show) async throws -> ShowPage {
        let page = try await load(show.key, as: Page.self)
        // Listed oldest first; open on the newest, as with the other channels.
        var seasons = (page.seasons ?? []).reversed().compactMap { link -> Season? in
            guard let title = link.seasonTitle, let key = link.pageUrl, key.hasPrefix("/") else { return nil }
            // Years stand alone; plain numbers need the word "season".
            return Season(title: title.count < 4 && Int(title) != nil ? "עונה \(title)" : title, key: key)
        }
        if seasons.isEmpty { seasons = [Season(title: "פרקים", key: show.key, episodes: episodes(page))] }
        return ShowPage(summary: HTML.plain(page.seo?.description ?? ""), seasons: seasons)
    }

    static func episodes(_ season: Season) async throws -> [MediaItem] { episodes(try await load(season.key, as: Page.self)) }

    private static func episodes(_ page: Page) -> [MediaItem] {
        (page.menu?.first?.vods ?? []).compactMap { video in
            guard let title = video.title, let link = video.pageUrl, let url = URL(string: link, relativeTo: site)?.absoluteURL else { return nil }
            return MediaItem(title: title, subtitle: (video.extraInfo ?? "").replacingOccurrences(of: "@", with: " · "), url: url, kind: .video, artwork: video.pics?.first?.picUrl.flatMap { URL(string: $0) })
        }
    }

    private struct VideoPage: Decodable {
        struct Video: Decodable { let itemVcmId: String; let channelId: String; let galleryChannelId: String? }
        let vod: Video
    }
    private struct Media: Decodable {
        struct Source: Decodable { let url: String?; let cdn: String?; let format: String? }
        let media: [Source]?
    }
    private struct Tickets: Decodable {
        struct Ticket: Decodable { let ticket: String? }
        let tickets: [Ticket]?
    }

    static func isVideo(_ url: URL) -> Bool { url.host() == site.host() && url.lastPathComponent.hasPrefix("VOD-") }

    /// Keshet's servers want a short-lived ticket, which mako gives to any visitor without signing in.
    static func stream(_ page: URL) async throws -> URL {
        let video = try await load(page.path(), as: VideoPage.self).vod
        let playlist = site.appending(path: "AjaxPage").appending(queryItems: [
            .init(name: "jspName", value: "playlist.jsp"), .init(name: "vcmid", value: video.itemVcmId),
            .init(name: "videoChannelId", value: video.channelId), .init(name: "galleryChannelId", value: video.galleryChannelId ?? video.itemVcmId),
            .init(name: "isGallery", value: "false"), .init(name: "consumer", value: "web_html5"), .init(name: "encryption", value: "no"),
        ])
        let media: Media = try await Loader.json(URLRequest(url: playlist, timeoutInterval: 10))
        let sources = (media.media ?? []).filter { $0.format?.contains("HLS") == true }
        // Akamai swaps the 15-minute ticket for a day-long one once playback starts, so long viewing is safe there.
        for source in sources.filter({ $0.cdn == "AKAMAI" }) + sources.filter({ $0.cdn != "AKAMAI" }) {
            guard let address = source.url, let cdn = source.cdn, let url = URL(string: address.hasPrefix("//") ? "https:" + address : address),
                  let stream = try? await ticketed(url, cdn: cdn) else { continue }
            return stream
        }
        throw LoadError.noStream
    }

    private static func ticketed(_ url: URL, cdn: String) async throws -> URL {
        let service = URL(string: "https://mass.mako.co.il/ClicksStatistics/entitlementsServicesV2.jsp")!
            .appending(queryItems: [.init(name: "et", value: "gt"), .init(name: "lp", value: url.path()), .init(name: "rv", value: cdn)])
        let reply: Tickets = try await Loader.json(URLRequest(url: service, timeoutInterval: 10))
        guard let ticket = reply.tickets?.first?.ticket?.removingPercentEncoding, !ticket.isEmpty,
              let stream = URL(string: url.absoluteString + (url.query() == nil ? "?" : "&") + ticket) else { throw LoadError.noStream }
        return stream
    }

    private static func load<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        guard let url = URL(string: path, relativeTo: site)?.appending(queryItems: [.init(name: "platform", value: "responsive"), .init(name: "type", value: "service")]) else { throw LoadError.noShows }
        return try await Loader.json(URLRequest(url: url.absoluteURL, timeoutInterval: 20))
    }
}

// MARK: - Reshet 13

enum Reshet {
    static let scheme = "reshet13"
    private static let api = URL(string: "https://5031.frp1.ott.kaltura.com/api_v3/service/")!
    private static let partner = 5031, allShows = 363538, pageSize = 100

    private struct Reply<T: Decodable>: Decodable { let result: T }
    private struct Session: Decodable { let ks: String }
    private struct Assets: Decodable { let totalCount: Int?; let objects: [Asset]? }
    private struct Asset: Decodable {
        struct Value: Decodable {
            let value: String?
            private enum Keys: CodingKey { case value }
            /// Values can also be numbers or flags, which are not needed.
            init(from decoder: Decoder) throws { value = try? decoder.container(keyedBy: Keys.self).decode(String.self, forKey: .value) }
        }
        struct Tag: Decodable { let objects: [Value]? }
        struct Picture: Decodable { let ratio: String?; let url: String? }
        struct File: Decodable { let id: Int; let type: String? }
        let id: Int
        let name: String?
        let description: String?
        let metas: [String: Value]?
        let tags: [String: Tag]?
        let images: [Picture]?
        let mediaFiles: [File]?

        var artwork: URL? {
            guard let url = (images?.first { $0.ratio == "16:9" } ?? images?.first)?.url else { return nil }
            return URL(string: url.replacingOccurrences(of: "http://", with: "https://") + "/width/760/height/428")
        }
    }
    private struct Playback: Decodable {
        struct Source: Decodable { let url: URL? }
        let sources: [Source]?
    }

    static func rows() async throws -> [ShowRow] {
        let assets = try await list(["objectType": "KalturaChannelFilter", "idEqual": allShows])
        var seen = Set<String>()
        let shows = assets.compactMap { asset -> Show? in
            guard let title = asset.name, let series = asset.metas?["SeriesID"]?.value, seen.insert(series).inserted else { return nil }
            return Show(broadcaster: .reshet, title: title, key: series, artwork: asset.artwork)
        }
        return shows.isEmpty ? [] : [ShowRow(title: "כל התוכניות", shows: shows)]
    }

    static func page(_ show: Show) async throws -> ShowPage {
        guard show.key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { throw LoadError.noEpisodes }
        let assets = try await list(["objectType": "KalturaSearchAssetFilter", "kSql": "(and SeriesID='\(show.key)' asset_type='1268')", "orderBy": "START_DATE_DESC"])
        var seasons: [Season] = []
        for asset in assets {
            guard let file = asset.mediaFiles?.first(where: { $0.type == "Hls_fairplay" }), let name = asset.name,
                  let url = URL(string: "\(scheme)://episode/\(asset.id)/\(file.id)") else { continue }
            // "Show, season 8, episode 25: Title" repeats what the screen already says.
            let title = HTML.first(#"(פרק \d+.*)$"#, name) ?? name
            let item = MediaItem(title: title, subtitle: show.title, url: url, kind: .video, artwork: asset.artwork ?? show.artwork)
            let season = asset.tags?["SeasonName"]?.objects?.first?.value ?? "פרקים"
            if let index = seasons.firstIndex(where: { $0.key == season }) { seasons[index].episodes?.append(item) } else {
                seasons.append(Season(title: Int(season) == nil ? season : "עונה \(season)", key: season, episodes: [item]))
            }
        }
        return ShowPage(summary: HTML.plain(assets.first?.metas?["LongSummary"]?.value ?? ""), seasons: seasons)
    }

    /// Asks the broadcaster for permission to play, exactly as its own site does for a visitor who is not signed in.
    static func stream(_ url: URL) async throws -> URL {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2 else { throw LoadError.noStream }
        let reply: Playback = try await call("asset/action/getPlaybackContext", [
            "ks": try await session(), "assetId": parts[0], "assetType": "media",
            "contextDataParams": ["objectType": "KalturaPlaybackContextOptions", "context": "PLAYBACK", "mediaProtocol": "https",
                                  "streamerType": "applehttp", "assetFileIds": parts[1]],
        ])
        guard let stream = reply.sources?.first?.url else { throw LoadError.noStream }
        return stream
    }

    private static func session() async throws -> String {
        let reply: Session = try await call("ottuser/action/anonymousLogin", ["partnerId": partner])
        return reply.ks
    }

    private static func list(_ filter: [String: Any]) async throws -> [Asset] {
        let ks = try await session()
        var all: [Asset] = []
        for page in 1...10 {
            let reply: Assets = try await call("asset/action/list", ["ks": ks, "filter": filter,
                "pager": ["objectType": "KalturaFilterPager", "pageSize": pageSize, "pageIndex": page]])
            let objects = reply.objects ?? []
            all += objects
            if objects.isEmpty || all.count >= reply.totalCount ?? 0 { break }
        }
        return all
    }

    private static func call<T: Decodable>(_ path: String, _ body: [String: Any]) async throws -> T {
        var request = URLRequest(url: api.appending(path: path), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body.merging(["format": 1, "apiVersion": "7.8.1"]) { $1 })
        let reply: Reply<T> = try await Loader.json(request)
        return reply.result
    }
}

// MARK: - Small HTML helpers

enum HTML {
    static func first(_ pattern: String, _ text: String) -> String? { matches(pattern, text, limit: 1).first }
    static func all(_ pattern: String, _ text: String) -> [String] { matches(pattern, text, limit: .max) }

    private static func matches(_ pattern: String, _ text: String, limit: Int) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var found: [String] = []
        regex.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            if let match, let range = Range(match.range(at: 1), in: text) { found.append(String(text[range])) }
            if found.count >= limit { stop.pointee = true }
        }
        return found
    }

    static func plain(_ html: String) -> String {
        decode(html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var text = text
        for code in Set(all(#"&#(x?[0-9A-Fa-f]+);"#, text)) {
            let value = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
            if let scalar = value.flatMap(Unicode.Scalar.init) { text = text.replacingOccurrences(of: "&#\(code);", with: String(Character(scalar))) }
        }
        for (name, value) in [("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: name, with: value)
        }
        return text
    }
}
