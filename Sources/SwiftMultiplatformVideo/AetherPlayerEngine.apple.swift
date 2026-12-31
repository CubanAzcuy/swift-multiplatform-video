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
// Modified for SwiftMultiplatform: the engine of iPhone, iPad and Apple TV, over AetherEngine (LGPL-3.0, used unmodified): MKV and much else
// remuxed for AVPlayer's layer, software decoding where the device has no decoder. The engine handles the audio session,
// interruptions, the lock screen card and its commands; this maps the shared contract onto it.
#if canImport(AetherEngine)
import AetherEngine
import AVKit
import Combine
import MediaPlayer
import SwiftMultiplatformRuntime
import UIKit

// AetherEngine has types of the same names (PlaybackState, SubtitleCue), and its module is shadowed by its class of the same name,
// so theirs are never written here and ours carry this module's name.
public final class AetherPlayerEngine: ApplePlayer {
    public let snapshot = mutableStateOf(PlaybackSnapshot())
    /// The engine underneath, for what the shared contract doesn't have (HDR and Dolby Vision facts, track metadata). Nil after `release`.
    public private(set) var engine: AetherEngine?
    private let options: PlayerOptions
    private var watching: [AnyCancellable] = [], loading: Task<Void, Never>?
    private var speed: Float = 1, wantsPlay = false, pendingSeek: Double?, failure: String?
    private var view: AetherPlayerView?, contentMode = VideoContentMode.fit
    private var picture: PictureInPicture?, pictureSource: ObjectIdentifier?
    private var source: MediaSource?, reselects: (@MainActor (AetherEngine) -> Void)?
    private lazy var goesBack = options.sessionGoesBack
    /// Where the commands that go back are switched off.
    private var refused: MPRemoteCommandCenter?, refusesSoon = false
    private var bitmaps: [Int: SubtitleBitmap] = [:], bitmapsMade = 0
    private var pauseLog = PlaybackPauseLog(), statsWatched = false, statsTick: Timer?
    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// `backgroundPlayback` needs `UIBackgroundModes: [audio]` in the app's Info.plist, and so does picture in picture.
    public init(options: PlayerOptions = PlayerOptions()) {
        self.options = options
        snapshot.value.isMuted = options.muted
        MainActor.assumeIsolated { make() }
    }
    deinit {
        let engine = engine, view = view, loading = loading, refused = refused, statsTick = statsTick
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                statsTick?.invalidate()
                loading?.cancel()
                if let view { engine?.unbind(view: view) }
                engine?.stop()
                refused?.skipBackwardCommand.isEnabled = true; refused?.changePlaybackPositionCommand.isEnabled = true
            }
        }
    }

    @MainActor private func make() {
        let engine: AetherEngine
        do { engine = try AetherEngine() } catch { failure = error.localizedDescription; snapshot.value.state = .failed(error.localizedDescription); return }
        self.engine = engine
        engine.nativeAudioSessionActivationEnabled = !options.muted       // the bare layer, not AVKit's view, shows the picture
        if options.muted { engine.volume = 0 }
        engine.backgroundPlaybackEnabled = options.backgroundPlayback || options.pictureInPicture
        if options.mediaSession || options.backgroundPlayback {
            // These two bring the commands with them.
            engine.ownsAudioNowPlaying = true
            engine.ownsSoftwareNowPlaying = true
            engine.ownsVideoNowPlayingSession = true
            engine.ownsVideoNowPlayingCommands = true
        }
        // Both say "will change", so they are read on the next turn of the main thread.
        watching = [engine.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.changed() },
                    engine.clock.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.changed() }]
    }

    // MARK: State

    private func changed() { MainActor.assumeIsolated { update(); refreshPicture(); refuseGoingBack() } }

    /// The engine takes all of the system's commands, so the ones that go back are switched off after it. It switches them on again
    /// with some of its own changes, a turn of the main thread later: hence twice.
    @MainActor private func refuseGoingBack() {
        guard !goesBack || refused != nil else { return }
        switchBackCommands()
        guard !goesBack, !refusesSoon else { return }
        refusesSoon = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            self?.refusesSoon = false
            self?.switchBackCommands()
        }
    }
    @MainActor private func switchBackCommands() {
        guard options.mediaSession || options.backgroundPlayback else { return }
        // Without a session of its own (its software decoder) the engine answers the app's shared commands.
        let center = engine.map { $0.videoNowPlayingSession?.remoteCommandCenter ?? $0.audioNowPlayingSession?.remoteCommandCenter ?? .shared() }
        if let refused, goesBack || refused !== center {
            refused.skipBackwardCommand.isEnabled = true; refused.changePlaybackPositionCommand.isEnabled = true
            self.refused = nil
        }
        guard !goesBack, let center else { return }
        refused = center
        if center.skipBackwardCommand.isEnabled { center.skipBackwardCommand.isEnabled = false }
        if center.changePlaybackPositionCommand.isEnabled { center.changePlaybackPositionCommand.isEnabled = false }
    }

    private func track(_ info: TrackInfo, _ kind: TrackKind, selected: Int?) -> MediaTrack {
        var t = MediaTrack(id: "\(info.id)", kind: kind, label: info.name, language: info.language ?? "", isSelected: info.id == selected)
        t.codec = info.codec; t.channels = info.channels; t.isDefault = info.isDefault; t.isForced = info.isForced; t.isExternal = info.isExternal
        t.fileID = info.isExternal ? "" : t.id
        return t
    }
    @MainActor private func update() {
        guard let engine else { return }
        var s = snapshot.value
        func ms(_ t: Double) -> Int64 { t.isFinite ? Int64(max(t, 0) * 1000) : 0 }
        if let failure { s.state = .failed(failure) }
        else {
            switch engine.state {
            case .idle: s.state = loading == nil ? .idle : .buffering
            case .loading: s.state = .buffering
            case .playing: s.state = engine.isBuffering ? .buffering : .playing
            case .paused: s.state = .paused
            case .seeking: break
            case .ended:
                if loading == nil && options.loops && wantsPlay { startOver(at: 0) }
                s.state = loading == nil ? .ended : .buffering
            case .error(let message): s.state = .failed(message)
            }
        }
        if engine.state != .idle && engine.state != .loading && !(engine.state == .ended && loading != nil) {
            s.positionMs = ms(engine.seekTarget ?? engine.clock.currentTime)
            // Loaded again to start over, the engine plays before it knows the length; `mount` clears it for another video.
            if ms(engine.duration) > 0 { s.durationMs = ms(engine.duration) }
            s.bufferedMs = ms(engine.clock.bufferedPosition)
        }
        if engine.sourceVideoWidth > 0 { s.videoWidth = Int(engine.sourceVideoWidth); s.videoHeight = Int(engine.sourceVideoHeight) }
        let tracks = engine.audioTracks.map { track($0, .audio, selected: engine.activeAudioTrackIndex) }
            + engine.subtitleTracks.map { track($0, .subtitle, selected: engine.activeSubtitleTrackIndex) }
        if !tracks.isEmpty || loading == nil { s.tracks = tracks }
        s.cues = cues(at: engine.clock.sourceTime)
        s.speed = speed
        s.isPictureInPicture = picture?.controller.isPictureInPictureActive ?? false
        pauseLog.follow(s.state, position: Double(s.positionMs) / 1000, ahead: max(0, Double(s.bufferedMs - s.positionMs) / 1000), now: Self.now)
        s.stats = statsWatched ? stats(s, engine) : nil
        if s != snapshot.value { snapshot.value = s }
    }

    /// The engine samples these once a second whether anyone reads them or not.
    @MainActor private func stats(_ s: PlaybackSnapshot, _ engine: AetherEngine) -> PlaybackStats {
        let telemetry = engine.liveTelemetry
        let audio = engine.audioTracks.first { $0.id == engine.activeAudioTrackIndex }
        let reading = AetherReading(decoderLabel: engine.activeVideoDecoder, videoCodec: engine.sourceVideoCodecName, audioCodec: audio?.codec,
                                    frameRate: engine.sourceVideoFrameRate, sourceBitrate: engine.sourceVideoBitrate,
                                    averageMbps: telemetry?.averageBitrateMbps, throughputMbps: telemetry?.networkThroughputMbps,
                                    droppedFrames: telemetry?.droppedFrameCount)
        return reading.stats(base: .of(s, pauses: pauseLog.pauses))
    }
    /// The engine's own samples arrive beside what `watching` hears, so while someone watches they are read once a second.
    public func setStatsWatched(_ on: Bool) {
        MainActor.assumeIsolated {
            guard on != statsWatched else { return }
            statsWatched = on
            statsTick?.invalidate(); statsTick = nil
            if on { statsTick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.changed() } }
            if on { update() } else { snapshot.value.stats = nil }
        }
    }

    /// The engine keeps the cues around the playhead; these are the ones to show now.
    @MainActor private func cues(at time: Double) -> [SwiftMultiplatformVideo.SubtitleCue] {
        guard let engine, engine.isSubtitleActive else { bitmaps = [:]; return [] }
        var shown: Set<Int> = []
        let now = engine.subtitleCues.filter { $0.startTime <= time && time < $0.endTime }.compactMap { cue -> SwiftMultiplatformVideo.SubtitleCue? in
            if let text = cue.text { return SwiftMultiplatformVideo.SubtitleCue(text) }
            guard case .image(let image) = cue.body else { return nil }
            shown.insert(cue.id)
            if let made = bitmaps[cue.id] { return SwiftMultiplatformVideo.SubtitleCue(bitmap: made) }
            guard let made = bitmap(image) else { return nil }
            bitmaps[cue.id] = made
            return SwiftMultiplatformVideo.SubtitleCue(bitmap: made)
        }
        bitmaps = bitmaps.filter { shown.contains($0.key) }
        return now
    }
    @MainActor private func bitmap(_ image: SubtitleImage) -> SubtitleBitmap? {
        let w = image.cgImage.width, h = image.cgImage.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let c = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(image.cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn, let engine else { return nil }
        let p = image.position
        let r = SubtitleLayout.onVideo(x: p.minX, y: p.minY, width: p.width, height: p.height, canvasWidth: image.canvasSize.width,
                                       canvasHeight: image.canvasSize.height, videoWidth: Int(engine.sourceVideoWidth), videoHeight: Int(engine.sourceVideoHeight))
        bitmapsMade += 1
        return SubtitleBitmap(id: bitmapsMade, width: w, height: h, rgba: rgba, x: r.x, y: r.y, displayWidth: r.width, displayHeight: r.height)
    }

    // MARK: VideoPlayerEngine

    public func open(_ source: MediaSource) { MainActor.assumeIsolated { mount(source) } }

    @MainActor private func mount(_ source: MediaSource) {
        guard let engine else { return }
        self.source = source; reselects = nil
        loading?.cancel(); loading = nil
        pauseLog.opened(now: Self.now)
        failure = nil; pendingSeek = nil; wantsPlay = true; bitmaps = [:]
        var s = PlaybackSnapshot(); s.speed = speed; s.isMuted = snapshot.value.isMuted; s.volume = snapshot.value.volume; s.isFullScreen = snapshot.value.isFullScreen; s.state = .buffering
        @MainActor func fail(_ message: String) { engine.stop(); failure = message; s.state = .failed(message); snapshot.value = s }
        if source.preferredBackend == .mpv { return fail(PlayerBackendPreference.mpvUnavailable) }
        guard let url = mediaURL(source.url) else { return fail("No such address: \(source.url)") }
        var load = LoadOptions()
        load.httpHeaders = source.headers
        load.externalSubtitles = source.subtitles.compactMap { file in
            mediaURL(file.url).map { ExternalSubtitleTrack(url: $0, name: file.label.isEmpty ? nil : file.label, language: file.language.isEmpty ? nil : file.language) }
        }
        if !source.title.isEmpty {
            engine.setNowPlayingInfo([MPMediaItemPropertyTitle: source.title])
            let title = AVMutableMetadataItem()
            title.identifier = .commonIdentifierTitle; title.value = source.title as NSString; title.extendedLanguageTag = "und"
            engine.setExternalMetadata([title])
        } else { engine.setNowPlayingInfo([:]); engine.setExternalMetadata([]) }
        snapshot.value = s
        let start = source.startPositionMs > 0 ? Double(source.startPositionMs) / 1000 : nil
        loading = Task { @MainActor [weak self, load] in
            var message: String?
            do { try await engine.load(url: url, startPosition: start, options: load) }
            catch is CancellationError { return }
            catch { message = error.localizedDescription }
            guard let self, !Task.isCancelled else { return }
            self.loading = nil
            if let message { self.failure = message }
            else {
                self.reselects?(engine); self.reselects = nil
                if self.speed != 1 { engine.setRate(self.speed) }
                if self.wantsPlay { engine.play() } else { engine.pause() }
                if let at = self.pendingSeek { self.pendingSeek = nil; await engine.seek(to: at) }
            }
            self.update()
        }
    }
    public func play() {
        MainActor.assumeIsolated {
            wantsPlay = true
            if engine?.state == .ended && loading == nil { startOver(at: 0) } else { engine?.play() }
            update()
        }
    }
    public func pause() { MainActor.assumeIsolated { wantsPlay = false; engine?.pause(); update() } }

    /// The engine takes its end for final: `play` and `seek` do nothing there, and the source is loaded again to play once more.
    @MainActor private func startOver(at seconds: Double) {
        guard let engine, var again = source else { return }
        again.startPositionMs = Int64(seconds * 1000)
        let before = snapshot.value, wants = wantsPlay
        let audio = engine.activeAudioTrackIndex, subtitle = engine.activeSubtitleTrackIndex
        engine.prepareForItemReplacement()          // the last picture stays till the first one is there
        mount(again)
        wantsPlay = wants
        reselects = { engine in
            if let audio, audio != engine.activeAudioTrackIndex, engine.audioTracks.contains(where: { $0.id == audio }) { engine.selectAudioTrack(index: audio) }
            guard subtitle != engine.activeSubtitleTrackIndex else { return }
            if let subtitle { engine.selectSubtitleTrack(index: subtitle) } else { engine.clearSubtitle() }
        }
        // It is the same video: its size, length and tracks stay on show.
        var s = before
        s.state = .buffering; s.positionMs = again.startPositionMs; s.bufferedMs = 0; s.cues = []
        if failure == nil { snapshot.value = s }
    }
    public func seek(toMs: Int64) { seek(toMs: toMs, exact: true) }
    /// The engine seeks exactly in most cases anyway; only its software decoder for AV1 is quicker without.
    public func seek(toMs: Int64, exact: Bool) {
        MainActor.assumeIsolated {
            guard let engine, failure == nil else { return }
            let toMs = max(toMs, 0), at = Double(toMs) / 1000
            pauseLog.sought(now: Self.now)
            if loading != nil { pendingSeek = at } else if engine.state == .ended { startOver(at: at) } else { Task { @MainActor in await engine.seek(to: at, exact: exact) } }
            snapshot.value.positionMs = toMs
        }
    }
    public func setSpeed(_ speed: Float) {
        MainActor.assumeIsolated {
            self.speed = speed
            if loading == nil { engine?.setRate(speed) }
            update()
        }
    }
    public func setSessionGoesBack(_ on: Bool) {
        MainActor.assumeIsolated { goesBack = on; picture?.controller.requiresLinearPlayback = !on; refuseGoingBack() }
    }
    public func setVolume(_ volume: Float) {
        MainActor.assumeIsolated {
            snapshot.value.volume = min(max(volume, 0), 1)
            if !snapshot.value.isMuted { engine?.volume = snapshot.value.volume }
        }
    }
    public func setMuted(_ muted: Bool) {
        MainActor.assumeIsolated {
            snapshot.value.isMuted = muted
            engine?.volume = muted ? 0 : snapshot.value.volume
            engine?.nativeAudioSessionActivationEnabled = !muted
            if !muted && wantsPlay { try? AVAudioSession.sharedInstance().setActive(true) }
        }
    }
    public func selectTrack(_ kind: TrackKind, id: String?) {
        MainActor.assumeIsolated {
            guard let engine else { return }
            switch kind {
            case .audio:
                if let index = id.flatMap(Int.init) ?? engine.audioTracks.first(where: { $0.isDefault })?.id ?? engine.audioTracks.first?.id {
                    engine.selectAudioTrack(index: index)
                }
            case .subtitle:
                if let index = id.flatMap(Int.init) { engine.selectSubtitleTrack(index: index) } else { engine.clearSubtitle() }
            case .video: break
            }
            update()
        }
    }

    // MARK: Surface and picture in picture

    public var supportsPictureInPicture: Bool { options.pictureInPicture && AVPictureInPictureController.isPictureInPictureSupported() }
    public func enterPictureInPicture() { picture?.controller.startPictureInPicture() }

    /// The engine's view swaps between AVPlayer's layer and its own display layer as the source asks.
    func attach(_ surface: PlayerSurfaceView, contentMode: VideoContentMode) {
        MainActor.assumeIsolated {
            guard let engine else { return }
            let v = surface.subviews.first as? AetherPlayerView ?? { let v = AetherPlayerView(); surface.show(v); return v }()
            if view !== v { view = v; engine.bind(view: v) }
            if self.contentMode != contentMode || engine.videoGravity != contentMode.gravity { self.contentMode = contentMode; engine.videoGravity = contentMode.gravity }
            refreshPicture()
        }
    }
    func detach(_ surface: PlayerSurfaceView) {
        MainActor.assumeIsolated {
            guard let v = surface.subviews.first as? AetherPlayerView else { return }
            engine?.unbind(view: v)
            v.removeFromSuperview()
            if view === v { view = nil; if picture?.controller.isPictureInPictureActive != true { picture = nil; pictureSource = nil } }
        }
    }
    /// The controller belongs to one layer, and the engine has one for each way of playing.
    @MainActor private func refreshPicture() {
        guard let engine, view != nil, supportsPictureInPicture, picture?.controller.isPictureInPictureActive != true else { return }
        let software = engine.softwarePiPSource, native = engine.nativePlayerLayer
        let source = software.map(ObjectIdentifier.init) ?? native.map(ObjectIdentifier.init)
        guard source != pictureSource else { return }
        pictureSource = source
        let controller = software.map { $0.makePictureInPictureController() } ?? native.flatMap { AVPictureInPictureController(playerLayer: $0) }
        controller?.requiresLinearPlayback = !goesBack        // its skip buttons go away, forward too
        picture = PictureInPicture(controller) { [weak self] on in
            MainActor.assumeIsolated { self?.engine?.pictureInPictureActive = on; self?.update() }
        }
    }

    public func release() {
        MainActor.assumeIsolated {
            loading?.cancel(); loading = nil
            watching = []
            picture?.controller.stopPictureInPicture(); picture = nil; pictureSource = nil
            if let view { engine?.unbind(view: view); view.removeFromSuperview() }
            view = nil
            engine?.pictureInPictureActive = false
            engine?.stop()
            engine = nil
            switchBackCommands()
            bitmaps = [:]
        }
    }
}
#endif
