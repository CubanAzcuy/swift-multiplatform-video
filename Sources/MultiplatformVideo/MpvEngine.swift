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
// Modified for MetalCompose: the libmpv engine of Linux (and of Windows later), with the approach of Flutter's media_kit: libmpv's client
// API for the player and its render API for the picture. Written from mpv's client.h and render.h; no code of media_kit's is here.
//
// Three threads: the app's (the main thread, which only ever sends mpv asynchronous commands), one that waits for mpv's events and
// hands their sum to the main thread, and one that renders frames. None of them waits for another.
#if canImport(CMpv)
import CMpv
import Dispatch
#if canImport(Glibc)
import Glibc
#endif
import MetalComposeRuntime

/// A decoded picture: `width * height * 4` bytes, red green blue and an unused 255.
public struct VideoFrame: Sendable {
    public let serial: Int
    public let width: Int, height: Int
    public let rgba: [UInt8]
}

public final class MpvEngine: VideoPlayerEngine {
    public let snapshot = mutableStateOf(PlaybackSnapshot())
    /// Counts the pictures: a surface that reads it is drawn again for each.
    public let frames = mutableStateOf(0)
    private var core: MpvCore?
    private var wantsPlay = false, opened = false

    /// `mpvOptions`: mpv's own options, over the ones set here (`["ao": "null"]`, `["hwdec": "auto-copy"]`).
    public init(options: PlayerOptions = PlayerOptions(), mpvOptions: [String: String] = [:]) {
        snapshot.value.isMuted = options.muted
        var all = ["mute": options.muted ? "yes" : "no", "loop-file": options.loops ? "inf" : "no"]
        for (k, v) in mpvOptions { all[k] = v }
        core = MpvCore(options: all)
        guard let core else { snapshot.value.state = .failed("libmpv could not be started."); return }
        core.changed = { [weak self] in self?.apply($0) }
        core.drawn = { [weak self] in self?.frames.value = $0 }
    }
    deinit { core?.shutdown() }

    private func apply(_ m: MpvState) {
        guard core != nil, opened else { return }
        var s = snapshot.value
        func ms(_ t: Double) -> Int64 { t.isFinite && t > 0 ? Int64(t * 1000) : 0 }
        if let error = m.error { s.state = .failed(error) }
        else if !m.loaded { s.state = .buffering }
        else {
            if m.ended { s.state = .ended }
            else if m.pause { s.state = .paused }
            else { s.state = m.starved || m.seeking ? .buffering : .playing }
            if !m.seeking { s.positionMs = ms(m.ended ? m.duration : m.time) }
            s.durationMs = ms(m.duration)
            s.bufferedMs = ms(m.cacheTime)
        }
        s.videoWidth = m.width; s.videoHeight = m.height
        s.speed = m.speed
        s.isMuted = m.muted ?? s.isMuted
        s.tracks = m.tracks.map(\.track)
        s.cues = m.subtitleText.isEmpty || !m.textSubtitles ? [] : [SubtitleCue(m.subtitleText)]
        if s != snapshot.value { snapshot.value = s }
    }

    // MARK: VideoPlayerEngine

    public func open(_ source: MediaSource) {
        guard let core else { return }
        var s = PlaybackSnapshot()
        s.speed = snapshot.value.speed; s.isMuted = snapshot.value.isMuted; s.isFullScreen = snapshot.value.isFullScreen; s.state = .buffering
        snapshot.value = s
        opened = true; wantsPlay = true
        core.open(source)
    }
    public func play() {
        guard let core else { return }
        wantsPlay = true
        // At the end, play starts again.
        if snapshot.value.state == .ended { core.command(["seek", "0", "absolute+exact"]) }
        core.set("pause", "no")
    }
    public func pause() { wantsPlay = false; core?.set("pause", "yes") }
    public func seek(toMs: Int64) {
        guard let core, opened else { return }
        core.seek(toMs: max(0, toMs))
        snapshot.value.positionMs = max(0, toMs)
    }
    public func setSpeed(_ speed: Float) { core?.set("speed", "\(speed)"); snapshot.value.speed = speed }
    public func setMuted(_ muted: Bool) { core?.set("mute", muted ? "yes" : "no"); snapshot.value.isMuted = muted }
    public func selectTrack(_ kind: TrackKind, id: String?) {
        let property = kind == .audio ? "aid" : kind == .subtitle ? "sid" : "vid"
        core?.set(property, id ?? (kind == .subtitle ? "no" : "auto"))
    }
    public func release() {
        core?.shutdown()
        core = nil
    }

