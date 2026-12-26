import Foundation

struct ChannelGroup: Hashable, Identifiable, Sendable {
    let name: String
    let items: [MediaItem]
    var id: String { name }
}

enum M3UParser {
    static let ungrouped = "כללי"

    static func parse(_ data: Data, base: URL? = nil) -> IPTVList {
        let text = String(decoding: data, as: UTF8.self)
        var list = IPTVList()
        var header: [String: String] = [:]
        var info: (title: String, values: [String: String])?
        var currentGroup: String?
        var seen = Set<String>(), knownGroups = Set<String>()
        var films: [String: [MediaItem]] = [:], filmOrder: [String] = []

        text.enumerateLines { raw, _ in
            let line = raw.trimmingCharacters(in: .whitespaces.union(["\u{FEFF}"]))
            if line.hasPrefix("#EXTINF:") {
                info = parseInfo(line)
            } else if line.hasPrefix("#EXTM3U") {
                header = attributes(line)
                let guides = header["url-tvg"] ?? header["x-tvg-url"] ?? header["tvg-url"] ?? ""
                list.guides = guides.split(separator: ",").compactMap { URL(string: $0.trimmingCharacters(in: .whitespaces), relativeTo: base)?.absoluteURL }
            } else if line.hasPrefix("#EXTGRP:") {
                currentGroup = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            } else if !line.isEmpty, !line.hasPrefix("#"), let entry = info {
                info = nil
                guard let url = URL(string: line, relativeTo: base)?.absoluteURL,
                      let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
                let values = entry.values
                let group = [values["group-title"], currentGroup].compactMap { $0 }.first { !$0.isEmpty } ?? ungrouped
                let title = entry.title.isEmpty ? url.lastPathComponent : entry.title
                let item = MediaItem(title: title, subtitle: group, url: url, kind: .iptv, artwork: values["tvg-logo"].flatMap(URL.init(string:)))
                guard seen.insert(group + item.id).inserted else { return }
                if isFilm(url) {
                    if films[group] == nil { filmOrder.append(group) }
                    films[group, default: []].append(item)
                    return
                }
                if knownGroups.insert(group).inserted { list.groups.append(group) }
                list.channels.append(Channel(
                    item: item, number: values["tvg-chno"].flatMap { Int($0) } ?? list.channels.count + 1, group: group,
                    guideID: values["tvg-id"].flatMap { $0.isEmpty ? nil : $0 }, guideName: values["tvg-name"] ?? title,
                    guideShift: (values["tvg-shift"].flatMap(Double.init) ?? 0) * 3600, archive: archive(values, header, url)))
            }
        }
        list.films = filmOrder.map { ChannelGroup(name: $0, items: films[$0] ?? []) }
        return list
    }

    /// Playlists mix films with live channels. Live streams have no file type, or the types used for streaming.
    private static func isFilm(_ url: URL) -> Bool {
        ["mp4", "mkv", "avi", "mov", "m4v", "wmv", "flv"].contains(url.pathExtension.lowercased()) || url.pathComponents.contains("movie") || url.pathComponents.contains("series")
    }

    /// Catch-up may be described on each channel, or once for all in the first line.
    private static func archive(_ values: [String: String], _ header: [String: String], _ url: URL) -> Archive? {
        func value(_ names: String...) -> String? { names.lazy.compactMap { values[$0] }.first { !$0.isEmpty } ?? names.lazy.compactMap { header[$0] }.first { !$0.isEmpty } }
        let days = value("catchup-days", "tvg-rec", "timeshift").flatMap { Int($0) }
        let source = value("catchup-source") ?? ""
        guard let type = value("catchup", "catchup-type")?.lowercased() ?? (days == nil ? nil : "shift"), days != 0 else { return nil }
        let kind: Archive.Kind? = switch type {
        case "default": source.isEmpty ? .shift : source.contains("://") ? .template(source) : .append(source)
        case "append": source.isEmpty ? nil : .append(source)
        case "shift", "archive", "timeshift", "1": .shift
        case "flussonic", "flussonic-hls", "fs": .flussonic
        case "xc": .xtream(.current)
        default: nil
        }
        return kind.map { Archive(kind: $0, days: days ?? 7) }
    }

    /// `#EXTINF:-1 tvg-logo="…" group-title="A, B",Name`: the title follows the first comma outside quotes.
    private static func parseInfo(_ line: String) -> (title: String, values: [String: String]) {
        var inQuotes = false
        var comma: String.Index?
        for i in line.indices {
            if line[i] == "\"" { inQuotes.toggle() }
            if line[i] == ",", !inQuotes { comma = i; break }
        }
        // Unbalanced quotes: fall back to the last comma.
        comma = comma ?? line.lastIndex(of: ",")
        let title = comma.map { String(line[line.index(after: $0)...]).trimmingCharacters(in: .whitespaces) } ?? ""
        return (title, attributes(comma.map { line[..<$0] } ?? line[...]))
    }

    /// Every `name="value"` in a line, with lowercase names.
    private static func attributes(_ text: some StringProtocol) -> [String: String] {
        var values: [String: String] = [:]
        let parts = text.split(separator: "\"", omittingEmptySubsequences: false)
        for i in stride(from: 0, to: parts.count - 1, by: 2) where parts[i].hasSuffix("=") {
            let name = parts[i].dropLast().split(whereSeparator: \.isWhitespace).last.map { $0.lowercased() } ?? ""
            if values[name] == nil { values[name] = String(parts[i + 1]) }
        }
        return values
    }
}
