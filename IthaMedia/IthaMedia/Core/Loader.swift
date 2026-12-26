import Foundation

enum LoadError: LocalizedError {
    case server(Int), notAPlaylist, notAFeed, notAGuide, badAccount, noShows, noEpisodes, noStream

    var errorDescription: String? {
        switch self {
        case .server(let code): "השרת החזיר שגיאה \(code)"
        case .notAPlaylist: "לא נמצאו ערוצים ברשימה. בדקו את הכתובת ואת פרטי החשבון."
        case .notAGuide: "לא ניתן לקרוא את לוח השידורים"
        case .badAccount: "השרת דחה את שם המשתמש או הסיסמה"
        case .notAFeed: "לא ניתן לקרוא את הפודקאסט"
        case .noShows: "לא ניתן לקרוא את רשימת התוכניות של הערוץ"
        case .noEpisodes: "לא נמצאו פרקים לצפייה"
        case .noStream: "הערוץ אינו מציע את הפרק לצפייה"
        }
    }
}

/// Nonisolated async functions, so large lists are parsed off the main thread.
enum Loader {
    static func playlist(_ playlist: Playlist) async throws -> IPTVList {
        var list: IPTVList
        do {
            guard let account = Xtream(playlist.url) else { throw LoadError.notAPlaylist }
            list = try await account.load()
        } catch LoadError.badAccount {
            throw LoadError.badAccount
        } catch {
            // Not an account, or a server that offers only the plain playlist.
            try Task.checkCancellation()
            let (data, finalURL) = try await fetch(playlist.url, timeout: 60)
            list = M3UParser.parse(data, base: finalURL)
            if list.guides.isEmpty, let guide = Xtream(playlist.url)?.guide { list.guides = [guide] }
        }
        guard !list.channels.isEmpty || !list.films.isEmpty || !list.series.isEmpty else { throw LoadError.notAPlaylist }
        if let guide = playlist.guide { list.guides = [guide] }
        return list
    }

    static func data(_ url: URL, timeout: TimeInterval) async throws -> Data { try await fetch(url, timeout: timeout).0 }

    static func podcast(_ url: URL) async throws -> PodcastFeed {
        let (data, _) = try await fetch(url, timeout: 20)
        guard let feed = PodcastParser.parse(data) else { throw LoadError.notAFeed }
        return feed
    }

    static func text(_ url: URL) async throws -> String {
        String(decoding: try await fetch(url, timeout: 20).0, as: UTF8.self)
    }

    static func json<T: Decodable>(_ request: URLRequest) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await fetch(request).0)
    }

    private static func fetch(_ url: URL, timeout: TimeInterval) async throws -> (Data, URL?) {
        try await fetch(URLRequest(url: url, timeoutInterval: timeout))
    }

    private static func fetch(_ request: URLRequest) async throws -> (Data, URL?) {
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw LoadError.server(http.statusCode) }
        return (data, response.url)
    }
}
