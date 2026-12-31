// What each native player's raw readings mean as `PlaybackStats`, and the pauses by one rule for all of them. No platform imports, so
// that it is tested on every machine with made-up readings. A web page does this in page/video.js.

/// Playback stopped by itself: the same rule as the web's. A stall counts once playback has run, not in the moment after a seek.
struct PlaybackPauseLog {
    static let settleSeconds = 3.0, kept = 50, readingsKept = 6, secondsBetweenReadings = 1.0
    private(set) var pauses: [PlaybackPause] = []
    private var ran = false, soughtAt = -Double.infinity, beganAt: Double?
    /// The last few readings of what was loaded ahead, one a second: the oldest is what a pause says it had before.
    private var aheads: [Double] = [], readAt = -Double.infinity
    private var lastPosition: Double?, lastAt = 0.0

    /// With less than a second loaded it waited for data. No player here tells the wait for a first byte from the rest, so the
    /// server and the network aren't told apart.
    static func waitedFor(ahead: Double) -> PlaybackWait { ahead >= 1 ? .decoder : .data }

    /// Another source: its start is no pause. Those of the sources before stay.
    mutating func opened(now: Double) {
        end(now: now)
        ran = false; aheads = []; lastPosition = nil; soughtAt = -.infinity
    }
    mutating func sought(now: Double) {
        end(now: now)
        soughtAt = now; lastPosition = nil
    }
    /// `position` and `ahead` in seconds; `now` on any clock that only goes forward.
    mutating func follow(_ state: PlaybackState, position: Double, ahead: Double, now: Double) {
        // A seek that didn't come through `sought`, from the system's own controls: the place jumps.
        if let lastPosition, position < lastPosition - 1 || position - lastPosition > (now - lastAt) * 4 + 3 { sought(now: now) }
        lastPosition = position; lastAt = now
        switch state {
        case .playing:
            ran = true
            end(now: now)
        case .buffering:
            if ran && beganAt == nil && now - soughtAt > Self.settleSeconds {
                beganAt = now
                pauses.append(PlaybackPause(atSeconds: position, lengthMs: nil, aheadBeforeSeconds: aheads.first ?? ahead, waitedFor: Self.waitedFor(ahead: ahead)))
                if pauses.count > Self.kept { pauses.removeFirst() }
            }
        default: end(now: now)
        }
        if now - readAt >= Self.secondsBetweenReadings {
            readAt = now
            aheads.append(ahead)
            if aheads.count > Self.readingsKept { aheads.removeFirst() }
        }
    }
    private mutating func end(now: Double) {
        guard let began = beganAt else { return }
        beganAt = nil
        if !pauses.isEmpty { pauses[pauses.count - 1].lengthMs = StatsNumber.whole((now - began) * 1000) }
    }
}

enum StatsNumber {
    /// `Int` has 32 bits on some televisions: a number too large stays at the largest.
    static func whole(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return value >= Double(Int.max) ? Int.max : value <= Double(Int.min) ? Int.min : Int(value.rounded())
    }
    /// nil for "not known": absent, not a number, or not above zero.
    static func positive(_ value: Double?) -> Int? { value.flatMap { $0.isFinite && $0 >= 0.5 ? whole($0) : nil } }
    /// nil for absent or below zero; zero is a count.
    static func count(_ value: Double?) -> Int? { value.flatMap { $0.isFinite && $0 >= 0 ? whole($0) : nil } }
    static func name(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = String(text.drop { $0 == " " }.reversed().drop { $0 == " " }.reversed())
        return trimmed.isEmpty ? nil : trimmed
    }
    /// A decoder's name with its kind, as long as both fit a line of 40; else the kind alone.
    static func decoder(_ name: String?, hardware: Bool?) -> String? {
        let kind = hardware.map { $0 ? "hardware" : "software" }
        guard let name = self.name(name) else { return kind }
        guard let kind else { return name }
        let both = "\(name), \(kind)"
        return both.count <= 40 ? both : kind
    }
}

/// What every player knows, from its snapshot.
extension PlaybackStats {
    static func of(_ snapshot: PlaybackSnapshot, pauses: [PlaybackPause]) -> PlaybackStats {
        var stats = PlaybackStats()
        stats.width = snapshot.videoWidth; stats.height = snapshot.videoHeight
        stats.loadedSeconds = max(0, Double(snapshot.bufferedMs - snapshot.positionMs) / 1000)
        stats.pauses = pauses
        return stats
    }
}

/// SwiftPlayer.kt's `onStats`: a line for each value it knows, the name and the value with a tab between.
enum ExoStats {
    static func stats(_ text: String, base: PlaybackStats) -> PlaybackStats {
        var values: [Substring: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            if parts.count == 2 { values[parts[0]] = String(parts[1]) }
        }
        func number(_ key: Substring) -> Double? { values[key].flatMap(Double.init) }
        func codec(_ codecs: Substring, _ mimeType: Substring) -> String? {
            if let given = StatsNumber.name(values[codecs]) { return given }
            guard let type = StatsNumber.name(values[mimeType]) else { return nil }
            let short = Media3State.codec(mimeType: type)
            return short.split(separator: "/").last.map(String.init)
        }
        var stats = base
        stats.droppedFrames = StatsNumber.count(number("dropped"))
        stats.frames = StatsNumber.count(number("rendered")).map { $0 + (stats.droppedFrames ?? 0) }
        stats.videoCodec = codec("videoCodecs", "videoMime")
        stats.audioCodec = codec("audioCodecs", "audioMime")
        stats.decoder = StatsNumber.decoder(values["decoder"], hardware: number("hardware").map { $0 != 0 })
        let bitrates = [number("videoBitrate"), number("audioBitrate")].compactMap { $0 }.filter { $0 > 0 }
        stats.bitrate = StatsNumber.positive(bitrates.reduce(0, +)) ?? 0
        stats.framesPerSecond = number("frameRate").flatMap { $0 > 0 ? $0 : nil }
        stats.arrivalBitrate = StatsNumber.positive(number("bandwidth"))
        stats.loadMs = StatsNumber.count(number("loadMs"))
        if let media = number("mediaMs"), let load = number("loadMs"), media > 0, load > 0 { stats.speed = media / load }
        stats.openRequests = StatsNumber.count(number("openRequests"))
        stats.loadingMs = StatsNumber.count(number("loadingMs"))
        stats.firstPictureMs = StatsNumber.count(number("firstPictureMs"))
        stats.loadErrors = StatsNumber.count(number("errors"))
        return stats
    }
}

