import Foundation

/// Rewraps an MPEG transport stream as fragmented MP4, without touching the picture or sound.
///
/// Apple's player shows no picture for transport streams whose keyframes are not marked as full ones (IDR),
/// which is common in broadcasts. In MP4 the start points are marked by the container, so the same video plays.
final class Remuxer {
    struct Segment { let start, duration: Double; let data: Data }
    enum Output { case setup(Data), segment(Segment) }

    /// The stream holds something this cannot rewrap, so the caller should try another way.
    private(set) var unsupported = false
    private let output: (Output) -> Void

    private var rest: [UInt8] = []
    private var tablePID = -1, videoPID = -1, audioPID = -1
    private var audioKind = Audio.Kind.aac
    private var videoPES: [UInt8] = [], audioPES: [UInt8] = []

    private struct Sample { var bytes: [UInt8]; let dts, pts: Int64; let key: Bool }
    private struct Sound { let bytes: [UInt8]; let time: Int64 }
    private var samples: [Sample] = [], sounds: [Sound] = []
    private var hevc = false
    private var sps: SPS?, vpsBytes: [UInt8] = [], spsBytes: [UInt8] = [], pps: [Int: [UInt8]] = [:]
    private var audio: Audio?, audioRest: [UInt8] = []
    private var setup: Data?
    private var openField: (frame: Int, bottom: Bool)?
    private var frameLength: Int64 = 3600
    /// What to subtract from the stream's clock, before and after its last jump.
    private var offsets: [Int64] = []
    private var lastDTS: Int64?, nextSound: Int64?
    private var cut: Int?
    private var sequence: UInt32 = 0

    private static let clock: Int64 = 90000
    private static let shortest = clock * 3 / 2, longest = clock * 4, jump = clock * 3

    /// Set where parts must begin at whole multiples of this length, for a programme whose parts are listed in advance.
    private let grid: Int64?
    private let base: Int64

    /// `start` is the time in seconds the first picture gets.
    init(start: Double = 0, grid: Double? = nil, output: @escaping (Output) -> Void) {
        base = Int64(start * Double(Self.clock))
        self.grid = grid.map { Int64($0 * Double(Self.clock)) }
        self.output = output
    }

    // MARK: Transport stream

    func add(_ data: Data) {
        rest.append(contentsOf: data)
        var at = 0
        while at + 188 <= rest.count {
            if rest[at] != 0x47 || (at + 188 < rest.count && rest[at + 188] != 0x47) { at += 1; continue }
            packet(at)
            at += 188
        }
        rest.removeFirst(at)
    }

    /// The connection was lost: drop what is incomplete. The clock may continue anywhere.
    func interrupted() {
        rest = []; videoPES = []; audioPES = []; audioRest = []; openField = nil
    }

    func finish() {
        flushVideo(); flushAudio()
        if !samples.isEmpty { emit(samples.count, end: samples.last!.dts + frameLength) }
    }

    private func packet(_ at: Int) {
        let pid = Int(rest[at + 1] & 0x1F) << 8 | Int(rest[at + 2]), begins = rest[at + 1] & 0x40 != 0
        guard rest[at + 3] & 0x10 != 0, rest[at + 3] & 0xC0 == 0 else { return }
        var from = at + 4
        if rest[at + 3] & 0x20 != 0 { from += Int(rest[from]) + 1 }
        let end = at + 188
        guard from < end else { return }
        switch pid {
        case 0 where begins: programs(from, end)
        case tablePID where begins: streams(from, end)
        case videoPID:
            if begins { flushVideo() }
            if begins || !videoPES.isEmpty { videoPES.append(contentsOf: rest[from..<end]) }
        case audioPID:
            if begins { flushAudio() }
            if begins || !audioPES.isEmpty { audioPES.append(contentsOf: rest[from..<end]) }
        default: break
        }
    }

    private func programs(_ from: Int, _ end: Int) {
        var at = from + Int(rest[from]) + 9
        while at + 4 <= end {
            // Program 0 is the network's own table.
            if rest[at] != 0 || rest[at + 1] != 0 { tablePID = Int(rest[at + 2] & 0x1F) << 8 | Int(rest[at + 3]); return }
            at += 4
        }
    }

