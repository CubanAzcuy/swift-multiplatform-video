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
// Modified for SwiftMultiplatform: libmpv behind `MpvClient`. Three threads: the app's (the main thread, which only ever sends mpv
// asynchronous commands), one that waits for mpv's events and one that renders frames. None of them waits for another.
#if os(Linux) || os(macOS)
import CMpv
import Dispatch
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
#if os(Linux)
import SwiftMultiplatform
#endif
import SwiftMultiplatformRuntime
import SwiftMultiplatformVideo

public extension MpvPlayerEngine {
    /// Whether libmpv is there to be loaded. Without it a player is `failed` from the start.
    static var isAvailable: Bool { MpvAPI.shared != nil }
    static var unavailable: String { "libmpv is not installed (\(MpvAPI.libraryName))." }

    /// `mpvOptions`: mpv's own options, over the ones set here (`["ao": "null"]`, `["hwdec": "auto-copy"]`).
    convenience init(options: PlayerOptions = PlayerOptions(), mpvOptions: [String: String] = [:]) {
        self.init(options: options, api: MpvAPI.shared, mpvOptions: mpvOptions)
    }
    internal convenience init(options: PlayerOptions, api: MpvAPI?, mpvOptions: [String: String] = [:]) {
        self.init(options: options, client: { link, all in api.flatMap { MpvLibrary(api: $0, link: link, options: all) } }, mpvOptions: mpvOptions)
        if api == nil { snapshot.value.state = .failed(Self.unavailable) }
        // The engine is not kept by its own picture.
        (client as? MpvLibrary)?.drawn = { [weak self] in self?.frames.value = $0 }
    }
}

private final class Lock: @unchecked Sendable {
    private let s = DispatchSemaphore(value: 1)
    func callAsFunction<T>(_ body: () -> T) -> T { s.wait(); defer { s.signal() }; return body() }
}

private let formats: [String: mpv_format] = [
    "pause": MPV_FORMAT_FLAG, "eof-reached": MPV_FORMAT_FLAG, "paused-for-cache": MPV_FORMAT_FLAG, "mute": MPV_FORMAT_FLAG,
    "time-pos": MPV_FORMAT_DOUBLE, "duration": MPV_FORMAT_DOUBLE, "demuxer-cache-time": MPV_FORMAT_DOUBLE, "speed": MPV_FORMAT_DOUBLE,
    "dwidth": MPV_FORMAT_INT64, "dheight": MPV_FORMAT_INT64, "sub-text": MPV_FORMAT_STRING, "track-list": MPV_FORMAT_NODE,
    "demuxer-cache-duration": MPV_FORMAT_DOUBLE, "cache-speed": MPV_FORMAT_INT64, "frame-drop-count": MPV_FORMAT_INT64,
    "decoder-frame-drop-count": MPV_FORMAT_INT64, "video-format": MPV_FORMAT_STRING, "audio-codec-name": MPV_FORMAT_STRING,
    "hwdec-current": MPV_FORMAT_STRING, "estimated-vf-fps": MPV_FORMAT_DOUBLE,
]

/// One mpv instance and its two threads. The threads hold it; `shutdown` ends them and then mpv.
final class MpvLibrary: MpvClient, @unchecked Sendable {
    /// Instances not yet destroyed, for the tests.
    static var alive: Int { countLock { count } }
    private static var count = 0
    private static let countLock = Lock()

    private let api: MpvAPI
    private let handle: OpaquePointer
    private var renderer: OpaquePointer?
    private let link: MpvLink
    private let lock = Lock()
    private let wake = DispatchSemaphore(value: 0), rendererDone = DispatchSemaphore(value: 0)

    // Under `lock`.
    private var quit = false, statsWatched = false, generation: UInt64 = 0
    private var surface = (width: 0, height: 0), video = (width: 0, height: 0)
    private var latest: VideoFrame?, redraw = false, framePosted = false
    // The main thread's.
    var drawn: ((Int) -> Void)?

