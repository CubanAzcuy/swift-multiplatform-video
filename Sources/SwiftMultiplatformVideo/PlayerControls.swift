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
// Modified for SwiftMultiplatform: the controls over the video, in Compose. They hide by themselves while it plays, a tap or a key
// brings them back, and a TV remote works them.
#if canImport(UIKit) || os(Android) || os(Linux)
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
#else
import UIKit
#endif
import SwiftMultiplatform
import SwiftMultiplatformRuntime
#if canImport(UIKit)
import SwiftMultiplatformCupertino
#else
import SwiftMultiplatformMaterial3
#endif

enum PlayerMenu: Int { case none, speed, audio, subtitles }
let playerSpeeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

private func playerKey(_ k: Key) -> PlayerKey {
    switch k {
    case .DirectionCenter, .Enter, .Spacebar: return .center
    case .DirectionLeft: return .left
    case .DirectionRight: return .right
    case .DirectionUp: return .up
    case .DirectionDown: return .down
    default:        // Android's own numbers for the media keys
        switch k.keyCode - 0x10000 { case 85: return .playPause; case 126: return .play; case 127: return .pause; case 90: return .forward; case 89: return .rewind; default: return .other }
    }
}

/// Below this height the middle buttons, a line of subtitles and the bar don't fit with the buttons in the middle.
private let smallPlayerHeight: CGFloat = 300

/// What the buttons show: Material's icons on Android and Linux, SF Symbols on Apple's systems.
enum PlayerSymbol { case play, pause, back10, forward10, fullscreen, fullscreenExit, subtitles, audio, pip }

/// The picture, its subtitles and (with `controls`) the controls, on black.
@Composable
public func VideoPlayer(engine: any VideoPlayerEngine, modifier: Modifier = .empty, contentMode: VideoContentMode = .fit, controls: Bool = true,
                        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    Box(modifier.background(Color(0xFF000000)), file: file, line: line, column: column) {
        VideoSurface(engine: engine, modifier: Modifier.empty.fillMaxSize(), contentMode: contentMode)
        SubtitlePictures(engine: engine, contentMode: contentMode, modifier: Modifier.empty.fillMaxSize())
        // The text stands above the bar and its buttons while they show.
        let bar = remember(file: file, line: line, column: column &+ 1) { mutableStateOf(CGFloat(0)) }
        SubtitleOverlay(engine: engine, modifier: Modifier.empty.align(.bottomCenter).padding(EdgeInsets(left: 16, top: 0, right: 16, bottom: max(28, bar.value))))
        // A picture in picture window has the system's own buttons.
        let small = remember(ObjectIdentifier(engine), file: file, line: line, column: column) { derivedStateOf { engine.snapshot.value.isPictureInPicture } }
        if controls && !small.value { PlayerControls(engine: engine, onBarHeightChange: { bar.value = $0 }) }
    }
}