    private func streams(_ from: Int, _ end: Int) {
        let table = from + Int(rest[from]) + 1
        guard table + 12 <= end, rest[table] == 2 else { return }
        let last = min(end, table + 3 + (Int(rest[table + 1] & 0x0F) << 8 | Int(rest[table + 2])) - 4)
        var at = table + 12 + (Int(rest[table + 10] & 0x0F) << 8 | Int(rest[table + 11]))
        var video = -1, newer = false, sound: (Int, Audio.Kind)?, other = false
        while at + 5 <= last {
            let pid = Int(rest[at + 1] & 0x1F) << 8 | Int(rest[at + 2]), length = Int(rest[at + 3] & 0x0F) << 8 | Int(rest[at + 4])
            switch rest[at] {
            case 0x1B, 0x24: if video < 0 { video = pid; newer = rest[at] == 0x24 }
            case 0x0F: if sound == nil { sound = (pid, .aac) }
            case 0x81: if sound == nil { sound = (pid, .ac3) }
            case 0x06:
                var tag = at + 5
                while tag + 2 <= min(last, at + 5 + length) {
                    if rest[tag] == 0x6A, sound == nil { sound = (pid, .ac3) }
                    tag += 2 + Int(rest[tag + 1])
                }
            case 0x01, 0x02, 0x03, 0x04, 0x11, 0x87: other = true
            default: break
            }
            at += 5 + length
        }
        // A picture without its sound, or the other way round, is worse than trying the provider's own format.
        if (video < 0 || sound == nil) && other { unsupported = true }
        if video != videoPID { videoPES = []; openField = nil; videoPID = video; hevc = newer }
        if (sound?.0 ?? -1) != audioPID { audioPES = []; audioRest = []; audioPID = sound?.0 ?? -1 }
        if let sound { audioKind = sound.1 }
    }

    /// Splits off the header of a packetized stream unit.
    private static func unit(_ pes: [UInt8]) -> (from: Int, pts: Int64?, dts: Int64?)? {
        guard pes.count > 9, pes[0] == 0, pes[1] == 0, pes[2] == 1 else { return nil }
        let from = 9 + Int(pes[8])
        guard pes.count > from else { return nil }
        func time(_ at: Int) -> Int64 {
            Int64(pes[at] >> 1 & 7) << 30 | Int64(pes[at + 1]) << 22 | Int64(pes[at + 2] >> 1) << 15 | Int64(pes[at + 3]) << 7 | Int64(pes[at + 4] >> 1)
        }
        let pts = pes[7] & 0x80 != 0 && from >= 14 ? time(9) : nil
        return (from, pts, pes[7] & 0x40 != 0 && from >= 19 ? time(14) : pts)
    }

    /// The 33-bit clock starts over every 26 hours; picks the turn closest to `near`.
    private static func unwrap(_ time: Int64, near: Int64) -> Int64 {
        let turn: Int64 = 1 << 33
        return time + Int64((Double(near - time) / Double(turn)).rounded()) * turn
    }

    // MARK: Picture

    private func flushVideo() {
        defer { videoPES.removeAll(keepingCapacity: true) }
        guard let unit = Self.unit(videoPES) else { return }
        var pictures: [[Range<Int>]] = [[]]
        var hasSlice = false
        for nal in Self.nals(videoPES, unit.from) {
            let kind = kind(videoPES[nal]), slice = kind == .slice || kind == .key
            // A new picture starts at its marker, or at a slice that begins with the first block.
            let first = nal.lowerBound + (hevc ? 2 : 1)
            if hasSlice, [.marker, .vps, .sps, .pps, .info].contains(kind) || (slice && first < nal.upperBound && videoPES[first] & 0x80 != 0) {
                pictures.append([]); hasSlice = false
            }
            pictures[pictures.count - 1].append(nal)
            hasSlice = hasSlice || slice
        }
        for (index, picture) in pictures.enumerated() { add(picture, pts: index == 0 ? unit.pts : nil, dts: index == 0 ? unit.dts : nil) }
    }

    private enum Kind { case slice, key, vps, sps, pps, info, marker, other }

