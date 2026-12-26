// swiftc Tools/check-parsers.swift IthaMedia/Core/{Models,M3UParser,PodcastParser,Loader,VOD}.swift IthaMedia/IPTV/{Archive,Channel,Xtream,TVGuide}.swift -parse-as-library -o /tmp/check-parsers && /tmp/check-parsers
import Foundation

@main
struct CheckParsers {
    static func check(_ ok: Bool, _ name: String) { print(ok ? "ok   \(name)" : "FAIL \(name)"); if !ok { failures += 1 } }
    nonisolated(unsafe) static var failures = 0

    static func main() {
        let m3u = "\u{FEFF}#EXTM3U\r\n#EXTINF:-1 tvg-logo=\"http://x.com/a.png\" group-title=\"News, World\",One, Two\r\nhttp://x.com/1.m3u8\r\n"
            + "#EXTINF:-1,ערוץ\n#EXTGRP:ספורט\n#EXTVLCOPT:foo\n/rel/2.m3u8\n#EXTINF:-1 group-title=\"News, World\",Dup\nhttp://x.com/1.m3u8\n#EXTINF:-1,Bad\nrtmp://x/y\n"
        let list = M3UParser.parse(Data(m3u.utf8), base: URL(string: "https://host.tv/list.m3u"))
        check(list.groups == ["News, World", "ספורט"], "groups")
        check(list.channels.filter { $0.group == "News, World" }.map(\.title) == ["One, Two"], "comma in title, duplicates dropped")
        check(list.channels.first?.item.artwork != nil, "logo")
        check(list.channels.last?.item.url.absoluteString == "https://host.tv/rel/2.m3u8", "relative URL")
        check(M3UParser.parse(Data("<html>".utf8)).channels.isEmpty, "not a playlist")
        let mixed = [16, 22, 21, 17, 15].map { MediaItem(title: "פרק \($0): שם", url: URL(string: "https://x.com/\($0)")!, kind: .video) }
        check(VOD.inOrder(mixed).first == mixed[4] && VOD.inOrder(mixed).last == mixed[1], "next episode follows the numbers")
        check(VOD.forDisplay(mixed).first == mixed[1], "newest episode shown first")
        let rows = ["הוסטל ז'בוטינסקי", "ארץ נהדרת", "חדשות הבוקר", "MasterChef VIP"].map { Show(broadcaster: .kan, title: $0, key: $0, artwork: nil) }
        func find(_ text: String) -> [String] { VOD.search(text, in: [ShowRow(title: "a", shows: rows), ShowRow(title: "b", shows: rows)]).map(\.title) }
        check(find("זבוטינסקי") == ["הוסטל ז'בוטינסקי"], "search ignores punctuation and repeats")
        check(find(" נהדרת  ארץ ") == ["ארץ נהדרת"] && find("masterchef") == ["MasterChef VIP"], "search word order and case")
        func episode(_ title: String, _ subtitle: String) -> MediaItem {
            MediaItem(title: title, subtitle: subtitle, url: URL(string: "https://x.com/\(title.hashValue)")!, kind: .video)
        }
        let numbered = [episode("ג", "פרק 10 · 23.12.26"), episode("ב", "פרק 9 · 16.12.26"), episode("א", "פרק 1 · 13.10.26")]
        check(VOD.inOrder(numbered).map(\.title) == ["א", "ב", "ג"] && VOD.forDisplay(numbered).map(\.title) == ["ג", "ב", "א"], "order by the number under the title")
        let dated = [episode("ב", "02.01.27"), episode("א", "31.12.26")]
        check(VOD.inOrder(dated).map(\.title) == ["א", "ב"] && VOD.forDisplay(dated).map(\.title) == ["ב", "א"], "order by date across a new year")
        let promo = numbered + [episode("הצצה", "")]
        check(VOD.withoutExtras(promo, keeping: numbered[0]).map(\.title) == ["א", "ב", "ג"] && VOD.withoutExtras(promo, keeping: promo[3]).count == 4, "promos are not next episodes")
        let old = #"{"id":"a","title":"t","subtitle":"s","url":"https://x.com","kind":"video"}"#
        check((try? JSONDecoder().decode(MediaItem.self, from: Data(old.utf8)))?.series == nil && (try? JSONDecoder().decode(MediaItem.self, from: Data(old.utf8))) != nil, "reads recents saved by version 1.0")
        check(find("אין כזה").isEmpty && find(" ' ").isEmpty, "search without matches")
        let xtream = Playlist.xtreamURL(server: "tv.example.com:8080", user: "a b", password: "p+&=#1")?.absoluteString
        check(xtream == "http://tv.example.com:8080/get.php?username=a%20b&password=p%2B%26%3D%231&type=m3u_plus&output=m3u8", "xtream URL \(xtream ?? "nil")")
        check(Playlist.webURL("ftp://x.com") == nil && Playlist.webURL("  ") == nil, "rejects bad addresses")
        check(PodcastParser.parse(Data("nope".utf8)) == nil, "not a feed")

        var big = "#EXTM3U\n"
        for i in 0..<50_000 { big += "#EXTINF:-1 tvg-logo=\"http://x.com/\(i).png\" group-title=\"G\(i % 80)\",Channel \(i)\nhttp://x.com/\(i).m3u8\n" }
        let start = Date()
        let count = M3UParser.parse(Data(big.utf8)).channels.count
        check(count == 50_000, "50,000 channels in \(String(format: "%.1f", Date().timeIntervalSince(start)))s")
        exit(failures == 0 ? 0 : 1)
    }
}