    // MARK: The picture

    /// The pixels of the surface that shows the picture: frames are not rendered larger than that.
    public func setSurfaceSize(width: Int, height: Int) { core?.setSurface(width, height) }
    /// The newest picture, or nil before the first one.
    public func frame() -> VideoFrame? { core?.frame() }
}

/// What the event thread knows of the player.
struct MpvState {
    struct Track { var track: MediaTrack; var codec: String }
    var error: String?
    var loaded = false, pause = false, ended = false, starved = false, seeking = false, muted: Bool?
    var time = 0.0, duration = 0.0, cacheTime = 0.0
    var width = 0, height = 0
    var speed: Float = 1
    var tracks: [Track] = []
    var subtitleText = ""
    /// The selected subtitles are words that Compose draws; pictures and styled ones mpv draws into the video.
    var textSubtitles = false
}

private final class Lock: @unchecked Sendable {
    private let s = DispatchSemaphore(value: 1)
    func callAsFunction<T>(_ body: () -> T) -> T { s.wait(); defer { s.signal() }; return body() }
}

private let observed: [(String, mpv_format)] = [
    ("pause", MPV_FORMAT_FLAG), ("eof-reached", MPV_FORMAT_FLAG), ("paused-for-cache", MPV_FORMAT_FLAG), ("seeking", MPV_FORMAT_FLAG),
    ("mute", MPV_FORMAT_FLAG), ("time-pos", MPV_FORMAT_DOUBLE), ("duration", MPV_FORMAT_DOUBLE), ("demuxer-cache-time", MPV_FORMAT_DOUBLE),
    ("speed", MPV_FORMAT_DOUBLE), ("dwidth", MPV_FORMAT_INT64), ("dheight", MPV_FORMAT_INT64), ("sub-text", MPV_FORMAT_STRING),
    ("track-list", MPV_FORMAT_NODE),
]

/// One mpv instance and its two threads. The threads hold it; `shutdown` ends them and then mpv.
final class MpvCore: @unchecked Sendable {
    /// Instances not yet destroyed, for the tests.
    static var alive: Int { countLock { count } }
    private static var count = 0
    private static let countLock = Lock()

    private let handle: OpaquePointer
    private var renderer: OpaquePointer?
    private let lock = Lock()
    private let wake = DispatchSemaphore(value: 0), rendererDone = DispatchSemaphore(value: 0)
    private var quit = false

    // Under `lock`.
    private var state = MpvState(), posted = false
    private var generation: UInt64 = 0, wantedEntry: Int64 = -1, startedEntry: Int64 = -2
    private var subtitles: [SubtitleFile] = []
    private var surface = (width: 0, height: 0), video = (width: 0, height: 0)
    private var latest: VideoFrame?, redraw = false, framePosted = false
    // The main thread's.
    var changed: ((MpvState) -> Void)?
    var drawn: ((Int) -> Void)?