    private func kind(_ nal: ArraySlice<UInt8>) -> Kind {
        if hevc {
            switch nal.first! >> 1 & 63 {
            case 0...15: return .slice
            case 16...23: return .key
            case 32: return .vps
            case 33: return .sps
            case 34: return .pps
            case 35...38: return .marker
            case 39: return .info
            default: return .other
            }
        }
        switch nal.first! & 31 {
        case 1: return .slice
        case 5: return .key
        case 6: return .info
        case 7: return .sps
        case 8: return .pps
        case 9...12: return .marker
        default: return .other
        }
    }

    private static func nals(_ bytes: [UInt8], _ from: Int) -> [Range<Int>] {
        var found: [Range<Int>] = []
        bytes.withUnsafeBufferPointer { b in
            var at = from, start = -1
            let count = b.count
            while at + 2 < count {
                if b[at + 2] > 1 { at += 3 } else if b[at] == 0, b[at + 1] == 0, b[at + 2] == 1 {
                    if start >= 0 { found.append(start..<at) }
                    start = at + 3; at += 3
                } else { at += 1 }
            }
            if start >= 0, start < count { found.append(start..<count) }
            // Zeros before the next marker are not part of the unit.
            found = found.compactMap { range in
                var end = range.upperBound
                while end > range.lowerBound, b[end - 1] == 0 { end -= 1 }
                return end > range.lowerBound ? range.lowerBound..<end : nil
            }
        }
        return found
    }

    private func add(_ picture: [Range<Int>], pts: Int64?, dts: Int64?) {
        var bytes: [UInt8] = [], idr = false, recovery = false, newSPS = false
        var slice: SPS.Slice?
        for nal in picture {
            let body = videoPES[nal]
            switch kind(body) {
            case .vps: if Array(body) != vpsBytes { change { self.vpsBytes = Array(body) } }; continue
            case .sps:
                newSPS = true
                if Array(body) != spsBytes, let parsed = hevc ? SPS(hevc: Array(body)) : SPS(Array(body)) { change { self.sps = parsed; self.spsBytes = Array(body); self.pps = [:] } }
                continue
            case .pps:
                var bits = Bits(body.dropFirst(hevc ? 2 : 1).prefix(8))
                let id = bits.ue()
                if pps[id] != Array(body) { change { self.pps[id] = Array(body) } }
                continue
            case .marker: continue
            case .info: if !hevc, body.dropFirst().first == 6 { recovery = true }
            case .key:
                idr = true
                if slice == nil { slice = sps?.slice(body) }
            case .slice: if slice == nil { slice = sps?.slice(body) }
            case .other: break
            }
            let size = UInt32(body.count)
            bytes.append(contentsOf: [UInt8(size >> 24), UInt8(size >> 16 & 255), UInt8(size >> 8 & 255), UInt8(size & 255)])
            bytes.append(contentsOf: body)
        }
        guard let slice, !pps.isEmpty else { return }
        // Interlaced video may send the two halves of a picture separately, but MP4 keeps them together.
        if let open = openField, slice.field, open.frame == slice.frame, open.bottom != slice.bottom, !samples.isEmpty {
            samples[samples.count - 1].bytes += bytes
            openField = nil
            return
        }
        openField = slice.field ? (slice.frame, slice.bottom) : nil
        let key = idr || (slice.intra && (recovery || newSPS))
        if samples.isEmpty, lastDTS == nil, !key { openField = nil; return }

        var time: Int64, shown: Int64
        if let dts {
            let raw = Self.unwrap(dts, near: (offsets.last ?? 0) + (lastDTS ?? 0))
            if offsets.isEmpty { offsets = [raw - base] }
            time = raw - offsets.last!
            if let last = lastDTS, abs(time - last - frameLength) > Self.jump {
                offsets = [offsets.last!, raw - last - frameLength]
                time = last + frameLength
            }
            if let last = lastDTS { time = max(time, last + 1) }
            shown = time + (pts.map { Self.unwrap($0, near: dts) - dts } ?? 0)
            if let last = lastDTS, time - last < Self.clock / 10 { frameLength = time - last }
        } else {
            guard let last = lastDTS else { return }
            time = last + frameLength; shown = time
        }
        lastDTS = time
        if cut == nil, let first = samples.first {
            let length = time - first.dts
            if let grid { if time / grid != first.dts / grid { cut = samples.count } } else if (key && length >= Self.shortest) || length >= Self.longest { cut = samples.count }
        }
        samples.append(Sample(bytes: bytes, dts: time, pts: shown, key: key))
        emitIfComplete()
    }

