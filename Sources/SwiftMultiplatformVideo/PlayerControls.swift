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
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
import SwiftMultiplatform
import SwiftMultiplatformRuntime

private enum PlayerMenu: Int { case none, speed, audio, subtitles }
private let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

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

/// The picture, its subtitles and (with `controls`) the controls, on black.
public func VideoPlayer(engine: any VideoPlayerEngine, modifier: Modifier = .empty, contentMode: VideoContentMode = .fit, controls: Bool = true,
                        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    Box(modifier.background(Color(0xFF000000)), file: file, line: line, column: column) {
        VideoSurface(engine: engine, modifier: Modifier.empty.fillMaxSize(), contentMode: contentMode)
        SubtitlePictures(engine: engine, contentMode: contentMode, modifier: Modifier.empty.fillMaxSize())
        SubtitleOverlay(engine: engine, modifier: Modifier.empty.align(.bottomCenter).padding(EdgeInsets(left: 16, top: 0, right: 16, bottom: 28)))
        // A picture in picture window has the system's own buttons.
        if controls && !engine.snapshot.value.isPictureInPicture { PlayerControls(engine: engine) }
    }
}

public func SubtitleOverlay(engine: any VideoPlayerEngine, modifier: Modifier = .empty, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let text = engine.snapshot.value.cues.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
    guard !text.isEmpty else { return }
    Text(text, modifier: modifier.background(Color(0xB0000000), shape: .rounded(4)).padding(horizontal: 8, vertical: 2), size: 16, color: .white, textAlign: .center)
}

/// The subtitles that are pictures, where they belong on the video. Lay it over the `VideoSurface`, at its size.
public func SubtitlePictures(engine: any VideoPlayerEngine, contentMode: VideoContentMode = .fit, modifier: Modifier = .empty,
                             file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let s = engine.snapshot.value
    let pictures = s.cues.compactMap(\.bitmap)
    guard !pictures.isEmpty else { return }
    let images = remember(pictures.map(\.id), file: file, line: line, column: column) { pictures.compactMap { b in subtitleImage(b).map { (b, $0) } } }
    Canvas(modifier, file: file, line: line, column: column &+ 1) { scope in
        let v = SubtitleLayout.picture(videoWidth: s.videoWidth, videoHeight: s.videoHeight, width: Double(scope.size.width), height: Double(scope.size.height), mode: contentMode)
        for (b, image) in images {
            scope.drawImage(image, srcOffset: .zero, srcSize: CGSize(width: b.width, height: b.height),
                            dstOffset: CGPoint(x: v.x + b.x * v.width, y: v.y + b.y * v.height),
                            dstSize: CGSize(width: b.displayWidth * v.width, height: b.displayHeight * v.height))
        }
    }
}

public func PlayerControls(engine: any VideoPlayerEngine, modifier: Modifier = .empty, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let visible = remember(file: file, line: line, column: column) { mutableStateOf(true) }
    let touched = remember(file: file, line: line, column: column &+ 1) { mutableStateOf(0) }
    let scrub = remember(file: file, line: line, column: column &+ 2) { mutableStateOf(Int64(-1)) }
    let menu = remember(file: file, line: line, column: column &+ 3) { mutableStateOf(PlayerMenu.none.rawValue) }
    let byKey = remember(file: file, line: line, column: column &+ 4) { mutableStateOf(false) }
    let whole = remember(file: file, line: line, column: column &+ 5) { FocusRequester() }
    let main = remember(file: file, line: line, column: column &+ 6) { FocusRequester() }
    let inside = remember(file: file, line: line, column: column &+ 7) { mutableStateOf(false) }
    let s = engine.snapshot.value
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

    Box(modifier.fillMaxSize().onPreviewKeyEvent { key($0) }.onFocusChanged { inside.value = $0.hasFocus }.focusRequester(whole).focusable()
            .pointerInput(true) { scope in
                try await scope.detectTapGestures(onTap: { _ in byKey.value = false; if visible.value { visible.value = false } else { use() } })
            }, file: file, line: line, column: column) {
        if s.state == .buffering { CircularProgressIndicator(modifier: Modifier.empty.align(.center).size(72), color: .white) }
        if case .failed(let message) = s.state {
            Text(message, modifier: Modifier.empty.align(.topCenter).padding(16).semantics { $0.liveRegion = .polite }, color: .white, textAlign: .center)
        }
        if visible.value {
            Box(Modifier.empty.fillMaxSize().background(Color(0x66000000))) {}
            Row(Modifier.empty.align(.center), horizontalArrangement: .spacedBy(24), verticalAlignment: .center) {
                PlayerButton(PlayerIcons.back10, "Back 10 seconds", size: 36) { engine.skip(byMs: -ControlsRules.skipMs); use() }
                PlayerButton(s.isPlayingOrBuffering ? PlayerIcons.pause : PlayerIcons.play, s.isPlayingOrBuffering ? "Pause" : "Play", size: 48,
                        modifier: Modifier.empty.focusRequester(main)) { engine.togglePlayPause(); use() }
                PlayerButton(PlayerIcons.forward10, "Forward 10 seconds", size: 36) { engine.skip(byMs: ControlsRules.skipMs); use() }
            }
            Column(Modifier.empty.align(.bottomCenter).fillMaxWidth().padding(horizontal: 8)) {
                SeekBar(engine: engine, scrub: scrub, use: use)
                Row(Modifier.empty.fillMaxWidth(), verticalAlignment: .center) {
                    let at = scrub.value >= 0 ? scrub.value : s.positionMs
                    // A live stream has no length to show.
                    let total = s.durationMs > 0
                    Text(total ? "\(PlaybackTime.text(at)) / \(PlaybackTime.text(s.durationMs))" : PlaybackTime.text(at),
                         modifier: Modifier.empty.padding(start: 8).semantics {
                             $0.contentDescription = total ? "\(PlaybackTime.spoken(at)) of \(PlaybackTime.spoken(s.durationMs))" : PlaybackTime.spoken(at)
                         }, size: 13, color: .white)
                    Spacer(Modifier.empty.weight(1))
                    if !s.tracks(.subtitle).isEmpty { TrackMenu(engine: engine, kind: .subtitle, menu: menu, icon: PlayerIcons.subtitles, label: "Subtitles", use: use) }
                    if s.tracks(.audio).count > 1 { TrackMenu(engine: engine, kind: .audio, menu: menu, icon: PlayerIcons.audio, label: "Audio track", use: use) }
                    SpeedMenu(engine: engine, menu: menu, use: use)
                    if engine.supportsPictureInPicture { PlayerButton(PlayerIcons.pip, "Picture in picture") { engine.enterPictureInPicture() } }
                    PlayerButton(s.isFullScreen ? PlayerIcons.fullscreenExit : PlayerIcons.fullscreen, s.isFullScreen ? "Leave full screen" : "Full screen") {
                        engine.setFullScreen(!s.isFullScreen); use()
                    }
                }
            }
        }
    }
}

