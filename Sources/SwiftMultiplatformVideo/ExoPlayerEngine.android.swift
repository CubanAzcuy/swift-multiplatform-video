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
// Modified for SwiftMultiplatform: the Swift half of SwiftPlayer.kt (swift-multiplatform-player/Android), which is Media3's ExoPlayer.
#if os(Android) // Android only
import Dispatch
import SwiftMultiplatformFoundation
import SwiftMultiplatform
import SwiftMultiplatformRuntime

public final class ExoPlayerEngine: VideoPlayerEngine {
    public let snapshot = mutableStateOf(PlaybackSnapshot())
    /// The Kotlin half; nil when the app has no `composeplayer` library.
    let player: JavaObject?
    private let options: PlayerOptions

    public init(context: JavaObject, options: PlayerOptions = PlayerOptions()) {
        self.options = options
        player = JavaObject("dev.swiftmultiplatform.player.SwiftPlayer", .object(context), .bool(options.mediaSession), .bool(options.backgroundPlayback), .bool(options.pictureInPicture),
                            .bool(options.loops), .bool(options.muted))
        snapshot.value.isMuted = options.muted
        guard let player else { snapshot.value.state = .failed("The app doesn't have SwiftMultiplatformPlayer's Android library."); return }
        if options.bufferBytes != nil || options.backBufferMs != nil {
            player.call("setBuffers", .int(Int32(clamping: options.bufferBytes ?? 0)), .int(Int32(clamping: options.backBufferMs ?? 0)))
        }
        if !options.sessionGoesBack { player.call("setSessionGoesBack", .bool(false)) }
        if let l = JavaObject.listener("dev.swiftmultiplatform.player.SwiftPlayer$Listener", { [weak self] method, args in self?.event(method, args); return nil }) {
            player.call("setListener", .object(l))
        }
    }
    deinit { player?.call("release") }

    /// Why the last `open` was refused: Media3 still reports the old item afterwards.
    private var refused: String?
    private var trackDetails = ""
    private var pauseLog = PlaybackPauseLog(), statsWatched = false
    /// The Kotlin half's last `onStats`; an older one never says it.
    private var statsText = ""
    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

    private func stats(_ s: PlaybackSnapshot) -> PlaybackStats { ExoStats.stats(statsText, base: .of(s, pauses: pauseLog.pauses)) }
    public func setStatsWatched(_ on: Bool) {
        guard on != statsWatched else { return }
        statsWatched = on
        statsText = ""
        snapshot.value.stats = on ? stats(snapshot.value) : nil
        player?.call("setStats", .bool(on))
    }
    /// Those of the cue that comes next.
    private var pictures: [SubtitleCue] = []

    private func picture(_ bitmap: JavaObject, _ place: String, _ s: PlaybackSnapshot) -> SubtitleCue? {
        guard let p = SubtitleLayout.media3(place, videoWidth: s.videoWidth, videoHeight: s.videoHeight), let image = bitmap.asImageBitmap() else { return nil }
        // The pixels stay Android's: `subtitleImage` finds the picture by its number.
        return SubtitleCue(bitmap: SubtitleBitmap(id: SubtitleImages.add(image, of: ObjectIdentifier(self)), width: image.width, height: image.height, rgba: [],
                                                  x: p.x, y: p.y, displayWidth: p.width, displayHeight: p.height))
    }