    /// New picture settings need a new header, and apply only to what follows.
    private func change(_ apply: () -> Void) {
        // Parts listed in advance share one header.
        if grid != nil, setup != nil { return apply() }
        if setup != nil, !samples.isEmpty { emit(samples.count, end: samples.last!.dts + frameLength) }
        setup = nil
        apply()
    }

    // MARK: Sound

    private func flushAudio() {
        defer { audioPES.removeAll(keepingCapacity: true) }
        guard let unit = Self.unit(audioPES) else { return }
        let carried = audioRest.count
        audioRest += audioPES[unit.from...]
        var at = 0, timed = unit.pts == nil
        while let (frame, header, size) = Audio.frame(audioKind, audioRest, at) {
            guard at + size <= audioRest.count else { break }
            // The time stamp belongs to the first frame that begins in this unit.
            if !timed, at >= carried || carried == 0 { timed = true; synchronize(unit.pts!) }
            if audio != frame { change { self.audio = frame } }
            if let time = nextSound {
                if time >= base { sounds.append(Sound(bytes: Array(audioRest[at + header..<at + size]), time: time)) }
                nextSound = time + Int64(frame.samples) * Self.clock / Int64(frame.rate)
            }
            at += size
        }
        audioRest.removeFirst(min(at, audioRest.count))
        if audioRest.count > 65536 { audioRest = [] }
        emitIfComplete()
    }

    private func synchronize(_ pts: Int64) {
        guard let newest = offsets.last else { nextSound = nil; return }
        let expected = nextSound ?? lastDTS ?? base
        let times = offsets.map { Self.unwrap(pts, near: $0 + expected) - $0 }
        guard let time = times.min(by: { abs($0 - expected) < abs($1 - expected) }), abs(time - (lastDTS ?? time)) < Self.jump * 2 else { nextSound = nil; return }
        // Rounding in the stream's clock is not a gap.
        if nextSound == nil || abs(time - expected) > Self.clock / 20 { nextSound = time }
        if offsets.count > 1, expected - (lastDTS ?? 0) > Self.jump { offsets = [newest] }
    }

    // MARK: Fragments

    /// Sound arrives a little after its picture, so a finished part waits for it.
    private func emitIfComplete() {
        guard let cut, cut < samples.count else { return }
        let end = samples[cut].dts
        if audioPID < 0 || (sounds.last?.time ?? 0) >= end || samples.last!.dts - end > Self.clock * 3 / 2 { emit(cut, end: end) }
    }

    private func emit(_ count: Int, end: Int64) {
        defer { cut = nil }
        guard let sps, let first = samples.first, count > 0 else { return }
        if setup == nil {
            // Without sound yet, wait: the header must describe it.
            if audioPID >= 0, audio == nil, end - first.dts < Self.clock * 6 { return }
            let made = MP4.header(sps: sps, vpsBytes: vpsBytes, spsBytes: spsBytes, pps: pps.sorted { $0.key < $1.key }.map(\.value), audio: audio)
            setup = made
            output(.setup(made))
        }
        let pictures = Array(samples[..<count])
        samples.removeFirst(count)
        let split = sounds.firstIndex { $0.time >= end } ?? sounds.count
        let heard = Array(sounds[..<split])
        sounds.removeFirst(split)
        sequence += 1
        let lengths = pictures.indices.map { UInt32(max(1, ($0 + 1 < pictures.count ? pictures[$0 + 1].dts : end) - pictures[$0].dts)) }
        var tracks = [MP4.Track(id: 1, time: UInt64(first.dts), entries: pictures.enumerated().map { index, picture in
            .init(duration: lengths[index], size: UInt32(picture.bytes.count), flags: picture.key ? 0x0200_0000 : 0x0101_0000, shift: Int32(clamping: picture.pts - picture.dts))
        }, bytes: pictures.map(\.bytes))]
        if let audio, let start = heard.first?.time {
            tracks.append(MP4.Track(id: 2, time: UInt64((Double(start) * Double(audio.rate) / Double(Self.clock)).rounded()), entries: heard.map {
                .init(duration: UInt32(audio.samples), size: UInt32($0.bytes.count), flags: 0x0200_0000, shift: 0)
            }, bytes: heard.map(\.bytes)))
        }
        output(.segment(Segment(start: Double(first.dts) / Double(Self.clock), duration: Double(end - first.dts) / Double(Self.clock), data: MP4.fragment(sequence, tracks))))
    }
}

