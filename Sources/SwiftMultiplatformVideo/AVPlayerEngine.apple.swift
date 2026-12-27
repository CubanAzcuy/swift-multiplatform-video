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
// Modified for SwiftMultiplatform: the Mac Catalyst engine (AetherEngine has no build for it), AVPlayer with the system's own decoders.
// The lock screen, Control Center, headphones and the Apple TV remote reach it through MPNowPlayingSession. Not here: subtitle files
// of their own (the ones inside HLS and MP4 work), and what AVPlayer can't open (MKV).
#if canImport(UIKit) && (targetEnvironment(macCatalyst) || !canImport(AetherEngine))
import AVFoundation
import AVKit
import MediaPlayer
import SwiftMultiplatform
import SwiftMultiplatformRuntime
import UIKit

/// Not public API: the only way to give `AVURLAsset` headers without a resource loader of one's own.
private let headerFieldsKey = "AVURLAssetHTTPHeaderFieldsKey"

public final class AVPlayerEngine: ApplePlayer {
    public let snapshot = mutableStateOf(PlaybackSnapshot())
    let player = AVPlayer()
    private let options: PlayerOptions
    private var ticker: Any?, speed: Float = 1, ended = false, observers: [NSObjectProtocol] = [], watching: [NSKeyValueObservation] = []
    private var groups: [TrackKind: AVMediaSelectionGroup] = [:]
    private lazy var goesBack = options.sessionGoesBack
    private var session: MPNowPlayingSession?, commands: [(MPRemoteCommand, Any)] = []
    private var picture: PictureInPicture?
    private var resumesAfterInterruption = false, released = false
    /// What was last asked for, by the app or the system's own buttons: at an interruption the system has paused already.
    private var wantsPlay = false
    /// The engines that have the audio session active; the last one gives it back.
    private static var holders = 0
    private var holdsAudio = false