    private func event(_ method: String, _ a: [JavaValue]) {
        var s = snapshot.value
        switch method {
        case "onState" where a.count == 10:
            s.state = refused.map { .failed($0) } ?? Media3State.state(a[0].int ?? 1, playWhenReady: a[1].bool ?? false, error: a[9].string ?? "")
            s.positionMs = Int64(a[2].int ?? 0); s.durationMs = Int64(a[3].int ?? 0); s.bufferedMs = Int64(a[4].int ?? 0)
            s.speed = Float(a[5].double ?? 1); s.videoWidth = a[6].int ?? 0; s.videoHeight = a[7].int ?? 0; s.isFullScreen = a[8].bool ?? false
            pauseLog.follow(s.state, position: Double(s.positionMs) / 1000, ahead: max(0, Double(s.bufferedMs - s.positionMs) / 1000), now: Self.now)
            if statsWatched { s.stats = stats(s) }
        case "onStats": statsText = a.first?.string ?? ""; if statsWatched { s.stats = stats(s) }
        case "onTrackDetails": trackDetails = a.first?.string ?? ""
        case "onTracks": s.tracks = Media3State.tracks(a.first?.string ?? "", details: trackDetails)
        case "onCuePicture" where a.count == 2: if let b = a[0].object, let cue = picture(b, a[1].string ?? "", s) { pictures.append(cue) }
        case "onCue":
            let t = a.first?.string ?? ""
            s.cues = pictures + (t.isEmpty ? [] : [SubtitleCue(t)])
            pictures = []
            SubtitleImages.keep(s.cues, of: ObjectIdentifier(self))
        case "onPictureInPicture": s.isPictureInPicture = a.first?.bool ?? false
        default: return
        }
        if s != snapshot.value { snapshot.value = s }
    }
    public func open(_ source: MediaSource) {
        if source.preferredBackend == .mpv { refused = PlayerBackendPreference.mpvUnavailable; player?.call("pause"); snapshot.value.state = .failed(PlayerBackendPreference.mpvUnavailable); return }
        refused = nil
        pauseLog.opened(now: Self.now); statsText = ""
        let headers = source.headers.map { "\($0.key)\t\($0.value)" }.joined(separator: "\n")
        let subtitles = source.subtitles.map { "\($0.url)\t\($0.mimeType)\t\($0.language)\t\($0.label)" }.joined(separator: "\n")
        // Nothing of the item before shows until Media3 reports.
        if player != nil {
            var fresh = PlaybackSnapshot()
            let old = snapshot.value
            fresh.speed = old.speed; fresh.state = .buffering; fresh.isMuted = old.isMuted; fresh.volume = old.volume
            fresh.isFullScreen = old.isFullScreen; fresh.isPictureInPicture = old.isPictureInPicture
            snapshot.value = fresh
        }
        player?.call("open", .string(source.url), .string(headers), .long(source.startPositionMs), .string(source.title), .string(source.mimeType), .string(subtitles))
    }
    public func play() { player?.call("play") }
    public func pause() { player?.call("pause") }
    public func seek(toMs: Int64) { seek(toMs: toMs, exact: true) }
    public func seek(toMs: Int64, exact: Bool) {
        let toMs = max(toMs, 0)
        pauseLog.sought(now: Self.now)
        player?.call(exact ? "seekTo" : "seekNear", .long(toMs))
        // Shown at once, as the other players do; the next report may be a moment away.
        if player != nil { snapshot.value.positionMs = toMs }
    }
    public func setSpeed(_ speed: Float) { player?.call("setSpeed", .float(speed)) }
    public func setMuted(_ muted: Bool) { player?.call("setMuted", .bool(muted)); snapshot.value.isMuted = muted }
    public func setSessionGoesBack(_ on: Bool) { player?.call("setSessionGoesBack", .bool(on)) }
    public func setVolume(_ volume: Float) { let v = min(max(volume, 0), 1); player?.call("setVolume", .float(v)); snapshot.value.volume = v }
    public func selectTrack(_ kind: TrackKind, id: String?) { player?.call("selectTrack", .int(Int32(kind.rawValue)), id.map { .string($0) } ?? .null) }
    /// Asked once: it is a call over JNI and a query of the package manager, and the controls read it with every composition.
    public private(set) lazy var supportsPictureInPicture: Bool = options.pictureInPicture && player?.call("supportsPictureInPicture").bool == true
    public func enterPictureInPicture() { player?.call("enterPictureInPicture") }
    public func setFullScreen(_ on: Bool) { player?.call("setFullScreen", .bool(on)) }
    public func release() { player?.call("release"); SubtitleImages.keep([], of: ObjectIdentifier(self)) }
}

/// The subtitle pictures on the screen, by the number in their `SubtitleBitmap`. Main thread only.
enum SubtitleImages {
    nonisolated(unsafe) private static var all: [Int: (image: ImageBitmap, owner: ObjectIdentifier)] = [:]
    nonisolated(unsafe) private static var made = 0
    static func add(_ image: ImageBitmap, of owner: ObjectIdentifier) -> Int { made += 1; all[made] = (image, owner); return made }
    static func image(_ id: Int) -> ImageBitmap? { all[id]?.image }
    /// Lets go of the owner's others. What is still drawn holds its picture itself.
    static func keep(_ cues: [SubtitleCue], of owner: ObjectIdentifier) {
        guard !all.isEmpty else { return }
        let shown = Set(cues.compactMap { $0.bitmap?.id })
        all = all.filter { $0.value.owner != owner || shown.contains($0.key) }
    }
}

/// A player that lives as long as the place in the composition that asks for it.
public func rememberVideoPlayer(options: PlayerOptions = PlayerOptions(), file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> any VideoPlayerEngine {
    let context = LocalContext.current
    let engine = remember(AnyHashable(options), file: file, line: line, column: column) { ExoPlayerEngine(context: context, options: options) }
    DisposableEffect(ObjectIdentifier(engine), file: file, line: line, column: column &+ 1) { return { engine.release() } }
    return engine
}

/// Players for the videos of a list, released with the place in the composition that asks for them. For rows that play by themselves:
/// `PlayerOptions(loops: true, muted: true)`.
public func rememberVideoPlayerPool(limit: Int = 6, options: PlayerOptions = PlayerOptions(loops: true, muted: true),
                                    file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> VideoPlayerPool {
    let context = LocalContext.current
    let pool = remember(limit, AnyHashable(options), file: file, line: line, column: column) { VideoPlayerPool(limit: limit) { ExoPlayerEngine(context: context, options: options) } }
    DisposableEffect(ObjectIdentifier(pool), file: file, line: line, column: column &+ 1) { return { pool.release() } }
    return pool
}
#endif