// MARK: - Reading the streams

struct Bits {
    private let bytes: [UInt8]
    private var at = 0

    /// Drops the bytes that only keep markers from appearing by chance.
    init(_ raw: some Sequence<UInt8>) {
        var clean: [UInt8] = [], zeros = 0
        for byte in raw {
            if zeros >= 2, byte == 3 { zeros = 0; continue }
            zeros = byte == 0 ? zeros + 1 : 0
            clean.append(byte)
        }
        bytes = clean
    }

    mutating func bit() -> Int {
        guard at < bytes.count * 8 else { return 0 }
        defer { at += 1 }
        return Int(bytes[at / 8] >> (7 - at % 8)) & 1
    }
    mutating func u(_ count: Int) -> Int { (0..<count).reduce(0) { value, _ in value << 1 | bit() } }
    mutating func ue() -> Int {
        var zeros = 0
        while zeros < 32, at < bytes.count * 8, bit() == 0 { zeros += 1 }
        return (1 << zeros) - 1 + u(zeros)
    }
    mutating func se() -> Int { let value = ue(); return value & 1 == 1 ? (value + 1) / 2 : -value / 2 }
}

/// The settings of an H.264 picture.
struct SPS {
    struct Slice { let intra, field, bottom: Bool; let frame: Int }

    private(set) var width = 0, height = 0
    private(set) var shape = (1, 1)
    private(set) var chroma = 1, depth = 0, chromaDepth = 0
    private let frameBits: Int, wholeFrames: Bool
    private var planes = false
    /// Profile and level, only in H.265.
    private(set) var level: [UInt8] = []

    init?(_ nal: [UInt8]) {
        guard nal.count > 4 else { return nil }
        var bits = Bits(nal.dropFirst())
        let profile = bits.u(8)
        _ = bits.u(16); _ = bits.ue()
        if [100, 110, 122, 244, 44, 83, 86, 118, 128].contains(profile) {
            chroma = bits.ue()
            if chroma == 3 { planes = bits.bit() == 1 }
            depth = bits.ue(); chromaDepth = bits.ue(); _ = bits.bit()
            if bits.bit() == 1 {
                for list in 0..<(chroma == 3 ? 12 : 8) where bits.bit() == 1 {
                    var last = 8, next = 8
                    for _ in 0..<(list < 6 ? 16 : 64) {
                        if next != 0 { next = (last + bits.se() + 256) % 256 }
                        last = next == 0 ? last : next
                    }
                }
            }
        }
        frameBits = bits.ue() + 4
        switch bits.ue() {
        case 0: _ = bits.ue()
        case 1:
            _ = bits.bit(); _ = bits.se(); _ = bits.se()
            for _ in 0..<min(255, bits.ue()) { _ = bits.se() }
        default: break
        }
        _ = bits.ue(); _ = bits.bit()
        let across = bits.ue() + 1, down = bits.ue() + 1
        wholeFrames = bits.bit() == 1
        if !wholeFrames { _ = bits.bit() }
        _ = bits.bit()
        width = across * 16
        height = down * 16 * (wholeFrames ? 1 : 2)
        if bits.bit() == 1 {
            let x = chroma == 1 || chroma == 2 ? 2 : 1, y = (chroma == 1 ? 2 : 1) * (wholeFrames ? 1 : 2)
            width -= (bits.ue() + bits.ue()) * x
            height -= (bits.ue() + bits.ue()) * y
        }
        if bits.bit() == 1, bits.bit() == 1 {
            let known = [(1, 1), (1, 1), (12, 11), (10, 11), (16, 11), (40, 33), (24, 11), (20, 11), (32, 11), (80, 33), (18, 11), (15, 11), (64, 33), (160, 99), (4, 3), (3, 2), (2, 1)]
            let id = bits.u(8)
            if id == 255 { shape = (bits.u(16), bits.u(16)) } else if id < known.count { shape = known[id] }
            if shape.0 == 0 || shape.1 == 0 { shape = (1, 1) }
        }
        guard width > 0, height > 0, width <= 8192, height <= 8192, frameBits <= 16 else { return nil }
    }

