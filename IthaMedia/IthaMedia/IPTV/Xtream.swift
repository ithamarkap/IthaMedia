import Foundation

/// An account on an Xtream server. Unlike the plain playlist, its interface tells which channels have catch-up.
struct Xtream: Sendable {
    private let base: URLComponents
    private let user: String
    private let password: String

    /// Accounts are saved as playlist addresses (`…/get.php?username=…&password=…`).
    init?(_ playlist: URL) {
        guard var parts = URLComponents(url: playlist, resolvingAgainstBaseURL: false), parts.path.hasSuffix("/get.php") else { return nil }
        func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        guard let user = value("username"), let password = value("password") else { return nil }
        self.user = user
        self.password = password
        parts.path = String(parts.path.dropLast(8))
        parts.queryItems = nil
        base = parts
    }

    /// Some servers (Dispatcharr) leave out past programmes unless asked. Others ignore the question.
    var guide: URL? { address("xmltv.php", ["prev_days": "7"]) }

    func load() async throws -> IPTVList {
        guard let account = try await object(nil) as? [String: Any], let info = account["user_info"] as? [String: Any] else { throw LoadError.notAPlaylist }
        if Self.int(info["auth"]) == 0 { throw LoadError.badAccount }
        let zone = Self.text((account["server_info"] as? [String: Any])?["timezone"]).flatMap(TimeZone.init(identifier:)) ?? .gmt
        async let liveNames = categories("get_live_categories")
        async let live = rows("get_live_streams")
        let names = try await liveNames
        var list = IPTVList(expires: Self.text(info["exp_date"]).flatMap(Double.init).map(Date.init(timeIntervalSince1970:)))
        list.channels = try await live.enumerated().compactMap { position, row in channel(row, position, names.names, zone) }
        let used = Set(list.channels.map(\.group))
        list.groups = names.order.filter(used.contains) + (used.contains(M3UParser.ungrouped) ? [M3UParser.ungrouped] : [])
        list.guides = [guide].compactMap { $0 }
        // Accounts without films or series answer with an error or an empty list.
        async let films = films()
        async let series = series()
        (list.films, list.series) = await (films, series)
        guard !list.channels.isEmpty || !list.films.isEmpty || !list.series.isEmpty else { throw LoadError.notAPlaylist }
        return list
    }

