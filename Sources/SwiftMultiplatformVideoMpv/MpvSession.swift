/*
 * Copyright 2026 The Android Open Source Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
// Modified for SwiftMultiplatform: what mpv's events mean for the shared contract, and which commands it gets. No libmpv here, so that it is
// tested on every machine with made-up events.
import SwiftMultiplatformRuntime
import SwiftMultiplatformVideo

/// A track as mpv lists it.
struct MpvTrack: Equatable {
    var kind: TrackKind
    var id: Int
    var language = "", title = "", codec = ""
    var selected = false
    var shared: MediaTrack {
        MediaTrack(id: "\(id)", kind: kind, label: !title.isEmpty ? title : !language.isEmpty ? language : "Track \(id)", language: language, isSelected: selected)
    }
}
/// The value of a property mpv reports.
enum MpvValue: Equatable { case none, flag(Bool), number(Double), int(Int), string(String), tracks([MpvTrack]) }
/// What mpv tells, without its types.
enum MpvEvent: Equatable {
    /// The answer to `loadfile`: the playlist entry it made, or why it made none.
    case loadReply(generation: UInt64, entry: Int64?, error: String?)
    case startFile(entry: Int64)
    case fileLoaded
    case endFile(entry: Int64, error: String?)
    /// Playback goes on after a seek.
    case restarted
    /// mpv would not seek (a live stream).
    case seekFailed
    case property(String, MpvValue)
}
enum MpvAction: Equatable {
    case command([String])
    /// Ask for every property afresh: mpv then reports each, also the ones that are as they were in the file before.
    case observe
    /// Something of the snapshot may have changed.
    case publish
}

/// One player's state, as far as mpv has told it. A value: whoever owns it guards it.
struct MpvSession {
    /// Words that Compose draws. Everything else (PGS, VobSub, DVB, styled ASS) mpv draws into the video.
    static let textCodecs: Set<String> = ["subrip", "srt", "webvtt", "mov_text", "text"]
    /// The number `seek` is sent with, so that a refusal is told from other answers.
    static let seekReply = UInt64.max
    static let observed = ["pause", "eof-reached", "paused-for-cache", "mute", "time-pos", "duration", "demuxer-cache-time", "speed",
                           "dwidth", "dheight", "sub-text", "track-list"]

    private(set) var reading = MpvStatsReading()

    private(set) var generation: UInt64 = 0
    private var wanted: Int64?, started: Int64?, fileRead: Int64?
    private var handedOver = false
    private var subtitles: [SubtitleFile] = []
    private var pendingSeek: Int64?, seeking = false
    private var error: String?
    private var paused = false, ended = false, starved = false, muted: Bool?
    private var time = 0.0, duration = 0.0, cacheTime = 0.0
    private(set) var width = 0, height = 0
    private var speed: Float = 1
    private var tracks: [MpvTrack] = []
    private var text = ""

    private var isCurrent: Bool { wanted != nil && started == wanted }
    var isLoaded: Bool { wanted != nil && fileRead == wanted }
    private var textSubtitles: Bool { tracks.contains { $0.kind == .subtitle && $0.selected && Self.textCodecs.contains($0.codec) } }

    /// Forgets the file before. The result goes with `loadfile`, so that its answer is told from older ones.
    mutating func open(subtitles: [SubtitleFile]) -> UInt64 {
        var fresh = MpvSession()
        fresh.generation = generation + 1; fresh.started = started; fresh.subtitles = subtitles
        fresh.speed = speed; fresh.muted = muted
        self = fresh
        return generation
    }

    /// Before the file is read mpv can't seek; the place is kept until it is.
    mutating func seek(toMs: Int64, exact: Bool = true) -> [MpvAction] {
        if !isLoaded { pendingSeek = toMs; return [] }
        seeking = true; ended = false; time = Double(toMs) / 1000
        return [.command(Self.seekCommand(toMs, exact: exact))]
    }
    private static func seekCommand(_ ms: Int64, exact: Bool = true) -> [String] { ["seek", "\(Double(ms) / 1000)", exact ? "absolute+exact" : "absolute+keyframes"] }

    mutating func handle(_ event: MpvEvent) -> [MpvAction] {
        switch event {
        case let .loadReply(g, entry, failure):
            guard g == generation else { return [] }
            if let failure { error = "It can't be played: \(failure)."; return [.publish] }
            // Without it nothing would ever be current, and the player would buffer for ever.
            guard let entry else { error = "It can't be played: this libmpv is too old."; return [.publish] }
            wanted = entry
            return (isCurrent ? [.observe] : []) + handOver()
        case let .startFile(entry):
            started = entry
            return isCurrent ? [.observe] : []
        case .fileLoaded:
            fileRead = started
            return handOver()
        case let .endFile(entry, failure):
            guard entry == wanted, let failure else { return [] }
            error = "It can't be played: \(failure)."
            return [.publish]
        case .restarted:
            guard isLoaded, seeking else { return [] }
            seeking = false
            // What changed and changed back during the seek mpv doesn't report again by itself.
            return [.observe, .publish]
        case .seekFailed:
            guard seeking else { return [] }
            seeking = false
            return [.observe, .publish]
        case let .property(name, value):
            return take(name, value)
        }
    }

    /// Once the wanted file is read: its subtitle files, and a seek that waited.
    private mutating func handOver() -> [MpvAction] {
        guard isLoaded, !handedOver else { return [] }
        handedOver = true
        var actions: [MpvAction] = subtitles.map { .command(["sub-add", $0.url, "auto", $0.label.isEmpty ? $0.language : $0.label, $0.language]) }
        if let at = pendingSeek { pendingSeek = nil; actions += seek(toMs: at) }
        return actions + [.publish]
    }

    private mutating func take(_ name: String, _ value: MpvValue) -> [MpvAction] {
        guard isCurrent else { return [] }
        var flag: Bool { value == .flag(true) }
        var number: Double? { if case .number(let n) = value { return n }; return nil }
        var whole: Int? { if case .int(let i) = value { return i }; return nil }
        var integer: Int { whole ?? 0 }
        var string: String? { if case .string(let s) = value { return s }; return nil }
        var extra: [MpvAction] = []
        switch name {
        case "pause": paused = flag
        case "eof-reached": ended = flag
        case "paused-for-cache": starved = flag
        case "mute": if case .flag(let m) = value { muted = m }
        case "time-pos":
            if !seeking, let number {
                // It comes with every frame of the video: published a quarter second at a time, as the other engines tick.
                let same = Int(number * 4) == Int(time * 4)
                time = number
                if same { return [] }
            }
        case "duration": duration = number ?? 0
        case "demuxer-cache-time": cacheTime = number ?? 0
        case "speed": if let number { speed = Float(number) }
        case "dwidth": width = integer
        case "dheight": height = integer
        case "demuxer-cache-duration": reading.cacheSeconds = number
        case "cache-speed": reading.bytesPerSecond = whole.map(Double.init)
        case "frame-drop-count": reading.droppedFrames = whole
        case "decoder-frame-drop-count": reading.decoderDroppedFrames = whole
        case "video-format": reading.videoCodec = string
        case "audio-codec-name": reading.audioCodec = string
        case "hwdec-current": reading.hardwareDecoder = string
        case "estimated-vf-fps": reading.framesPerSecond = number
        case "sub-text": if case .string(let s) = value { text = s } else { text = "" }
        case "track-list":
            if case .tracks(let t) = value { tracks = t } else { tracks = [] }
            let pictures = tracks.contains { $0.kind == .subtitle && $0.selected } && !textSubtitles
            extra = [.command(["set", "sub-visibility", pictures ? "yes" : "no"])]
        default: return []
        }
        return extra + [.publish]
    }

    func apply(to previous: PlaybackSnapshot) -> PlaybackSnapshot {
        guard generation > 0 else { return previous }
        func ms(_ t: Double) -> Int64 { t.isFinite && t > 0 ? Int64((t * 1000).rounded()) : 0 }
        var s = previous
        if let error { s.state = .failed(error) }
        else if !isLoaded { s.state = .buffering }
        else {
            s.state = ended ? .ended : paused ? .paused : starved || seeking ? .buffering : .playing
            if !seeking { s.positionMs = ms(ended ? duration : time) }
            s.durationMs = ms(duration)
            s.bufferedMs = ms(cacheTime)
            s.speed = speed
        }
        s.videoWidth = width; s.videoHeight = height
        s.isMuted = muted ?? s.isMuted
        s.tracks = tracks.map(\.shared)
        s.cues = text.isEmpty || !textSubtitles ? [] : [SubtitleCue(text)]
        return s
    }

    /// Everything mpv is told to open `source`; the last is `loadfile`. `file` turns an address into what mpv can read.
    static func openCommands(_ source: MediaSource, file: (String) -> String) -> [[String]] {
        // A line break would end a header and start another.
        func clean(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.filter { $0 != "\r" && $0 != "\n" })) }
        var all = [["change-list", "http-header-fields", "clr", ""]]
        all += source.headers.sorted { $0.key < $1.key }.map { ["change-list", "http-header-fields", "append", clean("\($0.key): \($0.value)")] }
        all.append(["set", "start", source.startPositionMs > 0 ? "\(Double(source.startPositionMs) / 1000)" : "none"])
        all.append(["set", "force-media-title", source.title])
        // No subtitles until they are asked for, as the other engines do.
        all += [["set", "aid", "auto"], ["set", "sid", "no"], ["set", "vid", "auto"], ["set", "pause", "no"]]
        all.append(["loadfile", file(source.url), "replace"])
        return all
    }
}