    /// `backgroundPlayback` needs `UIBackgroundModes: [audio]` in the app's Info.plist, and so does picture in picture.
    public init(options: PlayerOptions = PlayerOptions()) {
        self.options = options
        player.isMuted = options.muted; snapshot.value.isMuted = options.muted
        // Without it the system pauses a video whose layer is on screen as soon as the app is left.
        player.audiovisualBackgroundPlaybackPolicy = options.backgroundPlayback ? .continuesIfPossible : .pauses
        ticker = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] _ in self?.update() }
        // The clock stands still while it is paused or loading, so those changes are watched for themselves.
        watching = [player.observe(\.timeControlStatus) { [weak self] _, _ in DispatchQueue.main.async { self?.update() } },
                    player.observe(\.currentItem?.status) { [weak self] _, _ in DispatchQueue.main.async { self?.update() } }]
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] n in
                guard let self, (n.object as? AVPlayerItem) === self.player.currentItem else { return }
                if self.options.loops { self.player.seek(to: .zero); self.player.rate = self.speed; return }
                self.ended = true; self.update()
            },
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in self?.interrupted(n) },
            // Picture in picture's buttons set the rate without coming through `play` and `pause`.
            center.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main) { [weak self] n in
                guard let self, n.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason == .setRateCalled else { return }
                self.wantsPlay = self.player.rate != 0
            },
        ]
        if options.mediaSession || options.backgroundPlayback { makeSession() }
    }
    deinit { release() }

    // MARK: The system's controls

    private func makeSession() {
        let s = MPNowPlayingSession(players: [player])
        s.automaticallyPublishesNowPlayingInfo = true
        let c = s.remoteCommandCenter
        func on(_ command: MPRemoteCommand, _ f: @escaping (AVPlayerEngine, MPRemoteCommandEvent) -> Void) {
            command.isEnabled = true
            commands.append((command, command.addTarget { [weak self] e in
                guard let self, self.player.currentItem != nil else { return .noActionableNowPlayingItem }
                f(self, e); return .success
            }))
        }
        on(c.playCommand) { e, _ in e.play() }
        on(c.pauseCommand) { e, _ in e.pause() }
        on(c.togglePlayPauseCommand) { e, _ in e.togglePlayPause() }
        c.skipForwardCommand.preferredIntervals = [10]; c.skipBackwardCommand.preferredIntervals = [10]
        on(c.skipForwardCommand) { e, _ in e.skip(byMs: 10_000) }
        on(c.skipBackwardCommand) { e, _ in if e.goesBack { e.skip(byMs: -10_000) } }
        c.skipBackwardCommand.isEnabled = goesBack
        on(c.changePlaybackPositionCommand) { e, event in
            guard let p = event as? MPChangePlaybackPositionCommandEvent else { return }
            let to = Int64(p.positionTime * 1000)
            if e.goesBack || to >= e.snapshot.value.positionMs { e.seek(toMs: to) }
        }
        session = s
    }
    private func activateAudio() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .moviePlayback)
        try? s.setActive(true)
        if !holdsAudio { holdsAudio = true; Self.holders += 1 }
        session?.becomeActiveIfPossible { _ in }
    }
    /// A call or an alarm: the system pauses the player; it goes on afterwards if the system says so.
    private func interrupted(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began { resumesAfterInterruption = wantsPlay && !ended; return }
        let options = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        if resumesAfterInterruption && options.contains(.shouldResume) { play() }
        resumesAfterInterruption = false
    }

    // MARK: State

    /// Why the last `open` was refused: kept, or the next tick would write over it.
    private var failure: String?

    private func update() {
        guard !released else { return }
        var s = snapshot.value
        func ms(_ t: CMTime) -> Int64 { t.isNumeric ? Int64(t.seconds * 1000) : 0 }
        if let item = player.currentItem {
            if item.status == .failed { s.state = .failed(item.error?.localizedDescription ?? "It can't be played.") }
            else if ended { s.state = .ended }
            else if player.timeControlStatus == .waitingToPlayAtSpecifiedRate { s.state = .buffering }
            else { s.state = player.timeControlStatus == .playing ? .playing : .paused }
            s.positionMs = ms(player.currentTime()); s.durationMs = ms(item.duration)
            s.bufferedMs = item.loadedTimeRanges.map { ms($0.timeRangeValue.end) }.max() ?? 0
            s.videoWidth = Int(item.presentationSize.width); s.videoHeight = Int(item.presentationSize.height)
            s.tracks = tracks(item)
        } else { s.state = failure.map { .failed($0) } ?? .idle; s.tracks = [] }
        s.speed = speed
        s.isPictureInPicture = picture?.controller.isPictureInPictureActive ?? false
        if s != snapshot.value { snapshot.value = s }
    }
    private func tracks(_ item: AVPlayerItem) -> [MediaTrack] {
        [TrackKind.audio, .subtitle].flatMap { kind -> [MediaTrack] in
            guard let group = groups[kind] else { return [] }
            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
            return group.options.enumerated().map { i, o in
                MediaTrack(id: "\(i)", kind: kind, label: o.displayName, language: o.extendedLanguageTag ?? "", isSelected: o == selected)
            }
        }
    }
    private func loadTracks(_ item: AVPlayerItem) {
        Task { @MainActor [weak self] in
            for (kind, what) in [(TrackKind.audio, AVMediaCharacteristic.audible), (.subtitle, .legible)] {
                guard let group = try? await item.asset.loadMediaSelectionGroup(for: what) else { continue }
                guard let self, self.player.currentItem === item else { return }
                self.groups[kind] = group
            }
            self?.update()
        }
    }

    // MARK: VideoPlayerEngine

    public func open(_ source: MediaSource) {
        failure = nil
        if source.preferredBackend == .mpv { failure = PlayerBackendPreference.mpvUnavailable; player.replaceCurrentItem(with: nil); update(); return }
        guard let url = mediaURL(source.url) else { failure = "No such address: \(source.url)"; player.replaceCurrentItem(with: nil); update(); return }
        ended = false; groups = [:]
        let asset = AVURLAsset(url: url, options: source.headers.isEmpty ? nil : [headerFieldsKey: source.headers])
        let item = AVPlayerItem(asset: asset)
        if !source.title.isEmpty {
            let title = AVMutableMetadataItem()
            title.identifier = .commonIdentifierTitle; title.value = source.title as NSString; title.extendedLanguageTag = "und"
            item.externalMetadata = [title]
            item.nowPlayingInfo = [MPMediaItemPropertyTitle: source.title]
        }
        player.replaceCurrentItem(with: item)
        // Nothing of the item before shows: a pooled row would take its picture for this one's.
        var fresh = PlaybackSnapshot()
        fresh.speed = speed; fresh.state = .buffering; fresh.isMuted = snapshot.value.isMuted; fresh.volume = snapshot.value.volume
        fresh.isFullScreen = snapshot.value.isFullScreen; fresh.isPictureInPicture = snapshot.value.isPictureInPicture
        snapshot.value = fresh
        loadTracks(item)
        if source.startPositionMs > 0 { seek(toMs: source.startPositionMs) }
        play()
    }
    public func play() {
        if !player.isMuted { activateAudio() }
        if ended { ended = false; player.seek(to: .zero) }
        wantsPlay = true; player.rate = speed; update()
    }
    public func pause() { wantsPlay = false; player.pause(); update() }
    public func seek(toMs: Int64) { seek(toMs: toMs, exact: true) }
    public func seek(toMs: Int64, exact: Bool) {
        ended = false
        player.seek(to: CMTime(value: toMs, timescale: 1000), toleranceBefore: exact ? .zero : .positiveInfinity, toleranceAfter: exact ? .zero : .positiveInfinity)
        snapshot.value.positionMs = toMs
    }
    public func setSpeed(_ speed: Float) {
        self.speed = speed; player.defaultRate = speed       // the system's own play button uses it
        if player.rate != 0 { player.rate = speed }
        update()
    }
    public func setMuted(_ muted: Bool) {
        player.isMuted = muted; snapshot.value.isMuted = muted
        if !muted, player.rate != 0 { activateAudio() }
    }
    public func setSessionGoesBack(_ on: Bool) {
        goesBack = on
        session?.remoteCommandCenter.skipBackwardCommand.isEnabled = on
        picture?.controller.requiresLinearPlayback = !on
    }
    public func setVolume(_ volume: Float) { player.volume = min(max(volume, 0), 1); snapshot.value.volume = player.volume }
    public func selectTrack(_ kind: TrackKind, id: String?) {
        guard let item = player.currentItem, let group = groups[kind] else { return }
        if let id, let i = Int(id), group.options.indices.contains(i) { item.select(group.options[i], in: group) }
        else if kind == .subtitle { item.select(nil, in: group) }
        else { item.selectMediaOptionAutomatically(in: group) }
        update()
    }
    public var supportsPictureInPicture: Bool { options.pictureInPicture && AVPictureInPictureController.isPictureInPictureSupported() }
    public func enterPictureInPicture() { picture?.controller.startPictureInPicture() }
    /// The view that shows the picture; the system takes its layer for picture in picture.
    func attach(_ surface: PlayerSurfaceView, contentMode: VideoContentMode) {
        let view = surface.subviews.first as? PlayerLayerView ?? { let v = PlayerLayerView(); surface.show(v); return v }()
        guard let layer = view.layer as? AVPlayerLayer else { return }
        layer.videoGravity = contentMode.gravity
        if layer.player !== player { layer.player = player }
        guard supportsPictureInPicture, picture?.controller.playerLayer !== layer else { return }
        let controller = AVPictureInPictureController(playerLayer: layer)
        controller?.requiresLinearPlayback = !goesBack        // its skip buttons go away, forward too
        picture = PictureInPicture(controller) { [weak self] _ in self?.update() }
    }
    func detach(_ surface: PlayerSurfaceView) {
        guard let layer = surface.subviews.first?.layer as? AVPlayerLayer else { return }
        if picture?.controller.playerLayer === layer, picture?.controller.isPictureInPictureActive != true { picture = nil }
        layer.player = nil
        surface.subviews.first?.removeFromSuperview()
    }
    public func release() {
        guard !released else { return }
        released = true
        picture?.controller.stopPictureInPicture(); picture = nil
        for (command, target) in commands { command.removeTarget(target) }
        commands = []; session = nil
        watching = []
        if let ticker { player.removeTimeObserver(ticker) }; ticker = nil
        observers.forEach(NotificationCenter.default.removeObserver); observers = []
        player.pause(); player.replaceCurrentItem(with: nil)
        if holdsAudio {
            holdsAudio = false; Self.holders -= 1
            // Other apps' music comes back.
            if Self.holders == 0 { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        }
    }
}

private final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
}
#endif
