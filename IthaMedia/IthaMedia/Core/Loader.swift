import Foundation

enum LoadError: LocalizedError {
    case server(Int), notAPlaylist, notAFeed, noShows, noEpisodes, noStream

    var errorDescription: String? {
        switch self {
        case .server(let code): "השרת החזיר שגיאה \(code)"
        case .notAPlaylist: "לא נמצאו ערוצים ברשימה. בדקו את הכתובת ואת פרטי החשבון."
        case .notAFeed: "לא ניתן לקרוא את הפודקאסט"
        case .noShows: "לא ניתן לקרוא את רשימת התוכניות של הערוץ"
        case .noEpisodes: "לא נמצאו פרקים לצפייה"
        case .noStream: "הערוץ אינו מציע את הפרק לצפייה"
        }
    }
}

/// Nonisolated async functions, so large lists are parsed off the main thread.
enum Loader {
    static func playlist(_ url: URL) async throws -> [ChannelGroup] {
        let (data, finalURL) = try await fetch(url, timeout: 60)
        let groups = M3UParser.parse(data, base: finalURL)
        guard !groups.isEmpty else { throw LoadError.notAPlaylist }
        return groups
    }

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