/// - Parameter onBarHeightChange: how much of the bottom the seek bar and its buttons take, 0 while they are hidden: for subtitles that stand above them.
@Composable
public func PlayerControls(engine: any VideoPlayerEngine, modifier: Modifier = .empty, onBarHeightChange: ((CGFloat) -> Void)? = nil, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let visible = remember(file: file, line: line, column: column) { mutableStateOf(true) }
    let touched = remember(file: file, line: line, column: column &+ 1) { mutableStateOf(0) }
    let scrub = remember(file: file, line: line, column: column &+ 2) { mutableStateOf(Int64(-1)) }
    let menu = remember(file: file, line: line, column: column &+ 3) { mutableStateOf(PlayerMenu.none.rawValue) }
    let byKey = remember(file: file, line: line, column: column &+ 4) { mutableStateOf(false) }
    let whole = remember(file: file, line: line, column: column &+ 5) { FocusRequester() }
    let main = remember(file: file, line: line, column: column &+ 6) { FocusRequester() }
    let inside = remember(file: file, line: line, column: column &+ 7) { mutableStateOf(false) }
    // All but what moves four times a second or more, which the time, the seek bar and the subtitles read by themselves: a tick
    // then composes only those anew.
    let steady = remember(ObjectIdentifier(engine), file: file, line: line, column: column &+ 8) {
        derivedStateOf { var s = engine.snapshot.value; s.positionMs = 0; s.bufferedMs = 0; s.cues = []; return s }
    }
    let s = steady.value
    let height = remember(file: file, line: line, column: column &+ 9) { mutableStateOf(CGFloat(0)) }
    let bar = remember(file: file, line: line, column: column &+ 10) { mutableStateOf(CGFloat(0)) }
    // A track menu that left with its tracks never said it was dismissed.
    let menuOpen = menu.value == PlayerMenu.speed.rawValue || menu.value == PlayerMenu.audio.rawValue && s.tracks(.audio).count > 1
        || menu.value == PlayerMenu.subtitles.rawValue && !s.tracks(.subtitle).isEmpty
    let hides = ControlsRules.hides(state: s.state, scrubbing: scrub.value >= 0, menuOpen: menuOpen, screenReader: LocalAccessibilityManager.current.isVoiceOverRunning)
    LaunchedEffect(hides, touched.value, visible.value, file: file, line: line, column: column) { _ in
        guard hides && visible.value else { return }
        try? await Task.sleep(nanoseconds: UInt64(ControlsRules.hideAfterMs) * 1_000_000)
        if !Task.isCancelled { visible.value = false }
    }
    // Stopped from outside (the end, an error, pulled headphones): the controls come back.
    let stopped = s.state != .playing && s.state != .buffering && s.state != .idle
    LaunchedEffect(stopped, file: file, line: line, column: column &+ 2) { _ in if stopped { visible.value = true } }
    // The remote's keys reach the player while the focus is in it: on the play button when shown by a key, else on the whole.
    // The focus is not taken from elsewhere in the app, a text field for one.
    LaunchedEffect(visible.value, file: file, line: line, column: column &+ 1) { _ in
        if byKey.value && visible.value { _ = main.requestFocus() } else if !visible.value && (byKey.value || inside.value) { _ = whole.requestFocus() }
    }
    BackHandler(enabled: s.isFullScreen, file: file, line: line, column: column) { engine.setFullScreen(false) }
    BackHandler(enabled: visible.value && byKey.value && s.state == .playing, file: file, line: line, column: column &+ 1) { visible.value = false }

    func use() { visible.value = true; touched.value += 1 }
    func key(_ e: KeyEvent) -> Bool {
        let k = playerKey(e.key)
        if k == .other { return false }
        let down = e.type == .keyDown
        if down { byKey.value = true }
        let action = ControlsRules.action(k, controlsVisible: visible.value)
        if down {
            switch action {
            case .pass: use(); return false
            case .show: break
            case .togglePlayPause: engine.togglePlayPause()
            case .play: engine.play()
            case .pause: engine.pause()
            case .skip(let ms): engine.skip(byMs: ms)
            }
            use()
            return true
        }
        return action != .pass
    }

    Box(modifier.fillMaxSize().onSizeChanged { height.value = $0.height }.onPreviewKeyEvent { key($0) }.onFocusChanged { inside.value = $0.hasFocus }.focusRequester(whole).focusable()
            .pointerInput(true) { scope in
                try await scope.detectTapGestures(onTap: { _ in byKey.value = false; if visible.value { visible.value = false } else { use() } })
            }, file: file, line: line, column: column) {
        if s.state == .buffering { PlayerSpinner(Modifier.empty.align(.center)) }
        if case .failed(let message) = s.state {
            Text(message, modifier: Modifier.empty.align(.topCenter).padding(16).semantics { $0.liveRegion = .polite }, color: .white, textAlign: .center)
        }
        if visible.value {
            Box(Modifier.empty.fillMaxSize().background(Color(0x66000000))) {}
            // A small player has them above the bar, with room for a line of subtitles in between; a large one in its middle.
            Row(Modifier.empty.align(.center).padding(EdgeInsets(left: 0, top: 0, right: 0, bottom: height.value < smallPlayerHeight ? bar.value : 0)), horizontalArrangement: .spacedBy(24), verticalAlignment: .center) {
                PlayerButton(.back10, "Back 10 seconds", size: 36) { engine.skip(byMs: -ControlsRules.skipMs); use() }
                PlayerButton(s.isPlayingOrBuffering ? PlayerSymbol.pause : .play, s.isPlayingOrBuffering ? "Pause" : "Play", size: 48,
                        modifier: Modifier.empty.focusRequester(main)) { engine.togglePlayPause(); use() }
                PlayerButton(.forward10, "Forward 10 seconds", size: 36) { engine.skip(byMs: ControlsRules.skipMs); use() }
            }
            DisposableEffect(true) { return { onBarHeightChange?(0) } }
            Column(Modifier.empty.align(.bottomCenter).fillMaxWidth().onSizeChanged { bar.value = $0.height; onBarHeightChange?($0.height) }.padding(horizontal: 8)) {
                PlayerSeekBar(engine: engine, scrub: scrub, use: use)
                Row(Modifier.empty.fillMaxWidth(), verticalAlignment: .center) {
                    PlayerTime(engine: engine, scrub: scrub)
                    Spacer(Modifier.empty.weight(1))
                    if !s.tracks(.subtitle).isEmpty { TrackMenu(engine: engine, kind: .subtitle, tracks: s.tracks(.subtitle), menu: menu, icon: .subtitles, label: "Subtitles", use: use) }
                    if s.tracks(.audio).count > 1 { TrackMenu(engine: engine, kind: .audio, tracks: s.tracks(.audio), menu: menu, icon: .audio, label: "Audio track", use: use) }
                    SpeedMenu(engine: engine, speed: s.speed, menu: menu, use: use)
                    if engine.supportsPictureInPicture { PlayerButton(.pip, "Picture in picture") { engine.enterPictureInPicture() } }
                    PlayerButton(s.isFullScreen ? PlayerSymbol.fullscreenExit : .fullscreen, s.isFullScreen ? "Leave full screen" : "Full screen") {
                        engine.setFullScreen(!s.isFullScreen); use()
                    }
                }
            }
        }
    }
}

