import Foundation

/// What is on now, from a public guide of Israeli channels that is rebuilt every morning for several days ahead.
/// The whole guide is one small file, so nothing about what is watched is sent anywhere.
enum Guide {
    struct Programme: Decodable {
        let start: Double
        let end: Double
        let name: String
    }

    private static let source = URL(string: "https://raw.githubusercontent.com/fishenzon-epg/EPG/main/epg.json.zip")!
    private static let saved = URL.cachesDirectory.appending(path: "guide.json")

    /// Current programmes by channel key. Empty when the guide cannot be reached: the row must appear regardless.
    static func now(_ date: Date = .now) async -> [String: Programme] {
        let age = (try? saved.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate.map { date.timeIntervalSince($0) }
        if let age, age < 6 * 3600, let data = try? Data(contentsOf: saved) { return current(in: data, at: date) }
        if let data = await download() {
            try? data.write(to: saved, options: .atomic)
            return current(in: data, at: date)
        }
        // An older copy still covers the coming days.
        return (try? Data(contentsOf: saved)).map { current(in: $0, at: date) } ?? [:]
    }

    static func current(in data: Data, at date: Date) -> [String: Programme] {
        let time = date.timeIntervalSince1970
        let channels = (try? JSONDecoder().decode([String: [Programme]].self, from: data)) ?? [:]
        return channels.compactMapValues { $0.last { $0.start <= time && time < $0.end } }
    }

    private static func download() async -> Data? {
        // The system gives up on the row if the answer takes too long.
        let request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        guard let (data, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return unzip(data)
    }

    /// The first file in a zip archive. tvOS can inflate the contents but has no reader for the container.
    static func unzip(_ archive: Data) -> Data? {
        let bytes = [UInt8](archive)
        func number(_ at: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        guard bytes.count > 22, let end = (0...(bytes.count - 22)).last(where: { number($0, 4) == 0x06054b50 }) else { return nil }
        let entry = number(end + 16, 4)
        guard entry + 46 <= bytes.count, number(entry, 4) == 0x02014b50 else { return nil }
        let method = number(entry + 10, 2), size = number(entry + 20, 4), file = number(entry + 42, 4)
        guard file + 30 <= bytes.count, number(file, 4) == 0x04034b50 else { return nil }
        let start = file + 30 + number(file + 26, 2) + number(file + 28, 2)
        guard start + size <= bytes.count else { return nil }
        let content = Data(bytes[start..<(start + size)])
        return method == 0 ? content : try? (content as NSData).decompressed(using: .zlib) as Data
    }
}
