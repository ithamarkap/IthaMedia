import Compression
import CryptoKit
import Foundation

struct Programme: Codable, Hashable, Sendable {
    let start: Date
    let end: Date
    let title: String
    var details = ""

    /// Stands in where the guide has nothing, so catch-up can still be used by the hour.
    var isBlank: Bool { title.isEmpty }
    func contains(_ date: Date) -> Bool { start <= date && date < end }
}

/// Programmes by guide channel, in time order.
struct TVGuide: Codable, Sendable {
    var programmes: [String: [Programme]] = [:]
    /// Guide channel by simplified name, for playlists without guide IDs.
    var names: [String: String] = [:]

    func key(for channel: Channel) -> String? {
        if let id = channel.guideID?.lowercased(), programmes[id] != nil { return id }
        return names[Self.simplified(channel.guideName)] ?? names[Self.simplified(channel.title)]
    }

    mutating func merge(_ other: TVGuide) {
        programmes.merge(other.programmes) { first, _ in first }
        names.merge(other.names) { first, _ in first }
    }

    /// "IL: Channel 12 FHD" and "channel12" are the same channel.
    static func simplified(_ name: String) -> String {
        let bare = name.lowercased().components(separatedBy: CharacterSet(charactersIn: ":|")).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? name.lowercased()
        let quality: Set<String> = ["hd", "fhd", "uhd", "sd", "4k", "hevc", "h265", "raw"]
        return bare.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !quality.contains($0) }.joined()
    }

    /// The programme at a time, or a blank of up to an hour between the ones around it.
    static func block(in list: [Programme], at date: Date) -> Programme {
        var low = 0, high = list.count
        while low < high {
            let middle = (low + high) / 2
            if list[middle].start <= date { low = middle + 1 } else { high = middle }
        }
        if low > 0, list[low - 1].contains(date) { return list[low - 1] }
        let hour = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
        return Programme(start: low > 0 ? max(hour, list[low - 1].end) : hour, end: low < list.count ? min(hour + 3600, list[low].start) : hour + 3600, title: "")
    }

    static func blocks(in list: [Programme], from start: Date, to end: Date) -> [Programme] {
        var blocks: [Programme] = [], date = start
        while date < end {
            let block = block(in: list, at: date)
            blocks.append(block)
            date = block.end
        }
        return blocks
    }

    // MARK: Loading

    private static var folder: URL { .cachesDirectory.appending(path: "guides", directoryHint: .isDirectory) }
    static func eraseSaved() { try? FileManager.default.removeItem(at: folder) }

    /// Only the listed channels are kept: a provider's guide may cover thousands of others.
    static func load(_ url: URL, for channels: [Channel], fresh: Bool = false) async throws -> TVGuide {
        // Named by a hash, since the address may contain the account password.
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let saved = folder.appending(path: name + ".json")
        func read() -> TVGuide? { (try? Data(contentsOf: saved)).flatMap { try? JSONDecoder().decode(TVGuide.self, from: $0) } }
        let age = (try? FileManager.default.attributesOfItem(atPath: saved.path())[.modificationDate] as? Date).map { Date.now.timeIntervalSince($0) }
        if !fresh, let age, age < 8 * 3600, let guide = read() { return guide }
        do {
            let (file, response) = try await URLSession.shared.download(from: url)
            defer { try? FileManager.default.removeItem(at: file) }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw LoadError.server(http.statusCode) }
            let guide = try parse(file, for: channels)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(guide).write(to: saved, options: .atomic)
            return guide
        } catch {
            if !Task.isCancelled, let guide = read() { return guide }
            throw error
        }
    }

    static func parse(_ file: URL, for channels: [Channel], now: Date = .now) throws -> TVGuide {
        let handle = try FileHandle(forReadingFrom: file)
        let packed = try handle.read(upToCount: 2) == Data([0x1f, 0x8b])
        try handle.close()
        var source = file
        if packed {
            source = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try gunzip(file, to: source)
        }
        defer { if packed { try? FileManager.default.removeItem(at: source) } }
        guard let stream = InputStream(url: source) else { throw LoadError.notAGuide }
        let reader = XMLTVReader(channels: channels, now: now)
        let parser = XMLParser(stream: stream)
        parser.delegate = reader
        // A guide cut off in the middle is still useful up to there.
        guard parser.parse() || !reader.guide.programmes.isEmpty else { throw LoadError.notAGuide }
        return reader.finish()
    }

    private static func gunzip(_ file: URL, to output: URL) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        // Skip the gzip header: tvOS can unpack only what follows it.
        let head = [UInt8](try input.read(upToCount: 4096) ?? Data())
        guard head.count > 18 else { throw LoadError.notAGuide }
        var start = 10
        func skipText() { while start < head.count, head[start] != 0 { start += 1 }; start += 1 }
        if head[3] & 4 != 0 { start += 2 + Int(head[10]) + Int(head[11]) << 8 }
        if head[3] & 8 != 0 { skipText() }
        if head[3] & 16 != 0 { skipText() }
        if head[3] & 2 != 0 { start += 2 }
        try input.seek(toOffset: UInt64(start))
        FileManager.default.createFile(atPath: output.path(), contents: nil)
        let target = try FileHandle(forWritingTo: output)
        defer { try? target.close() }
        let filter = try InputFilter(.decompress, using: .zlib) { try input.read(upToCount: $0) }
        while let part = try filter.readData(ofLength: 1 << 18), !part.isEmpty { try target.write(contentsOf: part) }
    }
}

