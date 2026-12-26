import Foundation

struct PodcastFeed: Sendable {
    var artwork: URL?
    var episodes: [MediaItem] = []
}

final class PodcastParser: NSObject, XMLParserDelegate {
    private var feed = PodcastFeed()
    private var inItem = false
    private var text = ""
    private var title = ""
    private var date = ""
    private var enclosure: URL?
    private var artwork: URL?
    private let limit: Int

    private init(limit: Int) { self.limit = limit }

    /// Returns nil when the data is not a readable feed.
    static func parse(_ data: Data, limit: Int = 100) -> PodcastFeed? {
        let delegate = PodcastParser(limit: limit)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        let finished = parser.parse()
        // Stopping at the limit reports as a failure, but the episodes are good.
        return finished || !delegate.feed.episodes.isEmpty ? delegate.feed : nil
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        text = ""
        switch name {
        case "item":
            inItem = true
            title = ""; date = ""; enclosure = nil; artwork = nil
        case "enclosure":
            enclosure = attributes["url"].flatMap(URL.init(string:))
        case "itunes:image":
            let url = attributes["href"].flatMap(URL.init(string:))
            if inItem { artwork = url } else { feed.artwork = url }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA data: Data) { text += String(decoding: data, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard inItem else { return }
        switch name {
        case "title": title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "pubDate": date = Self.displayDate(text.trimmingCharacters(in: .whitespacesAndNewlines))
        case "item":
            inItem = false
            guard let enclosure else { return }
            feed.episodes.append(MediaItem(title: title, subtitle: date, url: enclosure, kind: .episode, artwork: artwork ?? feed.artwork))
            if feed.episodes.count >= limit { parser.abortParsing() }
        default: break
        }
    }

    private static let input: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    private static let output: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "he_IL")
        f.dateStyle = .long
        return f
    }()

    private static func displayDate(_ text: String) -> String {
        input.date(from: text).map(output.string(from:)) ?? ""
    }
}
