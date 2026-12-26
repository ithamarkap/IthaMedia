import Foundation
import Network

/// Downloads a transport stream, rewraps it (see `Remuxer`) and serves it to the player from this device.
/// Also keeps the recent past on disk, so any channel can be paused and rewound.
final class StreamRelay: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Answer: Sendable {
        case ready(URL)
        /// Not something to rewrap. The player should open the provider's own address.
        case native
    }

    private struct Part { let number: Int, setup: Int, date: Date, duration: Double, size: Int }

    /// A programme from the archive. Its whole length is offered at once, and downloaded from wherever the viewer goes.
    struct Programme: Sendable {
        let begins: Date
        let length: Double
        /// The address of the programme from a later time on.
        let address: @Sendable (Date) -> URL?
    }

    private let source: URL
    private let programme: Programme?
    private var isLive: Bool { programme == nil }
    private let folder: URL
    // Everything below is used only on this queue.
    private let queue = DispatchQueue(label: "relay")
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var remuxer: Remuxer?
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var answer: CheckedContinuation<Answer, Never>?
    private var parts: [Part] = []
    private var setups: [Data] = []
    private var origin: Date?
    private var made = 0, asked = 0
    private var stopped = false, ended = false, waiting = false, sniffed = false
    private var retries = 0
    /// Requests for parts that are still on their way.
    private var awaited: [(number: Int, connection: NWConnection)] = []
    private var stored: [Int: Int] = [:]

    /// How much to keep behind, and how far to run ahead of the player in an archive.
    static let window = 30.0 * 60
    private static let ahead = 10.0 * 60, room = 1_500_000_000
    /// The length of an archive's parts, in seconds. A whole number of them fits in a minute.
    private static let step = 4.0
    private var count: Int { Int(((programme?.length ?? 0) / Self.step).rounded(.up)) }

    init(source: URL, programme: Programme? = nil) {
        self.source = source
        self.programme = programme
        folder = Self.root.appending(path: UUID().uuidString)
    }

    private static let root = FileManager.default.temporaryDirectory.appending(path: "relay")

    /// Removes what a previous run left behind.
    static func clean() { try? FileManager.default.removeItem(at: root) }

    /// The address to rewrap for a stream, or nil where the player should open it itself.
    static func source(for url: URL) -> URL? {
        guard ["http", "https"].contains(url.scheme) else { return nil }
        switch url.pathExtension.lowercased() {
        case "ts", "": return url
        case "m3u8":
            // Xtream servers offer every channel in both forms.
            let path = url.pathComponents
            guard path.count > 4, path[path.count - 4] == "live" || (path.count > 6 && path[path.count - 6] == "timeshift") else { return nil }
            return url.deletingPathExtension().appendingPathExtension("ts")
        default: return nil
        }
    }

    func start() async -> Answer {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    if self.stopped { return continuation.resume(returning: .native) }
                    self.answer = continuation
                    self.open()
                }
            }
        } onCancel: { stop() }
    }

    func stop() {
        queue.async {
            guard !self.stopped else { return }
            self.stopped = true
            self.reply(.native)
            self.session?.invalidateAndCancel()
            self.listener?.cancel()
            self.connections.values.forEach { $0.cancel() }
            self.connections = [:]
            try? FileManager.default.removeItem(at: self.folder)
        }
    }

    private func reply(_ value: Answer) {
        answer?.resume(returning: value)
        answer = nil
    }

    /// Gives up on rewrapping, unless the player is already playing from here.
    private func surrender() {
        if answer != nil { reply(.native); stop() } else { finish() }
    }

    private func finish() {
        guard !ended else { return }
        remuxer?.finish()
        ended = true
        announce()
    }

    // MARK: Download

    private func open() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        remuxer = programme == nil ? Remuxer { [unowned self] in self.keep($0) } : Remuxer(grid: Self.step) { [unowned self] in self.keep($0) }
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 20
        settings.timeoutIntervalForResource = 24 * 3600
        settings.urlCache = nil
        let calls = OperationQueue()
        calls.underlyingQueue = queue
        session = URLSession(configuration: settings, delegate: self, delegateQueue: calls)
        connect()
    }

    private func connect(_ address: URL? = nil) {
        guard !stopped else { return }
        task = session?.dataTask(with: address ?? source)
        task?.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let ok = (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0)
        completionHandler(ok ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !stopped, !ended, dataTask === task, let remuxer else { return }
        if !sniffed {
            sniffed = true
            // A playlist or a web page, not a transport stream.
            if data.first == UInt8(ascii: "#") || data.first == UInt8(ascii: "<") || data.first == UInt8(ascii: "{") { return surrender() }
        }
        retries = 0
        remuxer.add(data)
        if remuxer.unsupported { surrender() } else { pace() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !stopped, !ended, task === self.task else { return }
        // Nothing usable came: the provider may still offer its own format.
        if answer != nil, parts.isEmpty, stored.isEmpty, isLive { return surrender() }
        guard isLive else {
            remuxer?.finish()
            self.task = nil
            deliver()
            // What did not come by now is missing at the provider.
            awaited.forEach { respond(nil, "", $0.connection) }
            awaited = []
            if answer != nil { announce() }
            return
        }
        // A live channel does not end. The connection broke, so continue after a gap.
        guard retries < 6 else { return finish() }
        retries += 1
        remuxer?.interrupted()
        queue.asyncAfter(deadline: .now() + Double(retries)) { self.connect() }
    }

    /// An archive arrives faster than it is watched. Waits while enough is ready.
    private func pace() {
        guard !isLive, let task else { return }
        let lead = Double(made - asked) * Self.step
        if !waiting, lead > Self.ahead { waiting = true; task.suspend() } else if waiting, lead < Self.ahead / 2 { waiting = false; task.resume() }
    }

    /// Continues the download from another place in the programme.
    private func jump(to number: Int) {
        guard let programme else { return }
        let minute = Double(number) * Self.step / 60, start = minute.rounded(.down) * 60
        guard let address = programme.address(programme.begins + start).flatMap(Self.source) else { return }
        let old = task
        task = nil
        old?.cancel()
        waiting = false
        made = Int(start / Self.step) - 1
        remuxer = Remuxer(start: start, grid: Self.step) { [unowned self] in self.keep($0) }
        connect(address)
    }

    private func keep(_ output: Remuxer.Output) {
        switch output {
        case .setup(let data): setups.append(data)
        case .segment(let segment):
            if programme != nil { return store(segment) }
            let origin = origin ?? Date.now - segment.duration
            self.origin = origin
            made += 1
            guard (try? segment.data.write(to: file(made))) != nil else { return surrender() }
            parts.append(Part(number: made, setup: setups.count - 1, date: origin + segment.start, duration: segment.duration, size: segment.data.count))
            trim()
            if parts.count >= 2 { announce() }
        }
    }

    private func store(_ segment: Remuxer.Segment) {
        made = Int(segment.start / Self.step)
        guard made < count else { return }
        guard (try? segment.data.write(to: file(made))) != nil else { return surrender() }
        stored[made] = segment.data.count
        // Keep what is closest to the viewer.
        while stored.count > 10, stored.values.reduce(0, +) > Self.room, let farthest = stored.keys.max(by: { abs($0 - asked) < abs($1 - asked) }), farthest != made {
            try? FileManager.default.removeItem(at: file(farthest))
            stored[farthest] = nil
        }
        deliver()
        if stored.count >= 2 { announce() }
    }

    private func deliver() {
        let ready = awaited.filter { stored[$0.number] != nil }
        awaited.removeAll { stored[$0.number] != nil }
        for (number, connection) in ready { respond(try? Data(contentsOf: file(number)), "video/mp4", connection) }
    }

    private func file(_ number: Int) -> URL { folder.appending(path: "\(number)") }

    private func trim() {
        var size = parts.reduce(0) { $0 + $1.size }
        while parts.count > 10, let first = parts.first, let last = parts.last,
              size > Self.room || last.date.timeIntervalSince(first.date) > Self.window {
            try? FileManager.default.removeItem(at: file(first.number))
            size -= first.size
            parts.removeFirst()
        }
    }

    // MARK: Serving

    /// Starts serving once there is something to play.
    private func announce() {
        guard answer != nil, listener == nil, !stopped else { return }
        guard !parts.isEmpty || !stored.isEmpty else { return surrender() }
        let settings = NWParameters.tcp
        // Only this device may connect.
        settings.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let listener = try? NWListener(using: settings) else { return surrender() }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let port = listener?.port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)/index.m3u8") { self.reply(.ready(url)) }
            case .failed: self.surrender()
            default: break
            }
        }
        listener.start(queue: queue)
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.connections[id] = nil
            default: break
            }
        }
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self, !self.stopped, error == nil else { return connection.cancel() }
            var request = before + (data ?? Data())
            if let end = request.firstRange(of: Data("\r\n\r\n".utf8)) {
                let line = String(decoding: request[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")[0].components(separatedBy: " ")
                request = Data(request[end.upperBound...])
                self.serve(line.count > 1 ? line[1] : "", connection)
                if !done { self.read(connection, request) }
            } else if done || request.count > 65536 { connection.cancel() } else { self.read(connection, request) }
        }
    }

    private func serve(_ path: String, _ connection: NWConnection) {
        var body: Data?, type = "video/mp4"
        let name = path.dropFirst()
        if name == "index.m3u8" {
            body = Data(playlist().utf8); type = "application/vnd.apple.mpegurl"
        } else if name.hasPrefix("setup"), let number = Int(name.dropFirst(5).dropLast(4)), setups.indices.contains(number) {
            body = setups[number]
        } else if let number = Int(name.dropLast(4)) {
            asked = number
            body = try? Data(contentsOf: file(number))
            if programme != nil {
                pace()
                if body == nil {
                    guard number < count else { return respond(nil, "", connection) }
                    awaited.append((number, connection))
                    // Close enough ahead, it is about to arrive.
                    if task == nil || number <= made || number > made + 8 { jump(to: number) }
                    return
                }
            }
        }
        respond(body, type, connection)
    }

    private func respond(_ body: Data?, _ type: String, _ connection: NWConnection) {
        let head = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: \(type)\r\nContent-Length: \(body?.count ?? 0)\r\nCache-Control: no-store\r\n\r\n"
        connection.send(content: Data(head.utf8) + (body ?? Data()), completion: .contentProcessed { if $0 != nil { connection.cancel() } })
    }

    private func playlist() -> String {
        if let programme {
            var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:4", "#EXT-X-MEDIA-SEQUENCE:0", "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-MAP:URI=\"setup0.mp4\""]
            lines.append("#EXT-X-PROGRAM-DATE-TIME:\(programme.begins.ISO8601Format())")
            for number in 0..<count { lines += ["#EXTINF:4.000,", "\(number).m4s"] }
            return (lines + ["#EXT-X-ENDLIST"]).joined(separator: "\n") + "\n"
        }
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:5", "#EXT-X-MEDIA-SEQUENCE:\(parts.first?.number ?? 0)"]
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var setup = -1
        for part in parts {
            if part.setup != setup {
                if setup >= 0 { lines.append("#EXT-X-DISCONTINUITY") }
                lines.append("#EXT-X-MAP:URI=\"setup\(part.setup).mp4\"")
                setup = part.setup
            }
            lines.append("#EXT-X-PROGRAM-DATE-TIME:\(dates.string(from: part.date))")
            lines.append(String(format: "#EXTINF:%.3f,", locale: Locale(identifier: "en_US_POSIX"), part.duration))
            lines.append("\(part.number).m4s")
        }
        if ended { lines.append("#EXT-X-ENDLIST") }
        return lines.joined(separator: "\n") + "\n"
    }
}