    init?(options: [String: String]) {
        setlocale(LC_NUMERIC, "C")       // libmpv refuses to start otherwise
        guard let h = mpv_create() else { return nil }
        var all = ["vo": "libmpv", "config": "no", "terminal": "no", "ytdl": "no", "load-scripts": "no", "osc": "no",
                   "input-default-bindings": "no", "idle": "yes", "keep-open": "yes", "audio-fallback-to-null": "yes",
                   "tls-verify": "yes", "sub-auto": "no", "audio-file-auto": "no", "sub-visibility": "no"]
        for (k, v) in options { all[k] = v }
        for (k, v) in all { mpv_set_option_string(h, k, v) }
        guard mpv_initialize(h) >= 0 else { mpv_terminate_destroy(h); return nil }
        handle = h
        for (i, p) in observed.enumerated() { mpv_observe_property(h, UInt64(i), p.0, p.1) }

        // Before the first file: the video output is this.
        let api = strdup("sw")!
        defer { free(api) }
        var params = [mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(api)), mpv_render_param()]
        var made: OpaquePointer?
        guard mpv_render_context_create(&made, h, &params) >= 0, let made else { mpv_terminate_destroy(h); return nil }
        renderer = made
        MpvCore.countLock { MpvCore.count += 1 }
        mpv_render_context_set_update_callback(made, { Unmanaged<MpvCore>.fromOpaque($0!).takeUnretainedValue().wake.signal() },
                                               Unmanaged.passUnretained(self).toOpaque())
        DispatchQueue(label: "video.mpv.render").async { self.renderLoop() }
        DispatchQueue(label: "video.mpv.events").async { self.eventLoop() }
    }

    func shutdown() {
        changed = nil; drawn = nil
        lock { quit = true }
        mpv_wakeup(handle)
    }

    // MARK: Commands, none of which waits for mpv

    func command(_ args: [String], reply: UInt64 = 0) {
        var c: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) } + [nil]
        defer { c.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        _ = c.withUnsafeMutableBufferPointer { mpv_command_async(handle, reply, $0.baseAddress) }
    }
    func set(_ name: String, _ value: String) { command(["set", name, value]) }

    func seek(toMs: Int64) {
        lock { state.seeking = true; state.ended = false; state.time = Double(toMs) / 1000 }
        command(["seek", "\(Double(toMs) / 1000)", "absolute+exact"])
    }

    func open(_ source: MediaSource) {
        let g: UInt64 = lock {
            generation += 1; wantedEntry = -1; subtitles = source.subtitles
            let speed = state.speed, muted = state.muted
            state = MpvState(); state.speed = speed; state.muted = muted
            video = (0, 0); latest = nil
            return generation
        }
        func clean(_ s: String) -> String { String(s.unicodeScalars.filter { $0 != "\r" && $0 != "\n" }.map(Character.init)) }
        command(["change-list", "http-header-fields", "clr", ""])
        for (k, v) in source.headers { command(["change-list", "http-header-fields", "append", clean("\(k): \(v)")]) }
        set("start", source.startPositionMs > 0 ? "\(Double(source.startPositionMs) / 1000)" : "none")
        set("force-media-title", source.title)
        set("aid", "auto"); set("sid", "no"); set("vid", "auto")
        set("pause", "no")
        command(["loadfile", path(source.url), "replace"], reply: g)
    }
    /// `asset:` and a name is a file in the `assets` folder beside the program.
    private func path(_ address: String) -> String {
        guard address.hasPrefix("asset:") else { return address }
        var buffer = [CChar](repeating: 0, count: 4096)
        let n = readlink("/proc/self/exe", &buffer, buffer.count - 1)
        let program = n > 0 ? String(decoding: buffer[0..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
        let folder = program.lastIndex(of: "/").map { String(program[..<$0]) } ?? "."
        return "\(folder)/assets/\(address.dropFirst(6))"
    }

    // MARK: Events

    private func eventLoop() {
        while true {
            let event = mpv_wait_event(handle, -1)!.pointee
            if lock({ quit }) { break }
            var touched = false
            switch event.event_id {
            case MPV_EVENT_COMMAND_REPLY:
                guard let data = event.data else { break }
                let result = data.assumingMemoryBound(to: mpv_event_command.self).pointee.result
                if let entry = map(result)["playlist_entry_id"]?.int {
                    lock { if event.reply_userdata == generation { wantedEntry = entry } }
                }
            case MPV_EVENT_START_FILE:
                guard let data = event.data else { break }
                let entry = data.assumingMemoryBound(to: mpv_event_start_file.self).pointee.playlist_entry_id
                lock { startedEntry = entry }
            case MPV_EVENT_FILE_LOADED:
                let add: [SubtitleFile] = lock {
                    guard startedEntry == wantedEntry else { return [] }
                    state.loaded = true; touched = true
                    return subtitles
                }
                for f in add { command(["sub-add", path(f.url), "auto", f.label.isEmpty ? f.language : f.label, f.language]) }
            case MPV_EVENT_END_FILE:
                guard let data = event.data else { break }
                let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                if end.reason == MPV_END_FILE_REASON_ERROR {
                    let message = String(cString: mpv_error_string(end.error))
                    lock { if end.playlist_entry_id == wantedEntry { state.error = "It can't be played: \(message)."; touched = true } }
                }
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let data = event.data, Int(event.reply_userdata) < observed.count else { break }
                touched = property(observed[Int(event.reply_userdata)].0, data.assumingMemoryBound(to: mpv_event_property.self).pointee)
            default: break
            }
            if touched { post() }
        }
        // The renderer goes before mpv, and on neither's thread while it renders.
        wake.signal()
        rendererDone.wait()
        if let renderer { mpv_render_context_set_update_callback(renderer, nil, nil); mpv_render_context_free(renderer) }
        renderer = nil
        mpv_terminate_destroy(handle)
        MpvCore.countLock { MpvCore.count -= 1 }
    }

    /// Takes a change into `state`. Values of a file that is no longer wanted are left out.
    private func property(_ name: String, _ p: mpv_event_property) -> Bool {
        let has = p.format != MPV_FORMAT_NONE && p.data != nil
        let flag = has && p.format == MPV_FORMAT_FLAG ? p.data!.load(as: Int32.self) != 0 : false
        let number = has && p.format == MPV_FORMAT_DOUBLE ? p.data!.load(as: Double.self) : 0
        let integer = has && p.format == MPV_FORMAT_INT64 ? Int(p.data!.load(as: Int64.self)) : 0
        let tracks = name == "track-list" && has ? trackList(p.data!.load(as: mpv_node.self)) : []
        let text = has && p.format == MPV_FORMAT_STRING ? p.data!.load(as: UnsafePointer<CChar>?.self).map { String(cString: $0) } ?? "" : ""
        var visibility: Bool?
        let taken: Bool = lock {
            guard startedEntry == wantedEntry else { return false }
            switch name {
            case "pause": state.pause = flag
            case "eof-reached": state.ended = flag
            case "paused-for-cache": state.starved = flag
            case "seeking": state.seeking = flag
            case "mute": if has { state.muted = flag }
            case "time-pos": if has { state.time = number }
            case "duration": state.duration = number
            case "demuxer-cache-time": state.cacheTime = number
            case "speed": if has { state.speed = Float(number) }
            case "dwidth": state.width = integer; video.width = integer; redraw = true
            case "dheight": state.height = integer; video.height = integer; redraw = true
            case "sub-text": state.subtitleText = text
            case "track-list":
                state.tracks = tracks
                let selected = tracks.first { $0.track.kind == .subtitle && $0.track.isSelected }
                state.textSubtitles = selected.map { ["subrip", "srt", "webvtt", "mov_text", "text"].contains($0.codec) } ?? false
                visibility = selected != nil && !state.textSubtitles
            default: return false
            }
            return true
        }
        if let visibility { set("sub-visibility", visibility ? "yes" : "no") }
        if name == "dwidth" || name == "dheight" { wake.signal() }
        return taken
    }

    private func post() {
        let first: Bool = lock { defer { posted = true }; return !posted }
        guard first else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let s: MpvState = self.lock { self.posted = false; return self.state }
            self.changed?(s)
        }
    }

    private enum Value { case string(String), flag(Bool), int(Int64), other
        var string: String? { if case .string(let s) = self { return s }; return nil }
        var int: Int64? { if case .int(let i) = self { return i }; return nil }
        var flag: Bool { if case .flag(let b) = self { return b }; return false }
    }
    private func map(_ node: mpv_node) -> [String: Value] {
        guard node.format == MPV_FORMAT_NODE_MAP, let list = node.u.list?.pointee else { return [:] }
        var out: [String: Value] = [:]
        for i in 0..<Int(list.num) {
            let v = list.values[i]
            let value: Value = v.format == MPV_FORMAT_STRING ? .string(String(cString: v.u.string)) : v.format == MPV_FORMAT_FLAG ? .flag(v.u.flag != 0)
                : v.format == MPV_FORMAT_INT64 ? .int(v.u.int64) : .other
            out[String(cString: list.keys[i]!)] = value
        }
        return out
    }
    private func trackList(_ node: mpv_node) -> [MpvState.Track] {
        guard node.format == MPV_FORMAT_NODE_ARRAY, let list = node.u.list?.pointee else { return [] }
        return (0..<Int(list.num)).compactMap { i in
            let t = map(list.values[i])
            let kind: TrackKind
            switch t["type"]?.string {
            case "audio": kind = .audio
            case "sub": kind = .subtitle
            default: return nil       // a video's pictures of its cover are tracks too
            }
            let id = t["id"]?.int ?? 0, language = t["lang"]?.string ?? ""
            let label = t["title"]?.string ?? (language.isEmpty ? "Track \(id)" : language)
            return MpvState.Track(track: MediaTrack(id: "\(id)", kind: kind, label: label, language: language, isSelected: t["selected"]?.flag ?? false),
                                  codec: t["codec"]?.string ?? "")
        }
    }

    // MARK: Pictures

    func setSurface(_ width: Int, _ height: Int) {
        let changed: Bool = lock {
            guard surface.width != width || surface.height != height else { return false }
            surface = (width, height); redraw = true
            return true
        }
        if changed { wake.signal() }
    }
    func frame() -> VideoFrame? { lock { latest } }

    private func renderLoop() {
        var serial = 0
        var buffer: UnsafeMutableRawPointer?, capacity = 0
        let format = strdup("rgb0")!
        let size = UnsafeMutablePointer<Int32>.allocate(capacity: 2), stride = UnsafeMutablePointer<Int>.allocate(capacity: 1)
        defer { free(format); free(buffer); size.deallocate(); stride.deallocate(); rendererDone.signal() }
        while true {
            wake.wait()
            if lock({ quit }) { return }
            guard let renderer else { return }
            let due = mpv_render_context_update(renderer) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0
            let (surface, video, again, g): ((width: Int, height: Int), (width: Int, height: Int), Bool, UInt64) = lock {
                defer { redraw = false }
                return (self.surface, self.video, redraw, generation)
            }
            guard due || again else { continue }
            // The video's size, or smaller if the surface is. Before the size is known a token picture keeps mpv going.
            var w = max(video.width, 2), h = max(video.height, 2)
            if surface.width > 0, surface.height > 0, video.width > 0 {
                let scale = min(1, max(Double(surface.width) / Double(w), Double(surface.height) / Double(h)))
                w = max(2, Int(Double(w) * scale)); h = max(2, Int(Double(h) * scale))
            }
            let row = (w * 4 + 63) & ~63
            if row * h > capacity {
                free(buffer); buffer = nil
                capacity = row * h
                posix_memalign(&buffer, 64, capacity)
            }
            guard let buffer else { capacity = 0; continue }
            size[0] = Int32(w); size[1] = Int32(h); stride.pointee = row
            var params = [mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: UnsafeMutableRawPointer(size)),
                          mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(format)),
                          mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: UnsafeMutableRawPointer(stride)),
                          mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: buffer),
                          mpv_render_param()]
            guard mpv_render_context_render(renderer, &params) >= 0 else { continue }
            guard video.width > 0 else { continue }
            let rgba = [UInt8](unsafeUninitializedCapacity: w * h * 4) { out, n in
                for y in 0..<h { memcpy(out.baseAddress! + y * w * 4, buffer + y * row, w * 4) }
                for i in Swift.stride(from: 3, to: w * h * 4, by: 4) { out[i] = 255 }
                n = w * h * 4
            }
            serial += 1
            let first: Bool = lock {
                guard g == generation else { return false }
                latest = VideoFrame(serial: serial, width: w, height: h, rgba: rgba)
                defer { framePosted = true }
                return !framePosted
            }
            guard first else { continue }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let newest: Int? = self.lock { self.framePosted = false; return self.latest?.serial }
                if let newest { self.drawn?(newest) }
            }
        }
    }
}
#endif