    func episodes(of entry: SeriesEntry) async throws -> [ChannelGroup] {
        guard let info = try await object("get_series_info", ["series_id": entry.id]) as? [String: Any] else { throw LoadError.noEpisodes }
        // Seasons come as an object by number, or as a plain list.
        let seasons: [(String, [Any])] = if let named = info["episodes"] as? [String: [Any]] { named.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) } } else {
            (info["episodes"] as? [[Any]] ?? []).enumerated().map { ("\($0 + 1)", $1) }
        }
        let groups = seasons.map { season, rows in
            ChannelGroup(name: "עונה \(season)", items: rows.compactMap { $0 as? [String: Any] }.compactMap { row in
                guard let id = Self.text(row["id"]), let url = stream("series", id, Self.text(row["container_extension"]) ?? "mp4") else { return nil }
                let number = Self.text(row["episode_num"]).map { "פרק \($0)" }
                let image = Self.text((row["info"] as? [String: Any])?["movie_image"]).flatMap(URL.init(string:))
                return MediaItem(title: Self.text(row["title"]) ?? number ?? entry.title, subtitle: [entry.title, "עונה \(season)", number].compactMap { $0 }.joined(separator: " · "),
                                 url: url, kind: .iptv, artwork: image ?? entry.artwork)
            })
        }.filter { !$0.items.isEmpty }
        guard !groups.isEmpty else { throw LoadError.noEpisodes }
        return groups
    }

    private func channel(_ row: [String: Any], _ position: Int, _ names: [String: String], _ zone: TimeZone) -> Channel? {
        guard let id = Self.text(row["stream_id"]), let url = stream("live", id, "m3u8") else { return nil }
        let title = Self.text(row["name"]) ?? id
        let group = Self.text(row["category_id"]).flatMap { names[$0] } ?? M3UParser.ungrouped
        let days = Self.int(row["tv_archive"]) == 1 ? Self.int(row["tv_archive_duration"]) ?? 0 : 0
        return Channel(item: MediaItem(title: title, subtitle: group, url: url, kind: .iptv, artwork: Self.text(row["stream_icon"]).flatMap(URL.init(string:))),
                       number: Self.int(row["num"]) ?? position + 1, group: group, guideID: Self.text(row["epg_channel_id"]), guideName: title,
                       archive: days > 0 ? Archive(kind: .xtream(zone), days: days) : nil)
    }

    private func films() async -> [ChannelGroup] {
        guard let names = try? await categories("get_vod_categories"), let rows = try? await rows("get_vod_streams") else { return [] }
        var groups: [String: [MediaItem]] = [:]
        for row in rows {
            guard let id = Self.text(row["stream_id"]), let url = stream("movie", id, Self.text(row["container_extension"]) ?? "mp4") else { continue }
            let group = Self.text(row["category_id"]).flatMap { names.names[$0] } ?? M3UParser.ungrouped
            groups[group, default: []].append(MediaItem(title: Self.text(row["name"]) ?? id, subtitle: group, url: url, kind: .iptv,
                                                        artwork: Self.text(row["stream_icon"]).flatMap(URL.init(string:))))
        }
        return (names.order + [M3UParser.ungrouped]).compactMap { name in groups[name].map { ChannelGroup(name: name, items: $0) } }
    }

    private func series() async -> [SeriesEntry] {
        guard let names = try? await categories("get_series_categories"), let rows = try? await rows("get_series") else { return [] }
        return rows.compactMap { row in
            guard let id = Self.text(row["series_id"]) else { return nil }
            return SeriesEntry(id: id, title: Self.text(row["name"]) ?? id, category: Self.text(row["category_id"]).flatMap { names.names[$0] } ?? M3UParser.ungrouped,
                               artwork: Self.text(row["cover"]).flatMap(URL.init(string:)))
        }
    }

    // MARK: Requests

    private func address(_ file: String, _ query: [String: String] = [:]) -> URL? {
        var parts = base
        parts.path += "/" + file
        parts.queryItems = [.init(name: "username", value: user), .init(name: "password", value: password)] + query.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" alone, but servers read it as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    private func stream(_ kind: String, _ id: String, _ type: String) -> URL? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let path = [kind, user, password, "\(id).\(type)"].map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }
        var parts = base
        parts.percentEncodedPath += "/" + path.joined(separator: "/")
        return parts.url
    }

    private func object(_ action: String?, _ query: [String: String] = [:]) async throws -> Any {
        var query = query
        query["action"] = action
        guard let url = address("player_api.php", query) else { throw LoadError.notAPlaylist }
        return try JSONSerialization.jsonObject(with: try await Loader.data(url, timeout: 60), options: .fragmentsAllowed)
    }

    private func rows(_ action: String) async throws -> [[String: Any]] {
        let answer = try await object(action)
        return (answer as? [Any] ?? (answer as? [String: Any]).map { Array($0.values) } ?? []).compactMap { $0 as? [String: Any] }
    }

    private func categories(_ action: String) async throws -> (names: [String: String], order: [String]) {
        var names: [String: String] = [:], order: [String] = []
        for row in try await rows(action) {
            guard let id = Self.text(row["category_id"]), let name = Self.text(row["category_name"]) else { continue }
            names[id] = name
            if !order.contains(name) { order.append(name) }
        }
        return (names, order)
    }

    /// Servers send the same field as text on one channel and as a number on the next.
    private static func text(_ value: Any?) -> String? {
        let text = (value as? String ?? (value as? NSNumber)?.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    private static func int(_ value: Any?) -> Int? { text(value).flatMap { Int($0) } }
}