    init?(api: MpvAPI, link: MpvLink, options: [String: String]) {
        self.api = api
        self.link = link
        setlocale(LC_NUMERIC, "C")       // libmpv refuses to start otherwise
        guard let h = api.create() else { return nil }
        var all = ["vo": "libmpv", "config": "no", "terminal": "no", "ytdl": "no", "load-scripts": "no", "osc": "no",
                   "input-default-bindings": "no", "idle": "yes", "keep-open": "yes", "audio-fallback-to-null": "yes",
                   "tls-verify": "yes", "sub-auto": "no", "audio-file-auto": "no", "sub-visibility": "no"]
        for (k, v) in options { all[k] = v }
        for (k, v) in all { _ = api.setOptionString(h, k, v) }
        guard api.initialize(h) >= 0 else { api.terminateDestroy(h); return nil }
        handle = h

        // Before the first file: the video output is this.
        let software = strdup("sw")!
        defer { free(software) }
        var params = [mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(software)), mpv_render_param()]
        var made: OpaquePointer?
        guard api.renderContextCreate(&made, h, &params) >= 0, let made else { api.terminateDestroy(h); return nil }
        renderer = made
        MpvLibrary.countLock { MpvLibrary.count += 1 }
        observe()
        api.renderContextSetUpdateCallback(made, { Unmanaged<MpvLibrary>.fromOpaque($0!).takeUnretainedValue().wake.signal() },
                                               Unmanaged.passUnretained(self).toOpaque())
        DispatchQueue(label: "video.mpv.render").async { self.renderLoop() }
        DispatchQueue(label: "video.mpv.events").async { self.eventLoop() }
    }

    // MARK: MpvClient

    func shutdown() {
        drawn = nil
        // Inside the lock: the event thread can't see `quit`, and destroy mpv, before the wakeup has returned.
        lock { quit = true; api.wakeup(handle) }
    }
    func command(_ args: [String], reply: UInt64) {
        if args.first == "loadfile" {
            // The picture of the file before is gone.
            lock { generation = reply; video = (0, 0); latest = nil }
        }
        var c: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) } + [nil]
        defer { c.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        _ = c.withUnsafeMutableBufferPointer { api.commandAsync(handle, reply, $0.baseAddress) }
    }
    func observe() {
        for (i, name) in MpvSession.observed.enumerated() { observe(name, number: UInt64(i + 1)) }
        if lock({ statsWatched }) { observeStats() }
    }
    func watchStats(_ on: Bool) {
        lock { statsWatched = on }
        if on { observeStats() } else { for i in MpvStatsReading.properties.indices { _ = api.unobserveProperty(handle, Self.statsNumber + UInt64(i)) } }
    }
    private static let statsNumber: UInt64 = 101
    private func observeStats() {
        for (i, name) in MpvStatsReading.properties.enumerated() { observe(name, number: Self.statsNumber + UInt64(i)) }
    }
    private func observe(_ name: String, number: UInt64) {
        _ = api.unobserveProperty(handle, number)
        _ = api.observeProperty(handle, number, name, formats[name]!)
    }
    /// `asset:` and a name is a file in the app's assets folder, found as the core finds it (ComposeLinux.assets): what a
    /// package's launcher says in COMPOSE_ASSETS, else `assets` where the program was started.
    func file(_ address: String) -> String {
        guard address.hasPrefix("asset:") else { return address }
        #if os(Linux)
        return "\(ComposeLinux.assets)/\(address.dropFirst(6))"
        #else
        return "assets/\(address.dropFirst(6))"      // a Mac is only for tests
        #endif
    }

    // MARK: Events

    private func eventLoop() {
        while true {
            let event = api.waitEvent(handle, -1)!.pointee
            if lock({ quit }) { break }
            switch event.event_id {
            case MPV_EVENT_COMMAND_REPLY:
                // Only `seek` and `loadfile` are sent with a number of their own.
                if event.reply_userdata == MpvSession.seekReply {
                    if event.error < 0 { link.handle(.seekFailed) }
                    break
                }
                guard event.reply_userdata > 0 else { break }
                let failure = event.error < 0 ? String(cString: api.errorString(event.error)!) : nil
                var entry: Int64?
                if failure == nil, let data = event.data {
                    let v = map(data.assumingMemoryBound(to: mpv_event_command.self).pointee.result)["playlist_entry_id"]
                    if let v, v.format == MPV_FORMAT_INT64 { entry = v.u.int64 }
                }
                link.handle(.loadReply(generation: event.reply_userdata, entry: entry, error: failure))
            case MPV_EVENT_START_FILE:
                if let data = event.data { link.handle(.startFile(entry: data.assumingMemoryBound(to: mpv_event_start_file.self).pointee.playlist_entry_id)) }
            case MPV_EVENT_FILE_LOADED: link.handle(.fileLoaded)
            case MPV_EVENT_PLAYBACK_RESTART: link.handle(.restarted)
            case MPV_EVENT_END_FILE:
                guard let data = event.data else { break }
                let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                let failure = end.reason == MPV_END_FILE_REASON_ERROR ? String(cString: api.errorString(end.error)!) : nil
                link.handle(.endFile(entry: end.playlist_entry_id, error: failure))
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let data = event.data else { break }
                let p = data.assumingMemoryBound(to: mpv_event_property.self).pointee
                let name = String(cString: p.name), value = value(p)
                if name == "dwidth" || name == "dheight" {
                    let n: Int = if case .int(let i) = value { i } else { 0 }
                    lock { if name == "dwidth" { video.width = n } else { video.height = n }; redraw = true }
                    wake.signal()
                }
                link.handle(.property(name, value))
            default: break
            }
        }
        // The renderer goes before mpv, and not while it renders.
        wake.signal()
        rendererDone.wait()
        if let renderer { api.renderContextSetUpdateCallback(renderer, nil, nil); api.renderContextFree(renderer) }
        renderer = nil
        api.terminateDestroy(handle)
        MpvLibrary.countLock { MpvLibrary.count -= 1 }
    }

    private func value(_ p: mpv_event_property) -> MpvValue {
        guard let data = p.data else { return .none }
        switch p.format {
        case MPV_FORMAT_FLAG: return .flag(data.load(as: Int32.self) != 0)
        case MPV_FORMAT_DOUBLE: return .number(data.load(as: Double.self))
        case MPV_FORMAT_INT64: return .int(Int(data.load(as: Int64.self)))
        case MPV_FORMAT_STRING: return data.load(as: UnsafePointer<CChar>?.self).map { .string(String(cString: $0)) } ?? .none
        case MPV_FORMAT_NODE: return .tracks(trackList(data.load(as: mpv_node.self)))
        default: return .none
        }
    }
    private func map(_ node: mpv_node) -> [String: mpv_node] {
        guard node.format == MPV_FORMAT_NODE_MAP, let list = node.u.list?.pointee else { return [:] }
        var out: [String: mpv_node] = [:]
        for i in 0..<Int(list.num) { out[String(cString: list.keys[i]!)] = list.values[i] }
        return out
    }
    private func trackList(_ node: mpv_node) -> [MpvTrack] {
        guard node.format == MPV_FORMAT_NODE_ARRAY, let list = node.u.list?.pointee else { return [] }
        return (0..<Int(list.num)).compactMap { i in
            let t = map(list.values[i])
            func string(_ key: String) -> String { t[key].flatMap { $0.format == MPV_FORMAT_STRING ? String(cString: $0.u.string) : nil } ?? "" }
            let kind: TrackKind
            switch string("type") {
            case "audio": kind = .audio
            case "sub": kind = .subtitle
            default: return nil       // a cover picture is a video track too
            }
            let id = t["id"].map { $0.format == MPV_FORMAT_INT64 ? Int($0.u.int64) : 0 } ?? 0
            let selected = t["selected"].map { $0.format == MPV_FORMAT_FLAG && $0.u.flag != 0 } ?? false
            return MpvTrack(kind: kind, id: id, language: string("lang"), title: string("title"), codec: string("codec"), selected: selected)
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
            let due = api.renderContextUpdate(renderer) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0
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
            guard api.renderContextRender(renderer, &params) >= 0 else { continue }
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
