import Foundation

/// How a provider serves programmes that were already broadcast (catch-up), and how far back.
struct Archive: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        /// A whole address, or a part added to the live one, with placeholders such as `{utc}`.
        case template(String), append(String)
        /// The live address with `utc` and `lutc` added.
        case shift
        case flussonic
        /// Xtream servers expect the start in their own time zone.
        case xtream(TimeZone)
    }

    let kind: Kind
    let days: Int

    /// Xtream servers start on the whole minute.
    func begins(_ start: Date) -> Date {
        if case .xtream = kind { Date(timeIntervalSince1970: (start.timeIntervalSince1970 / 60).rounded(.down) * 60) } else { start }
    }

    func url(live: URL, from start: Date, to end: Date, now: Date = .now) -> URL? {
        let text = live.absoluteString
        switch kind {
        case .template(let source): return URL(string: Self.fill(source, start, end, now))
        case .append(let source): return URL(string: text + Self.fill(source, start, end, now))
        case .shift:
            return URL(string: text + (text.contains("?") ? "&" : "?") + "utc=\(Int(start.timeIntervalSince1970))&lutc=\(Int(now.timeIntervalSince1970))")
        case .flussonic:
            guard var parts = URLComponents(url: live, resolvingAgainstBaseURL: false) else { return nil }
            var path = parts.percentEncodedPath.components(separatedBy: "/")
            guard let file = path.popLast() else { return nil }
            let stem = file.hasSuffix(".m3u8") ? String(file.dropLast(5)) : "index"
            path.append("\(stem)-\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince(start))).m3u8")
            parts.percentEncodedPath = path.joined(separator: "/")
            return parts.url
        case .xtream(let zone):
            guard var parts = URLComponents(url: live, resolvingAgainstBaseURL: false) else { return nil }
            var path = parts.percentEncodedPath.components(separatedBy: "/").filter { !$0.isEmpty }
            guard path.count >= 3 else { return nil }
            let stream = path.removeLast().components(separatedBy: ".")[0], password = path.removeLast(), user = path.removeLast()
            if path.last == "live" { path.removeLast() }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = zone
            format.dateFormat = "yyyy-MM-dd:HH-mm"
            // The start is cut to a whole minute, so count from there or the end would be lost.
            let minutes = max(1, Int((end.timeIntervalSince(begins(start)) / 60).rounded(.up)))
            parts.percentEncodedPath = "/" + (path + ["timeshift", user, password, "\(minutes)", format.string(from: start), stream + ".m3u8"]).joined(separator: "/")
            return parts.url
        }
    }

    private static func fill(_ source: String, _ start: Date, _ end: Date, _ now: Date) -> String {
        source.replacing(#/\$?\{([A-Za-z]+)(?::([^}]+))?\}/#) { match -> String in
            let option = match.2.map(String.init)
            func time(_ date: Date) -> String { option.map { stamp(date, $0) } ?? "\(Int(date.timeIntervalSince1970))" }
            func length(_ seconds: TimeInterval) -> String { "\(Int(seconds) / max(1, option.flatMap { Int($0) } ?? 1))" }
            switch String(match.1) {
            case "utc", "start": return time(start)
            case "utcend", "end": return time(end)
            case "lutc", "now", "timestamp": return time(now)
            case "duration": return length(end.timeIntervalSince(start))
            case "offset": return length(now.timeIntervalSince(start))
            case let part where part.count == 1 && "YmdHMS".contains(part): return stamp(start, part)
            default: return String(match.0)
            }
        }
    }

    /// `Y-m-d` and similar, in local time as other players do.
    private static func stamp(_ date: Date, _ pattern: String) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let values: [Character: Int?] = ["Y": parts.year, "m": parts.month, "d": parts.day, "H": parts.hour, "M": parts.minute, "S": parts.second]
        return pattern.map { letter in values[letter].flatMap { $0 }.map { String(format: "%02d", $0) } ?? String(letter) }.joined()
    }
}
