// Opens a sample of shows from each broadcaster and plays one episode of each.
// Run from the project folder:
//   swiftc Tools/check-vod.swift IthaMedia/Core/{Models,M3UParser,PodcastParser,Loader,VOD}.swift IthaMedia/IPTV/{Archive,Channel,Xtream,TVGuide}.swift -parse-as-library -o /tmp/check-vod && /tmp/check-vod
import AVFoundation

@main
struct CheckVOD {
    @MainActor static func plays(_ url: URL) async -> Bool {
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()
        defer { player.replaceCurrentItem(with: nil) }
        for _ in 0..<80 where item.status != .failed {
            if item.currentTime().seconds > 0, player.timeControlStatus == .playing { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    static func check(_ show: Show) async -> String {
        do {
            let page = try await VOD.page(show)
            let episodes = try await VOD.episodes(page.seasons[0], of: show)
            let info = "\(show.title): \(page.seasons.count) seasons, \(episodes.count) in \(page.seasons[0].title), \(episodes[0].title)"
            return await plays(try await VOD.stream(for: episodes[0].url)) ? "ok   \(info)" : "FAIL (no playback) \(info)"
        } catch { return "FAIL \(show.title) \(show.key): \(error)" }
    }

    static func main() async {
        setbuf(stdout, nil)
        for broadcaster in Broadcaster.allCases {
            do {
                let rows = try await VOD.rows(broadcaster)
                var seen = Set<String>()
                let shows = rows.flatMap(\.shows).filter { seen.insert($0.id).inserted }
                print("== \(broadcaster.title): \(rows.count) rows, \(shows.count) shows")
                let sample = stride(from: 0, to: shows.count, by: max(1, shows.count / 12)).map { shows[$0] }
                await withTaskGroup(of: String.self) { group in
                    for show in sample { group.addTask { await check(show) } }
                    for await line in group { print(line) }
                }
            } catch { print("FAIL \(broadcaster.title): \(error)") }
        }
    }
}
