// Plays every catalog stream through AVPlayer and lists the ones that no longer work.
// Run from the project folder:
//   swiftc Tools/check-streams.swift IthaMedia/Core/{Models,M3UParser,PodcastParser,Loader,VOD}.swift IthaMedia/IPTV/{Archive,Channel,Xtream,TVGuide}.swift -parse-as-library -o /tmp/check-streams && /tmp/check-streams
import AVFoundation

@main
struct CheckStreams {
    @MainActor static func plays(_ url: URL) async -> String? {
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()
        defer { player.replaceCurrentItem(with: nil) }
        for _ in 0..<80 {
            if item.status == .failed { return item.error?.localizedDescription ?? "failed" }
            if item.status == .readyToPlay, item.currentTime().seconds > 0, player.timeControlStatus == .playing { return nil }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return "no playback after 20 seconds"
    }

    @MainActor static func main() async throws {
        let catalog = try Catalog(data: Data(contentsOf: URL(filePath: "IthaMedia/catalog.json")))
        var targets = (catalog.tv + catalog.radio).map { ($0.title, $0.url) }
        for podcast in catalog.podcasts {
            do {
                let feed = try await Loader.podcast(podcast.feed)
                print("\(podcast.title): \(feed.episodes.count) episodes, latest: \(feed.episodes[0].subtitle) \(feed.episodes[0].title)")
                targets.append((podcast.title, feed.episodes[0].url))
            } catch { print("FAIL \(podcast.title): \(error)") }
        }
        var bad = 0
        for start in stride(from: 0, to: targets.count, by: 20) {
            let batch = targets[start..<min(start + 20, targets.count)]
            await withTaskGroup(of: (String, String?).self) { group in
                for (title, url) in batch { group.addTask {
                    guard let stream = try? await VOD.stream(for: url) else { return (title, "no stream address") }
                    return (title, await plays(stream))
                } }
                for await (title, problem) in group where problem != nil { bad += 1; print("FAIL \(title): \(problem!)") }
            }
        }
        print("\(targets.count - bad) of \(targets.count) streams play")
    }
}