    /// The settings of an H.265 picture.
    init?(hevc nal: [UInt8]) {
        guard nal.count > 15 else { return nil }
        var bits = Bits(nal.dropFirst(2))
        _ = bits.u(4)
        let layers = bits.u(3)
        _ = bits.bit()
        level = (0..<12).map { _ in UInt8(bits.u(8)) }
        let present = (0..<layers).map { _ in (bits.bit() == 1, bits.bit() == 1) }
        if layers > 0 { _ = bits.u((8 - layers) * 2) }
        for (profile, level) in present { for _ in 0..<((profile ? 11 : 0) + (level ? 1 : 0)) { _ = bits.u(8) } }
        _ = bits.ue()
        chroma = bits.ue()
        if chroma == 3 { _ = bits.bit() }
        width = bits.ue(); height = bits.ue()
        if bits.bit() == 1 {
            width -= (bits.ue() + bits.ue()) * (chroma == 1 || chroma == 2 ? 2 : 1)
            height -= (bits.ue() + bits.ue()) * (chroma == 1 ? 2 : 1)
        }
        depth = bits.ue(); chromaDepth = bits.ue()
        frameBits = 0; wholeFrames = true
        guard width > 0, height > 0, width <= 8192, height <= 8192, chroma <= 3, depth <= 8, chromaDepth <= 8 else { return nil }
    }

    func slice(_ nal: ArraySlice<UInt8>) -> Slice {
        // In H.265 the unit's own type tells the start points apart.
        if !level.isEmpty { return Slice(intra: false, field: false, bottom: false, frame: 0) }
        var bits = Bits(nal.dropFirst().prefix(24))
        _ = bits.ue()
        let type = bits.ue() % 5
        _ = bits.ue()
        if planes { _ = bits.u(2) }
        let frame = bits.u(frameBits), field = !wholeFrames && bits.bit() == 1
        return Slice(intra: type == 2 || type == 4, field: field, bottom: field && bits.bit() == 1, frame: frame)
    }
}

struct Audio: Equatable {
    enum Kind { case aac, ac3 }

    let kind: Kind
    let rate, samples, channels: Int
    /// What the header needs to describe the sound.
    let config: [UInt8]

    static let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    /// The next whole frame's description, header length and size. Skips what is not a frame by returning a frame-less step of the caller's buffer.
    static func frame(_ kind: Kind, _ b: [UInt8], _ at: Int) -> (Audio, Int, Int)? {
        guard at + 8 <= b.count else { return nil }
        switch kind {
        case .aac:
            guard b[at] == 0xFF, b[at + 1] & 0xF6 == 0xF0 else { return nil }
            let index = Int(b[at + 2] >> 2 & 15), type = Int(b[at + 2] >> 6) + 1, channels = Int(b[at + 2] & 1) << 2 | Int(b[at + 3] >> 6)
            let size = Int(b[at + 3] & 3) << 11 | Int(b[at + 4]) << 3 | Int(b[at + 5] >> 5), header = b[at + 1] & 1 == 1 ? 7 : 9
            guard index < rates.count, size > header else { return nil }
            var bits: [(Int, Int)]
            if rates[index] <= 24000, index >= 3 {
                // Low rates carry the upper half of the sound separately (HE-AAC), and stereo too when the core is mono.
                // Unlike a transport stream, MP4 must say so.
                bits = [(channels == 1 ? 29 : 5, 5), (index, 4), (channels, 4), (index - 3, 4), (type, 5), (0, 3)]
            } else { bits = [(type, 5), (index, 4), (channels, 4), (0, 3)] }
            var value = 0, count = 0, config: [UInt8] = []
            bits.append((0, (8 - bits.reduce(0) { $0 + $1.1 } % 8) % 8))
            for (part, width) in bits {
                value = value << width | part; count += width
                while count >= 8 { config.append(UInt8(value >> (count - 8) & 255)); count -= 8 }
            }
            return (Audio(kind: .aac, rate: rates[index], samples: 1024, channels: channels == 1 && rates[index] <= 24000 ? 2 : max(1, channels), config: config), header, size)
        case .ac3:
            guard b[at] == 0x0B, b[at + 1] == 0x77, b[at + 5] >> 3 <= 10 else { return nil }
            let rateCode = Int(b[at + 4] >> 6), sizeCode = Int(b[at + 4] & 63)
            guard rateCode < 3, sizeCode < 38 else { return nil }
            let kilobits = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640][sizeCode / 2]
            let words = [kilobits * 2, kilobits * 96000 / 44100 + sizeCode % 2, kilobits * 3][rateCode]
            var bits = Bits(b[(at + 5)..<(at + 8)])
            let id = bits.u(5), mode = bits.u(3), layout = bits.u(3)
            if layout & 1 == 1, layout != 1 { _ = bits.u(2) }
            if layout & 4 != 0 { _ = bits.u(2) }
            if layout == 2 { _ = bits.u(2) }
            let bass = bits.bit()
            let packed = rateCode << 22 | id << 17 | mode << 14 | layout << 11 | bass << 10 | (sizeCode / 2) << 5
            return (Audio(kind: .ac3, rate: [48000, 44100, 32000][rateCode], samples: 1536, channels: [2, 1, 2, 3, 3, 4, 4, 5][layout] + bass,
                          config: [UInt8(packed >> 16 & 255), UInt8(packed >> 8 & 255), UInt8(packed & 255)]), 0, words * 2)
        }
    }
}

