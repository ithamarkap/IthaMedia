import Foundation

struct ChannelGroup: Hashable, Identifiable, Sendable {
    let name: String
    let items: [MediaItem]
    var id: String { name }
}

enum M3UParser {
    static let ungrouped = "כללי"

    static func parse(_ data: Data, base: URL? = nil) -> [ChannelGroup] {
        let text = String(decoding: data, as: UTF8.self)
        var order: [String] = []
        var groups: [String: [MediaItem]] = [:]
        var info: (title: String, group: String?, logo: URL?)?
        var currentGroup: String?
        var seen = Set<String>()

        text.enumerateLines { raw, _ in
            let line = raw.trimmingCharacters(in: .whitespaces.union(["\u{FEFF}"]))
            if line.hasPrefix("#EXTINF:") {
                info = parseInfo(line)
            } else if line.hasPrefix("#EXTGRP:") {
                currentGroup = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            } else if !line.isEmpty, !line.hasPrefix("#"), let entry = info {
                info = nil
                guard let url = URL(string: line, relativeTo: base)?.absoluteURL,
                      let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
                let group = [entry.group, currentGroup].compactMap { $0 }.first { !$0.isEmpty } ?? ungrouped
                let title = entry.title.isEmpty ? url.lastPathComponent : entry.title
                let item = MediaItem(title: title, subtitle: group, url: url, kind: .iptv, artwork: entry.logo)
                guard seen.insert(group + item.id).inserted else { return }
                if groups[group] == nil { order.append(group) }
                groups[group, default: []].append(item)
            }
        }
        return order.map { ChannelGroup(name: $0, items: groups[$0] ?? []) }
    }

    /// `#EXTINF:-1 tvg-logo="…" group-title="A, B",Name`: the title follows the first comma outside quotes.
    private static func parseInfo(_ line: String) -> (title: String, group: String?, logo: URL?) {
        var inQuotes = false
        var comma: String.Index?
        for i in line.indices {
            if line[i] == "\"" { inQuotes.toggle() }
            if line[i] == ",", !inQuotes { comma = i; break }
        }
        // Unbalanced quotes: fall back to the last comma.
        comma = comma ?? line.lastIndex(of: ",")
        let attributes = comma.map { String(line[..<$0]) } ?? line
        let title = comma.map { String(line[line.index(after: $0)...]).trimmingCharacters(in: .whitespaces) } ?? ""
        return (title, attribute("group-title", in: attributes), attribute("tvg-logo", in: attributes).flatMap(URL.init(string:)))
    }

    private static func attribute(_ name: String, in text: String) -> String? {
        guard let start = text.range(of: name + "=\"", options: .caseInsensitive),
              let end = text[start.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(text[start.upperBound..<end])
    }
}