private func PlayerButton(_ icon: ImageVector, _ label: String, size: CGFloat = 24, modifier: Modifier = .empty,
                     file: StaticString = #fileID, line: UInt = #line, column: UInt = #column, action: @escaping () -> Void) {
    IconButton(onClick: action, modifier: modifier.size(max(size + 16, 48)), file: file, line: line, column: column) {
        Icon(imageVector: icon, contentDescription: label, modifier: Modifier.empty.size(size), tint: .white)
    }
}

/// The position, what is buffered beyond it, and a thumb to drag. The video moves there when the finger lets go.
private func SeekBar(engine: any VideoPlayerEngine, scrub: MutableState<Int64>, use: @escaping () -> Void,
                     file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let s = engine.snapshot.value
    let bar = remember(file: file, line: line, column: column) { SliderState() }
    let at = scrub.value >= 0 ? scrub.value : s.positionMs, duration = s.durationMs, buffered = PlaybackTime.fraction(s.bufferedMs, duration)
    bar.value = PlaybackTime.fraction(at, duration)
    let rtl = LocalLayoutDirection.current == .rtl
    Slider(state: bar, onValueChange: { v in scrub.value = PlaybackTime.position(v, duration); use() },
           modifier: Modifier.empty.fillMaxWidth().semantics { $0.contentDescription = "Position"; $0.stateDescription = "\(PlaybackTime.spoken(at)) of \(PlaybackTime.spoken(duration))" },
           enabled: duration > 0,
           onValueChangeFinished: { if scrub.value >= 0 { engine.seek(toMs: scrub.value) }; scrub.value = -1; use() },
           track: { state in
               Canvas(Modifier.empty.fillMaxWidth().height(4)) { d in
                   func part(_ f: Float, _ color: Color) {
                       let w = d.size.width * CGFloat(f)
                       d.drawRect(color, topLeft: CGPoint(x: rtl ? d.size.width - w : 0, y: 0), size: CGSize(width: w, height: d.size.height))
                   }
                   part(1, Color(0x55FFFFFF)); part(buffered, Color(0xAAFFFFFF)); part(state.coercedValueAsFraction, Color(0xFFFF5252))
               }
           }, file: file, line: line, column: column)
}

private func SpeedMenu(engine: any VideoPlayerEngine, menu: MutableState<Int>, use: @escaping () -> Void, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let speed = engine.snapshot.value.speed
    func name(_ v: Float) -> String { v == v.rounded() ? "\(Int(v))x" : "\(v)x" }
    Box(file: file, line: line, column: column) {
        TextButton(onClick: { menu.value = PlayerMenu.speed.rawValue; use() }, modifier: Modifier.empty.semantics { $0.contentDescription = "Playback speed \(name(speed))" }) {
            Text(name(speed), color: .white)
        }
        DropdownMenu(expanded: menu.value == PlayerMenu.speed.rawValue, onDismissRequest: { menu.value = 0; use() }) {
            for v in speeds {
                key(v) { DropdownMenuItem(text: { Text(v == speed ? "\(name(v))  ✓" : name(v)) }, onClick: { engine.setSpeed(v); menu.value = 0; use() }) }
            }
        }
    }
}

private func TrackMenu(engine: any VideoPlayerEngine, kind: TrackKind, menu: MutableState<Int>, icon: ImageVector, label: String, use: @escaping () -> Void,
                       file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let tracks = engine.snapshot.value.tracks(kind), own = kind == .audio ? PlayerMenu.audio : PlayerMenu.subtitles
    Box(file: file, line: line, column: column) {
        PlayerButton(icon, label) { menu.value = own.rawValue; use() }
        DropdownMenu(expanded: menu.value == own.rawValue, onDismissRequest: { menu.value = 0; use() }) {
            if kind == .subtitle {
                DropdownMenuItem(text: { Text(tracks.contains { $0.isSelected } ? "Off" : "Off  ✓") }, onClick: { engine.selectTrack(kind, id: nil); menu.value = 0; use() })
            }
            for t in tracks {
                key(t.id) { DropdownMenuItem(text: { Text(t.isSelected ? "\(t.label)  ✓" : t.label) }, onClick: { engine.selectTrack(kind, id: t.id); menu.value = 0; use() }) }
            }
        }
    }
}
#endif