// MARK: - Writing MP4

enum MP4 {
    struct Entry { let duration, size, flags: UInt32; let shift: Int32 }
    struct Track { let id: UInt32; let time: UInt64; let entries: [Entry]; let bytes: [[UInt8]] }

    private static func be(_ value: some FixedWidthInteger) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
    private static func u16(_ value: Int) -> [UInt8] { be(UInt16(clamping: value)) }
    private static func u32(_ value: Int) -> [UInt8] { be(UInt32(clamping: value)) }
    private static func box(_ name: String, _ parts: [UInt8]...) -> [UInt8] {
        let size = parts.reduce(8) { $0 + $1.count }
        return parts.reduce(into: u32(size) + Array(name.utf8)) { $0 += $1 }
    }
    private static let matrix = u32(0x10000) + u32(0) + u32(0) + u32(0) + u32(0x10000) + u32(0) + u32(0) + u32(0) + u32(0x4000_0000)

    static func header(sps: SPS, vpsBytes: [UInt8], spsBytes: [UInt8], pps: [[UInt8]], audio: Audio?) -> Data {
        let settings: [UInt8]
        if sps.level.isEmpty {
            var avcC: [UInt8] = [1, spsBytes[1], spsBytes[2], spsBytes[3], 0xFF, 0xE1] + u16(spsBytes.count) + spsBytes + [UInt8(pps.count)]
            for set in pps { avcC += u16(set.count) + set }
            if ![66, 77, 88].contains(spsBytes[1]) { avcC += [0xFC | UInt8(sps.chroma), 0xF8 | UInt8(sps.depth), 0xF8 | UInt8(sps.chromaDepth), 0] }
            settings = box("avcC", avcC)
        } else {
            var hvcC: [UInt8] = [1] + sps.level + [0xF0, 0, 0xFC, 0xFC | UInt8(sps.chroma), 0xF8 | UInt8(sps.depth), 0xF8 | UInt8(sps.chromaDepth), 0, 0, 0x0F, 3]
            for (type, sets) in [(UInt8(32), [vpsBytes]), (33, [spsBytes]), (34, pps)] {
                hvcC += [0x80 | type] + u16(sets.count)
                for set in sets { hvcC += u16(set.count) + set }
            }
            settings = box("hvcC", hvcC)
        }
        let visual: [UInt8] = [UInt8](repeating: 0, count: 6) + u16(1) + [UInt8](repeating: 0, count: 16) + u16(sps.width) + u16(sps.height)
            + u32(0x480000) + u32(0x480000) + u32(0) + u16(1) + [UInt8](repeating: 0, count: 32) + u16(24) + [0xFF, 0xFF]
        let picture = box(sps.level.isEmpty ? "avc1" : "hvc1", visual, settings, box("pasp", u32(sps.shape.0), u32(sps.shape.1)))
        var tracks = track(1, width: sps.width * sps.shape.0 / sps.shape.1, height: sps.height, scale: 90000, kind: "vide", media: box("vmhd", u32(1), u32(0), u32(0)), entry: picture)
        var extends = box("trex", u32(0), u32(1), u32(1), u32(0), u32(0), u32(0))
        if let audio {
            let sound: [UInt8] = [UInt8](repeating: 0, count: 6) + u16(1) + u32(0) + u32(0) + u16(audio.channels) + u16(16) + u32(0) + u16(audio.rate) + u16(0)
            let entry: [UInt8]
            switch audio.kind {
            case .ac3: entry = box("ac-3", sound, box("dac3", audio.config))
            case .aac:
                let config: [UInt8] = [5, UInt8(audio.config.count)] + audio.config
                let decoder: [UInt8] = [4, UInt8(13 + config.count), 0x40, 0x15, 0, 0, 0] + u32(0) + u32(0) + config
                entry = box("mp4a", sound, box("esds", u32(0), [3, UInt8(3 + decoder.count + 3), 0, 2, 0], decoder, [6, 1, 2]))
            }
            tracks += track(2, width: 0, height: 0, scale: audio.rate, kind: "soun", media: box("smhd", u32(0), u32(0)), entry: entry)
            extends += box("trex", u32(0), u32(2), u32(1), u32(0), u32(0), u32(0))
        }
        let movie = box("mvhd", u32(0), u32(0), u32(0), u32(1000), u32(0), u32(0x10000), u16(0x100), [UInt8](repeating: 0, count: 10), matrix, [UInt8](repeating: 0, count: 24), u32(3))
        return Data(box("ftyp", Array("iso5".utf8), u32(512), Array("iso5iso6mp41".utf8)) + box("moov", movie, tracks, box("mvex", extends)))
    }