/// Reads XMLTV, the common guide format.
private final class XMLTVReader: NSObject, XMLParserDelegate {
    var guide = TVGuide()
    private let ids: Set<String>
    private let wantedNames: Set<String>
    private let earliest: [String: Date]
    private let now: Date
    private var kept: Set<String> = []
    private var channel = "", text = "", title = "", details = ""
    private var start: Date?, end: Date?
    private var reading = false

    init(channels: [Channel], now: Date) {
        self.now = now
        ids = Set(channels.compactMap { $0.guideID?.lowercased() })
        wantedNames = Set(channels.flatMap { [TVGuide.simplified($0.guideName), TVGuide.simplified($0.title)] }).subtracting([""])
        // Old programmes matter only where they can be watched.
        var earliest: [String: Date] = [:]
        for channel in channels {
            guard let archive = channel.archive else { continue }
            for key in [channel.guideID?.lowercased(), TVGuide.simplified(channel.guideName)].compactMap({ $0 }) {
                earliest[key] = min(earliest[key] ?? now, now - Double(min(archive.days, 14)) * 86400)
            }
        }
        self.earliest = earliest
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        text = ""
        switch name {
        case "channel":
            channel = attributes["id"]?.lowercased() ?? ""
            reading = true
            if ids.contains(channel) { kept.insert(channel) }
        case "programme":
            channel = attributes["channel"]?.lowercased() ?? ""
            title = ""; details = ""
            start = attributes["start"].flatMap(Self.date)
            end = attributes["stop"].flatMap(Self.date)
            reading = false
            guard let start, ids.contains(channel) || kept.contains(channel) else { return }
            let limit = min(earliest[channel] ?? now, now - 6 * 3600)
            reading = (end ?? start + 3600) > limit && start < now + 5 * 86400
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if reading { text += string } }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { if reading { text += String(decoding: data, as: UTF8.self) } }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard reading else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "display-name":
            let simple = TVGuide.simplified(value)
            guard wantedNames.contains(simple) else { return }
            kept.insert(channel)
            if guide.names[simple] == nil { guide.names[simple] = channel }
        // Guides may repeat these in several languages; the first is the main one.
        case "title": if title.isEmpty { title = value }
        case "desc": if details.isEmpty { details = String(value.prefix(500)) }
        case "programme":
            reading = false
            guard let start, !title.isEmpty else { return }
            guide.programmes[channel, default: []].append(Programme(start: start, end: end ?? start, title: title, details: details))
        case "channel": reading = false
        default: break
        }
    }

    /// In order, without overlaps, and with missing end times filled in.
    func finish() -> TVGuide {
        for (channel, list) in guide.programmes {
            let sorted = list.sorted { $0.start < $1.start }
            var clean: [Programme] = []
            for (position, item) in sorted.enumerated() {
                if let last = clean.last, last.start == item.start { continue }
                let next = sorted[(position + 1)...].first { $0.start > item.start }?.start
                var end = item.end > item.start ? item.end : next ?? item.start + 3600
                if let next, end > next { end = next }
                clean.append(Programme(start: item.start, end: end, title: item.title, details: item.details))
            }
            guide.programmes[channel] = clean
        }
        guide.names = guide.names.filter { guide.programmes[$0.value] != nil }
        return guide
    }

    /// `20261226150000 +0200`. By hand, since DateFormatter would take minutes over a large guide.
    static func date(_ text: String) -> Date? {
        let bytes = Array(text.utf8)
        func number(_ from: Int, _ count: Int) -> Int? {
            guard from + count <= bytes.count else { return nil }
            var value = 0
            for byte in bytes[from..<(from + count)] {
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte) - 48
            }
            return value
        }
        guard let year = number(0, 4), let month = number(4, 2), let day = number(6, 2), let hour = number(8, 2), let minute = number(10, 2) else { return nil }
        // Days since 1970 in the Gregorian calendar, counting years from March.
        let y = month <= 2 ? year - 1 : year, era = y / 400, yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719468
        var seconds = days * 86400 + hour * 3600 + minute * 60 + (number(12, 2) ?? 0)
        if let sign = bytes.lastIndex(where: { $0 == 43 || $0 == 45 }), let hours = number(sign + 1, 2) {
            let offset = hours * 3600 + (number(sign + 3, 2) ?? number(sign + 4, 2) ?? 0) * 60
            seconds -= bytes[sign] == 43 ? offset : -offset
        }
        return Date(timeIntervalSince1970: Double(seconds))
    }
}