/// Where the video is, and how long.
@Composable
private func PlayerTime(engine: any VideoPlayerEngine, scrub: MutableState<Int64>) {
    let s = engine.snapshot.value, at = scrub.value >= 0 ? scrub.value : s.positionMs
    // A live stream has no length to show.
    let total = s.durationMs > 0
    Text(total ? "\(PlaybackTime.text(at)) / \(PlaybackTime.text(s.durationMs))" : PlaybackTime.text(at),
         modifier: Modifier.empty.padding(start: 8).semantics {
             $0.contentDescription = total ? "\(PlaybackTime.spoken(at)) of \(PlaybackTime.spoken(s.durationMs))" : PlaybackTime.spoken(at)
         }, size: 13, color: .white)
}

/// One line of a menu of the controls.
struct PlayerChoice {
    let title: String, isSelected: Bool, choose: () -> Void
}

private func SpeedMenu(engine: any VideoPlayerEngine, speed: Float, menu: MutableState<Int>, use: @escaping () -> Void, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    func name(_ v: Float) -> String { v == v.rounded() ? "\(Int(v))x" : "\(v)x" }
    PlayerMenuButton(symbol: nil, title: name(speed), label: "Playback speed \(name(speed))", own: .speed, menu: menu, use: use,
                     choices: playerSpeeds.map { v in PlayerChoice(title: name(v), isSelected: v == speed) { engine.setSpeed(v) } }, file: file, line: line, column: column)
}

private func TrackMenu(engine: any VideoPlayerEngine, kind: TrackKind, tracks: [MediaTrack], menu: MutableState<Int>, icon: PlayerSymbol, label: String, use: @escaping () -> Void,
                       file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let off = kind == .subtitle ? [PlayerChoice(title: "Off", isSelected: !tracks.contains { $0.isSelected }) { engine.selectTrack(kind, id: nil) }] : []
    PlayerMenuButton(symbol: icon, title: "", label: label, own: kind == .audio ? .audio : .subtitles, menu: menu, use: use,
                     choices: off + tracks.map { t in PlayerChoice(title: t.label, isSelected: t.isSelected) { engine.selectTrack(kind, id: t.id) } }, file: file, line: line, column: column)
}
#endif
