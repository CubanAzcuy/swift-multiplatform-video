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
// Modified for SwiftMultiplatform: the libmpv engine of Linux (and of Windows later), with the approach of Flutter's media_kit: libmpv's client
// API for the player and its render API for the picture. Written from mpv's client.h and render.h; no code of media_kit's is here.
//
// This half has no libmpv in it: the engine talks to an `MpvClient`, which is `MpvLibrary` where there is libmpv and a fake in tests.
import Dispatch
#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#endif
import SwiftMultiplatformRuntime

/// A decoded picture: `width * height * 4` bytes, red green blue and an unused 255.
public struct VideoFrame: Sendable {
    public let serial: Int
    public let width: Int, height: Int
    public let rgba: [UInt8]
}

/// What the engine asks of mpv. None of it may wait for mpv.
protocol MpvClient: AnyObject {
    func command(_ args: [String], reply: UInt64)
    /// Registers for `MpvSession.observed` again, and for `MpvStatsReading.properties` while those are watched.
    func observe()
    func watchStats(_ on: Bool)
    func file(_ address: String) -> String
    func setSurface(_ width: Int, _ height: Int)
    func frame() -> VideoFrame?
    func shutdown()
}

private final class Lock: @unchecked Sendable {
    private let s = DispatchSemaphore(value: 1)
    func callAsFunction<T>(_ body: () -> T) -> T { s.wait(); defer { s.signal() }; return body() }
}

/// Between mpv's event thread and the main thread: the session under a lock, and one update on its way at a time.
final class MpvLink: @unchecked Sendable {
    private let lock = Lock()
    private var session = MpvSession(), posted = false
    private let post: (@escaping @Sendable () -> Void) -> Void
    weak var client: (any MpvClient)?
    /// The main thread's.
    var changed: ((MpvSession) -> Void)?

    init(post: @escaping (@escaping @Sendable () -> Void) -> Void) { self.post = post }

    var current: MpvSession { lock { session } }

    /// Any thread.
    func handle(_ event: MpvEvent) { perform(lock { session.handle(event) }) }

    func open(_ source: MediaSource) {
        guard let client else { return }
        // The subtitle files' addresses as mpv reads them.
        let files = source.subtitles.map { f in var f = f; f.url = client.file(f.url); return f }
        let generation = lock { session.open(subtitles: files) }
        let commands = MpvSession.openCommands(source, file: client.file)
        for (i, c) in commands.enumerated() { client.command(c, reply: i == commands.count - 1 ? generation : 0) }
    }
    func seek(toMs: Int64, exact: Bool = true) { perform(lock { session.seek(toMs: toMs, exact: exact) }) }

    private func perform(_ actions: [MpvAction]) {
        for action in actions {
            switch action {
            case .command(let c): client?.command(c, reply: c.first == "seek" ? MpvSession.seekReply : 0)
            case .observe: client?.observe()
            case .publish: publish()
            }
        }
    }
    private func publish() {
        let first: Bool = lock { defer { posted = true }; return !posted }
        guard first else { return }
        post { [weak self] in
            guard let self else { return }
            let s: MpvSession = self.lock { self.posted = false; return self.session }
            self.changed?(s)
        }
    }
}

public final class MpvEngine: VideoPlayerEngine {
    public let snapshot = mutableStateOf(PlaybackSnapshot())
    /// Counts the pictures: a surface that reads it is drawn again for each.
    public let frames = mutableStateOf(0)
    private let link: MpvLink
    private(set) var client: (any MpvClient)?
    private var pauseLog = PlaybackPauseLog(), statsWatched = false

    init(options: PlayerOptions, post: @escaping (@escaping @Sendable () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
         client make: (MpvLink, [String: String]) -> (any MpvClient)?, mpvOptions: [String: String] = [:]) {
        link = MpvLink(post: post)
        snapshot.value.isMuted = options.muted
        var all = ["mute": options.muted ? "yes" : "no", "loop-file": options.loops ? "inf" : "no"]
        for (k, v) in mpvOptions { all[k] = v }
        client = make(link, all)
        link.client = client
        guard client != nil else { snapshot.value.state = .failed("libmpv could not be started."); return }
        link.changed = { [weak self] session in
            guard let self, self.client != nil else { return }
            var s = session.apply(to: self.snapshot.value)
            self.pauseLog.follow(s.state, position: Double(s.positionMs) / 1000, ahead: max(0, Double(s.bufferedMs - s.positionMs) / 1000), now: Self.now)
            s.stats = self.statsWatched ? session.reading.stats(base: .of(s, pauses: self.pauseLog.pauses)) : nil
            if s != self.snapshot.value { self.snapshot.value = s }
        }
    }
    deinit { client?.shutdown() }

    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }
    public func setStatsWatched(_ on: Bool) {
        guard on != statsWatched else { return }
        statsWatched = on
        client?.watchStats(on)
        // What is known already shows at once; mpv's own values follow.
        snapshot.value.stats = on ? link.current.reading.stats(base: .of(snapshot.value, pauses: pauseLog.pauses)) : nil
    }

    public func open(_ source: MediaSource) {
        guard client != nil else { return }
        var s = PlaybackSnapshot()
        s.speed = snapshot.value.speed; s.isMuted = snapshot.value.isMuted; s.volume = snapshot.value.volume; s.isFullScreen = snapshot.value.isFullScreen; s.state = .buffering
        snapshot.value = s
        pauseLog.opened(now: Self.now)
        link.open(source)
    }
    public func play() {
        // At the end, play starts again.
        if snapshot.value.state == .ended { link.seek(toMs: 0) }
        set("pause", "no")
    }
    public func pause() { set("pause", "yes") }
    public func seek(toMs: Int64) { seek(toMs: toMs, exact: true) }
    public func seek(toMs: Int64, exact: Bool) {
        guard client != nil, link.current.generation > 0 else { return }
        pauseLog.sought(now: Self.now)
        link.seek(toMs: max(0, toMs), exact: exact)
        snapshot.value.positionMs = max(0, toMs)
    }
    public func setSpeed(_ speed: Float) { set("speed", "\(speed)"); snapshot.value.speed = speed }
    public func setMuted(_ muted: Bool) { set("mute", muted ? "yes" : "no"); snapshot.value.isMuted = muted }
    public func setVolume(_ volume: Float) {
        let v = min(max(volume, 0), 1)
        // mpv's scale is cubic: its 50 sounds an eighth as loud as its 100. The other players' are straight.
        set("volume", "\(cbrt(Double(v)) * 100)"); snapshot.value.volume = v
    }
    public func selectTrack(_ kind: TrackKind, id: String?) {
        set(kind == .audio ? "aid" : kind == .subtitle ? "sid" : "vid", id ?? (kind == .subtitle ? "no" : "auto"))
    }
    public func release() {
        link.changed = nil
        client?.shutdown()
        client = nil
    }
    private func set(_ name: String, _ value: String) { client?.command(["set", name, value], reply: 0) }

    // MARK: The picture

    /// The pixels of the surface that shows the picture: frames are not rendered larger than that.
    public func setSurfaceSize(width: Int, height: Int) { client?.setSurface(width, height) }
    /// The newest picture, or nil before the first one.
    public func frame() -> VideoFrame? { client?.frame() }
}
