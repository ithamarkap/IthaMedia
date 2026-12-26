// swiftc Tools/check-iptv.swift IthaMedia/Core/{Models,M3UParser,PodcastParser,Loader,VOD}.swift IthaMedia/IPTV/{Archive,Channel,Xtream,TVGuide}.swift -parse-as-library -o /tmp/check-iptv && /tmp/check-iptv
import Foundation

@main
struct CheckIPTV {
    nonisolated(unsafe) static var failures = 0
    static func check(_ ok: Bool, _ name: String) { print(ok ? "ok   \(name)" : "FAIL \(name)"); if !ok { failures += 1 } }

    static func main() async throws {
        let start = Date(timeIntervalSince1970: 1_798_290_000), end = start + 5400, now = start + 90_000
        func url(_ kind: Archive.Kind, _ live: String) -> String { Archive(kind: kind, days: 3).url(live: URL(string: live)!, from: start, to: end, now: now)?.absoluteString ?? "nil" }
        check(url(.shift, "http://x/a.m3u8?t=1") == "http://x/a.m3u8?t=1&utc=1798290000&lutc=1798380000", "shift")
        check(url(.append("?utc={utc}&d={duration}&o=${offset}"), "http://x/a.m3u8") == "http://x/a.m3u8?utc=1798290000&d=5400&o=90000", "append")
        check(url(.template("http://y/${start}/{duration:60}/{utcend}/{other}"), "http://x/a") == "http://y/1798290000/90/1798295400/%7Bother%7D", "template \(url(.template("http://y/${start}/{duration:60}/{utcend}/{other}"), "http://x/a"))")
        check(url(.flussonic, "http://x/ch/index.m3u8?token=q") == "http://x/ch/index-1798290000-5400.m3u8?token=q", "flussonic")
        let zone = TimeZone(identifier: "Asia/Jerusalem")!
        check(url(.xtream(zone), "http://x:80/live/u%20s/p%2Fw/7.m3u8") == "http://x:80/timeshift/u%20s/p%2Fw/90/2026-12-26:15-00/7.m3u8", "xtream \(url(.xtream(zone), "http://x:80/live/u%20s/p%2Fw/7.m3u8"))")
        check(url(.xtream(.gmt), "http://x/u/p/7.ts") == "http://x/timeshift/u/p/90/2026-12-26:13-00/7.m3u8", "xtream short address, server zone")

        check(Archive(kind: .xtream(.gmt), days: 1).url(live: URL(string: "http://x/u/p/7.ts")!, from: start + 50, to: start + 90)?.absoluteString == "http://x/timeshift/u/p/2/2026-12-26:13-00/7.m3u8", "xtream part of a minute")

        let m3u = """
        #EXTM3U url-tvg="http://g/a.xml.gz,http://g/b.xml" catchup="shift" catchup-days="2"
        #EXTINF:-1 tvg-id="Kan.IL" tvg-chno="11" group-title="IL",Kan
        http://x/1.m3u8
        #EXTINF:-1 catchup="flussonic" tvg-rec="5" tvg-shift="-1" group-title="IL",FS
        http://x/2/index.m3u8
        #EXTINF:-1 catchup-days="0" group-title="B",None
        http://x/3.m3u8
        #EXTINF:-1 group-title="Films",Film
        http://x/movie/u/p/4.mp4
        """
        let list = M3UParser.parse(Data(m3u.utf8))
        check(list.guides.count == 2 && list.groups == ["IL", "B"] && list.channels.map(\.number) == [11, 2, 3], "guide addresses, categories, numbers")
        check(list.channels.map { $0.archive?.days } == [2, 5, nil] && list.channels[1].archive?.kind == .flussonic && list.channels[1].guideShift == -3600, "catch-up attributes")
        check(list.films.map(\.name) == ["Films"] && list.films[0].items.count == 1, "films kept apart")

        check(TVGuide.simplified("IL: Channel 12 FHD") == TVGuide.simplified("channel-12"), "channel name matching")
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMddHHmmss Z"
        func p(_ from: Date, _ to: Date?, _ channel: String, _ title: String) -> String {
            "<programme start=\"\(format.string(from: from))\"\(to.map { " stop=\"\(format.string(from: $0))\"" } ?? "") channel=\"\(channel)\"><title>\(title)</title><title lang=\"en\">x</title><desc>d &amp; d</desc></programme>"
        }
        let xml = "<tv><channel id=\"kan.il\"><display-name>Kan 11</display-name></channel><channel id=\"z9\"><display-name>fs hd</display-name></channel><channel id=\"q\"><display-name>Q</display-name></channel>"
            + p(now + 3600, now + 7200, "kan.il", "C") + p(now - 1800, now + 4000, "kan.il", "B") + p(now - 86400, now - 82800, "kan.il", "A") + p(now - 9 * 86400, now - 9 * 86400 + 60, "kan.il", "old")
            + p(now, nil, "z9", "Z") + p(now, now + 60, "q", "unwanted") + "</tv>"
        let file = URL.temporaryDirectory.appending(path: "check.xml")
        try Data(xml.utf8).write(to: file)
        let guide = try TVGuide.parse(file, for: list.channels, now: now)
        let kan = guide.programmes["kan.il"] ?? []
        check(kan.map(\.title) == ["A", "B", "C"] && kan[1].end == kan[2].start && kan[0].details == "d & d", "guide order, overlap, age limit")
        check(kan[1].start == now - 1800, "guide times")
        check(guide.key(for: list.channels[0]) == "kan.il" && guide.key(for: list.channels[1]) == "z9" && guide.programmes["q"] == nil, "guide matched by ID and by name")
        let gzip = Process()
        gzip.executableURL = URL(filePath: "/usr/bin/gzip")
        gzip.arguments = ["-kf", file.path()]
        try gzip.run(); gzip.waitUntilExit()
        check(try TVGuide.parse(file.appendingPathExtension("gz"), for: list.channels, now: now).programmes == guide.programmes, "gzipped guide")
        let blocks = TVGuide.blocks(in: kan, from: now - 7200, to: now + 10800)
        check(zip(blocks, blocks.dropFirst()).allSatisfy { $0.end == $1.start } && blocks.contains { $0.title == "B" } && blocks.contains(where: \.isBlank), "no holes in the grid")

        var preferences = IPTVPreferences()
        preferences.groupOrder = ["B", "A"]
        check(preferences.arrange(["A", "new", "B"]) == ["B", "A", "new"], "category order")
        preferences.channelSort = .name
        check(preferences.arrange(list.channels).map(\.title) == ["FS", "Kan", "None"], "sort by name")
        let old = #"{"id":"\#(UUID().uuidString)","name":"n","url":"http://x/y"}"#
        check((try? JSONDecoder().decode(Playlist.self, from: Data(old.utf8))) != nil, "reads playlists saved by older versions")

        if let server = ProcessInfo.processInfo.environment["XTREAM"], let address = Playlist.xtreamURL(server: server, user: "demo", password: "p+w") {
            let live = try await Loader.playlist(Playlist(name: "t", url: address))
            check(live.channels.count == 60 && live.films.count == 1 && live.series.count == 1 && live.expires != nil, "xtream account: \(live.channels.count) channels, \(live.groups)")
            let guide = try await TVGuide.load(live.guides[0], for: live.channels, fresh: true)
            check(live.channels.allSatisfy { guide.key(for: $0) != nil || $0.guideID == nil }, "xtream guide")
            check(try await Xtream(address)!.episodes(of: live.series[0]).first?.items.count == 2, "series episodes")
            do { _ = try await Loader.playlist(Playlist(name: "t", url: Playlist.xtreamURL(server: server, user: "demo", password: "bad")!)); check(false, "wrong password") } catch LoadError.badAccount { check(true, "wrong password") }
        }
        var big = "<tv>"
        for i in 0..<100_000 { big += p(now + Double(i % 100) * 1800, now + Double(i % 100 + 1) * 1800, i % 2 == 0 ? "kan.il" : "other\(i)", "T\(i)") }
        try Data((big + "</tv>").utf8).write(to: file)
        let clock = Date.now
        _ = try TVGuide.parse(file, for: list.channels, now: now)
        check(true, "100,000 programmes in \(String(format: "%.1f", Date.now.timeIntervalSince(clock)))s")
        exit(failures == 0 ? 0 : 1)
    }
}
