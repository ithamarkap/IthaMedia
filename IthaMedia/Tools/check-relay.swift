// Plays a transport stream through the relay and reports whether a picture appears.
//   swiftc IthaMedia/IPTV/{Remuxer,StreamRelay,Archive}.swift Tools/check-relay.swift -parse-as-library -o /tmp/check-relay && /tmp/check-relay <address> [seconds] [archive]
import AVFoundation

@main struct CheckRelay {
    @MainActor static func main() async {
        let arguments = CommandLine.arguments
        let url = URL(string: arguments[1])!, seconds = arguments.count > 2 ? Double(arguments[2])! : 20
        // An hour from three hours ago, on an Xtream server; jumps to the middle half way through.
        let start = Date(timeIntervalSince1970: ((Date.now.timeIntervalSince1970 - 3 * 3600) / 3600).rounded(.down) * 3600)
        let archive = Archive(kind: .xtream(.gmt), days: 7)
        let programme = arguments.count > 3 ? StreamRelay.Programme(begins: start, length: 3600) { archive.url(live: url, from: $0, to: start + 3600) } : nil
        let relay = StreamRelay(source: StreamRelay.source(for: programme?.address(start) ?? url) ?? url, programme: programme)
        let began = Date()
        guard case .ready(let local) = await relay.start() else { print("native"); exit(2) }
        let ready = Date().timeIntervalSince(began)
        let item = AVPlayerItem(url: local), output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.volume = 0
        player.play()
        var jumped = false, began2 = began
        var frames = 0, first = 0.0, stalls = 0, playing = false
        while Date().timeIntervalSince(began) < seconds {
            try? await Task.sleep(for: .milliseconds(15))
            let time = item.currentTime()
            if programme != nil, !jumped, Date().timeIntervalSince(began) > seconds / 2 { jumped = true; print("before the jump: \(frames) frames"); await player.seek(to: CMTime(seconds: 1800, preferredTimescale: 1)); frames = 0; began2 = Date() }
            if output.hasNewPixelBuffer(forItemTime: time), output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil {
                frames += 1
                if frames == 1 { first = Date().timeIntervalSince(began2) }
            }
            let now = player.timeControlStatus == .playing
            if playing, !now { stalls += 1 }
            playing = now
        }
        let kept = item.seekableTimeRanges.last?.timeRangeValue.duration.seconds ?? 0
        print(String(format: "ready %.1fs, picture %.1fs, %d frames, %.1fs played, %d stalls, %.0fs kept, %.0fx%.0f", ready, first, frames, item.currentTime().seconds, stalls, kept, item.presentationSize.width, item.presentationSize.height),
              item.currentDate().map { "clock \($0)" } ?? "", item.error.map { "\($0)" } ?? "")
        for event in item.errorLog()?.events ?? [] { print("  log", event.errorStatusCode, event.errorComment ?? "") }
        relay.stop()
        try? await Task.sleep(for: .milliseconds(200))
        exit(frames > 0 ? 0 : 1)
    }
}