/// AVPlayerItem's logs and properties. No address from either log is ever taken.
struct AccessLogReading {
    /// Bits a second, of the newest entry; below zero where the log doesn't know.
    var observedBitrate: Double?, indicatedBitrate: Double?
    /// One for each entry of the log; below zero where an entry doesn't know.
    var droppedFrames: [Int] = []
    var errors: Int?
    var keepsUp: Bool?
    /// The formats' four characters.
    var videoFormat: UInt32?, audioFormat: UInt32?

    static func text(_ fourCharacters: UInt32) -> String? {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: fourCharacters >> $0) }
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return nil }
        return StatsNumber.name(String(decoding: bytes, as: UTF8.self))
    }
    func stats(base: PlaybackStats) -> PlaybackStats {
        var stats = base
        stats.arrivalBitrate = StatsNumber.positive(observedBitrate)
        stats.bitrate = StatsNumber.positive(indicatedBitrate) ?? 0
        if let arrival = stats.arrivalBitrate, stats.bitrate > 0 { stats.speed = Double(arrival) / Double(stats.bitrate) }
        let dropped = droppedFrames.filter { $0 >= 0 }
        stats.droppedFrames = dropped.isEmpty ? nil : dropped.reduce(0, +)
        stats.loadErrors = errors
        stats.keepsUp = keepsUp
        stats.videoCodec = videoFormat.flatMap(Self.text)
        stats.audioCodec = audioFormat.flatMap(Self.text)
        return stats
    }
}

/// What AetherEngine publishes.
struct AetherReading {
    /// "VideoToolbox HEVC (HW)", "dav1d AV1 (SW)".
    var decoderLabel: String?
    var videoCodec: String?, audioCodec: String?
    var frameRate: Double?
    /// Bits a second of the video in its file; 0 while unknown.
    var sourceBitrate: Int64 = 0
    var averageMbps: Double?, throughputMbps: Double?
    var droppedFrames: Int?

    static func decoder(_ label: String?) -> String? {
        guard let label = StatsNumber.name(label) else { return nil }
        let hardware: Bool? = label.hasSuffix("(HW)") ? true : label.hasSuffix("(SW)") ? false : nil
        return StatsNumber.decoder(label.split(separator: " ").first.map(String.init), hardware: hardware)
    }
    func stats(base: PlaybackStats) -> PlaybackStats {
        var stats = base
        stats.decoder = Self.decoder(decoderLabel)
        stats.videoCodec = StatsNumber.name(videoCodec)
        stats.audioCodec = StatsNumber.name(audioCodec)
        stats.framesPerSecond = frameRate.flatMap { $0 > 0 ? $0 : nil }
        stats.bitrate = StatsNumber.positive(Double(sourceBitrate)) ?? StatsNumber.positive(averageMbps.map { $0 * 1_000_000 }) ?? 0
        stats.arrivalBitrate = StatsNumber.positive(throughputMbps.map { $0 * 1_000_000 })
        stats.droppedFrames = droppedFrames.flatMap { $0 >= 0 ? $0 : nil }
        return stats
    }
}

/// mpv's properties that are only asked for while someone watches.
struct MpvStatsReading: Equatable {
    static let properties = ["demuxer-cache-duration", "cache-speed", "frame-drop-count", "decoder-frame-drop-count", "video-format", "audio-codec-name",
                             "hwdec-current", "estimated-vf-fps"]
    var cacheSeconds: Double?, bytesPerSecond: Double?, droppedFrames: Int?, decoderDroppedFrames: Int?
    var videoCodec: String?, audioCodec: String?, hardwareDecoder: String?, framesPerSecond: Double?

    /// mpv says "no" when it decodes in software.
    static func decoder(_ hardwareDecoder: String?) -> String? {
        guard let name = StatsNumber.name(hardwareDecoder) else { return nil }
        return name == "no" ? "software" : StatsNumber.decoder(name, hardware: true)
    }
    func stats(base: PlaybackStats) -> PlaybackStats {
        var stats = base
        if let cacheSeconds, cacheSeconds >= 0 { stats.loadedSeconds = cacheSeconds }
        stats.arrivalBitrate = StatsNumber.positive(bytesPerSecond.map { $0 * 8 })
        if droppedFrames != nil || decoderDroppedFrames != nil { stats.droppedFrames = (droppedFrames ?? 0) + (decoderDroppedFrames ?? 0) }
        stats.videoCodec = StatsNumber.name(videoCodec)
        stats.audioCodec = StatsNumber.name(audioCodec)
        stats.decoder = Self.decoder(hardwareDecoder)
        stats.framesPerSecond = framesPerSecond.flatMap { $0 > 0 ? $0 : nil }
        return stats
    }
}