    private static func track(_ id: Int, width: Int, height: Int, scale: Int, kind: String, media: [UInt8], entry: [UInt8]) -> [UInt8] {
        let head = box("tkhd", u32(3), u32(0), u32(0), u32(id), u32(0), u32(0), u32(0), u32(0), u16(0), u16(0), u16(id == 2 ? 0x100 : 0), u16(0), matrix, u16(width), u16(0), u16(height), u16(0))
        let empty = box("stts", u32(0), u32(0)) + box("stsc", u32(0), u32(0)) + box("stsz", u32(0), u32(0), u32(0)) + box("stco", u32(0), u32(0))
        let data = box("dinf", box("dref", u32(0), u32(1), box("url ", u32(1))))
        return box("trak", head, box("mdia", box("mdhd", u32(0), u32(0), u32(0), u32(scale), u32(0), u16(0x55C4), u16(0)),
                                     box("hdlr", u32(0), u32(0), Array(kind.utf8), u32(0), u32(0), u32(0), [0]),
                                     box("minf", media, data, box("stbl", box("stsd", u32(0), u32(1), entry), empty))))
    }

    static func fragment(_ sequence: UInt32, _ tracks: [Track]) -> Data {
        func moof(_ offsets: [Int]) -> [UInt8] {
            var body = box("mfhd", u32(0), be(sequence))
            for (track, offset) in zip(tracks, offsets) {
                var run = u32(track.entries.count) + u32(offset)
                run.reserveCapacity(run.count + track.entries.count * 16)
                for entry in track.entries { run += be(entry.duration) + be(entry.size) + be(entry.flags) + be(entry.shift) }
                body += box("traf", box("tfhd", u32(0x020000), be(track.id)), box("tfdt", u32(0x0100_0000), be(track.time)), box("trun", u32(0x0100_0F01), run))
            }
            return box("moof", body)
        }
        let start = moof(tracks.map { _ in 0 }).count + 8
        var offsets: [Int] = [], total = 0
        for track in tracks { offsets.append(start + total); total += track.bytes.reduce(0) { $0 + $1.count } }
        var data = Data(moof(offsets) + u32(total + 8) + Array("mdat".utf8))
        data.reserveCapacity(data.count + total)
        for track in tracks { for bytes in track.bytes { data.append(contentsOf: bytes) } }
        return data
    }
}
