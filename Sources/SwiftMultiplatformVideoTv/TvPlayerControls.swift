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
// Modified for SwiftMultiplatform: the video with controls for a television's remote, in Android TV's Material.
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
import SwiftMultiplatformTvMaterial
import SwiftMultiplatformRuntime
import SwiftMultiplatformVideo

private let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
private let hideAfterMs = 5000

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

/// The picture, its subtitles and the controls for a remote, on black. `subtitle` stands under the title, for an episode's name or the like.
@Composable
public func TvVideoPlayer(engine: any VideoPlayerEngine, title: String, subtitle: String = "", modifier: Modifier = .empty, contentMode: VideoContentMode = .fit,
                          file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    Box(modifier.background(Color(0xFF000000)), file: file, line: line, column: column) {
        VideoSurface(engine: engine, modifier: Modifier.empty.fillMaxSize(), contentMode: contentMode)
        Pictures(engine, contentMode)
        let c = remember(ObjectIdentifier(engine)) { TvControls(engine) }
        Controls(c, title, subtitle, .empty)
        // Over the controls' shade, and above their buttons while those show.
        Captions(c, Modifier.empty.align(.bottomCenter))
    }
}

// Each of these runs alone when the position moves on, not the player around it.
@Composable
private func Pictures(_ engine: any VideoPlayerEngine, _ contentMode: VideoContentMode) {
    SubtitlePictures(engine: engine, contentMode: contentMode, modifier: Modifier.empty.fillMaxSize())
}
@Composable
private func Captions(_ c: TvControls, _ modifier: Modifier) {
    SubtitleOverlay(engine: c.engine, modifier: modifier.padding(EdgeInsets(start: 48, top: 0, end: 48, bottom: c.state.value.isVisible ? 128 : 40)))
}

/// What the controls remember, and what the keys do with it.
final class TvControls {
    let engine: any VideoPlayerEngine
    let state = mutableStateOf(TvControlsState())
    let whole = FocusRequester(), buttons = FocusRequester(), bar = FocusRequester()
    /// The button that opened the panel gets the focus back.
    var opener: FocusRequester?
    var onBar = false, rtl = false
    /// Keys whose press was the player's: letting go of them is too, or it would click the button that got the focus meanwhile.
    private var taken = Set<PlayerKey>()
    /// Where the focus goes once what is to have it is there.
    var next = TvFocus.buttons
    init(_ engine: any VideoPlayerEngine) { self.engine = engine }

    func onKey(_ e: KeyEvent) -> Bool {
        let key = playerKey(e.key)
        if key == .other { return false }
        guard e.type == .keyDown else { return taken.remove(key) != nil }
        let held = e.repeatCount > 0, action = TvKeys.action(key, state: state.value, onBar: onBar, rtl: rtl)
        // Still held after it did its work: not a press for what has the focus now.
        if held, key == .center, taken.contains(key) { return true }
        run(action, held: held)
        if action == .pass { taken.remove(key); return false }
        taken.insert(key)
        return true
    }
    func run(_ action: TvKeyAction, held: Bool) {
        let wasVisible = state.value.isVisible
        // A key held down doesn't start and stop the video over and over.
        if held, action == .togglePlayPause { return }
        switch action {
        case .pass, .show: next = .buttons; state.value = wasVisible || action == .show ? state.value.shown() : state.value
        case .togglePlayPause: next = .buttons; engine.togglePlayPause(); state.value = state.value.shown()
        case .play: next = .buttons; engine.play(); state.value = state.value.shown()
        case .pause: next = .buttons; engine.pause(); state.value = state.value.shown()
        case .settle: settle()
        case .move(let forwards):
            let s = engine.snapshot.value
            guard s.durationMs > 0 else { state.value = state.value.shown(); return }
            next = .bar
            state.value = state.value.moved(forwards: forwards, held: held, positionMs: s.positionMs, durationMs: s.durationMs)
        }
    }
    func settle() {
        guard let target = state.value.target else { return }
        engine.seek(toMs: target)
        state.value = state.value.arrived()
    }
    func open(_ panel: TvPanel, from button: FocusRequester) { opener = button; state.value = state.value.opened(panel) }
    func closePanel() {
        state.value = state.value.closedPanel()
        // The button may have gone with its tracks.
        if opener?.requestFocus() != true { _ = buttons.requestFocus() }
    }
    func pick(_ panel: TvPanel, _ choose: () -> Void) { choose(); closePanel() }
    func focusWhatIsShown() {
        if !state.value.isVisible { _ = whole.requestFocus() } else if state.value.panel == nil { _ = next == .bar ? bar.requestFocus() : buttons.requestFocus() }
    }
}

/// Title above; below the bar and the buttons. They hide while the video plays, and any key brings them back.
/// Left and right move through the video, faster the longer they are held; Back closes the open list, then hides the controls.
@Composable
public func TvPlayerControls(engine: any VideoPlayerEngine, title: String, subtitle: String = "", modifier: Modifier = .empty,
                             file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let c = remember(ObjectIdentifier(engine)) { TvControls(engine) }
    Controls(c, title, subtitle, modifier, file: file, line: line, column: column)
}

@Composable
private func Controls(_ c: TvControls, _ title: String, _ subtitle: String, _ modifier: Modifier, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let engine = c.engine
    // Only these change what is composed here; the position is read where it is drawn.
    let status = remember(ObjectIdentifier(engine)) { derivedStateOf { engine.snapshot.value.state } }
    let s = c.state.value, playback = status.value
    let hides = s.isVisible && s.target == nil && ControlsRules.hides(state: playback, scrubbing: false, menuOpen: s.panel != nil, screenReader: LocalAccessibilityManager.current.isVoiceOverRunning)
    let stopped = playback != .playing && playback != .buffering && playback != .idle
    c.rtl = LocalLayoutDirection.current == .rtl
    LaunchedEffect(hides, s.touches) { _ in
        guard hides else { return }
        try? await Task.sleep(nanoseconds: UInt64(hideAfterMs) * 1_000_000)
        if !Task.isCancelled { c.state.value = c.state.value.hidden() }
    }
    LaunchedEffect(s.target ?? -1, s.touches) { _ in
        guard s.target != nil else { return }
        try? await Task.sleep(nanoseconds: UInt64(TvSeek.settleMs) * 1_000_000)
        if !Task.isCancelled { c.settle() }
    }
    // Stopped from outside (the end, an error): the controls come back.
    LaunchedEffect(stopped) { _ in if stopped && !c.state.value.isVisible { c.next = .buttons; c.state.value = c.state.value.shown() } }
    LaunchedEffect(s.isVisible) { _ in c.focusWhatIsShown() }
    BackHandler(enabled: s.isVisible && s.panel == nil && playback == .playing) { c.state.value = c.state.value.hidden() }
    BackHandler(enabled: s.panel != nil) { c.closePanel() }

    MaterialTheme(colorScheme: darkColorScheme()) {
        Box(modifier.fillMaxSize().onPreviewKeyEvent { c.onKey($0) }.focusRequester(c.whole).focusable()) {
            if playback == .buffering { Buffering(Modifier.empty.align(.center)) }
            if case .failed(let message) = playback {
                Text(message, modifier: Modifier.empty.align(.center).padding(48).semantics { $0.liveRegion = .polite }, color: .white, textAlign: .center)
            }
            AnimatedVisibility(s.isVisible, modifier: Modifier.empty.fillMaxSize(), enter: fadeIn(), exit: fadeOut()) { _ in
                Shown(c, title, subtitle, playback)
            }
            if let panel = s.panel { Panel(c, panel, Modifier.empty.align(.centerEnd)) }
        }
    }
}

@Composable
private func Shown(_ c: TvControls, _ title: String, _ subtitle: String, _ playback: PlaybackState) {
    Box(Modifier.empty.fillMaxSize().background(.verticalGradient([Color(0xB3000000), Color(0x00000000), Color(0x00000000), Color(0xD9000000)]))) {
        Column(Modifier.empty.align(.topStart).padding(horizontal: 48, vertical: 32), spacing: 4) {
            Text(title, color: .white, overflow: .ellipsis, maxLines: 1, style: MaterialThemeValues.typography.headlineMedium)
            if !subtitle.isEmpty { Text(subtitle, color: Color(0xCCFFFFFF), overflow: .ellipsis, maxLines: 1, style: MaterialThemeValues.typography.titleMedium) }
        }
        Column(Modifier.empty.align(.bottomCenter).fillMaxWidth().padding(horizontal: 48, vertical: 32), spacing: 12) {
            Bar(c)
            Buttons(c, playback)
        }
    }
}

@Composable
private func Buttons(_ c: TvControls, _ playback: PlaybackState) {
    let tracks = remember(ObjectIdentifier(c.engine)) { derivedStateOf { c.engine.snapshot.value.tracks } }
    let speed = remember(ObjectIdentifier(c.engine)) { derivedStateOf { c.engine.snapshot.value.speed } }
    let subtitles = remember { FocusRequester() }, audio = remember { FocusRequester() }, pace = remember { FocusRequester() }
    let plays = playback == .playing || playback == .buffering
    Row(Modifier.empty.fillMaxWidth(), horizontalArrangement: .spacedBy(16), verticalAlignment: .center) {
        ControlButton(plays ? PlayerIcons.pause : PlayerIcons.play, plays ? "Pause" : "Play", c.buttons) { c.run(.togglePlayPause, held: false) }
        Time(c)
        Spacer(Modifier.empty.weight(1))
        if tracks.value.contains(where: { $0.kind == .subtitle }) { ControlButton(PlayerIcons.subtitles, "Subtitles", subtitles) { c.open(.subtitles, from: subtitles) } }
        if tracks.value.filter({ $0.kind == .audio }).count > 1 { ControlButton(PlayerIcons.audio, "Audio track", audio) { c.open(.audio, from: audio) } }
        Button(onClick: { c.open(.speed, from: pace) }, modifier: Modifier.empty.focusRequester(pace).semantics { $0.contentDescription = "Playback speed \(speedName(speed.value))" }) {
            Text(speedName(speed.value))
        }
    }
}

@Composable
private func ControlButton(_ icon: ImageVector, _ label: String, _ focus: FocusRequester, _ onClick: @escaping () -> Void) {
    IconButton(onClick: onClick, modifier: Modifier.empty.focusRequester(focus)) {
        Icon(imageVector: icon, contentDescription: label, modifier: Modifier.empty.size(IconButtonDefaults.MediumIconSize))
    }
}

/// The time so far and the length. A live stream has no length.
@Composable
private func Time(_ c: TvControls) {
    let s = c.engine.snapshot.value, at = c.state.value.target ?? s.positionMs, whole = s.durationMs > 0
    Text(whole ? "\(PlaybackTime.text(at)) / \(PlaybackTime.text(s.durationMs))" : PlaybackTime.text(at),
         modifier: Modifier.empty.semantics { $0.contentDescription = whole ? "\(PlaybackTime.spoken(at)) of \(PlaybackTime.spoken(s.durationMs))" : PlaybackTime.spoken(at) },
         color: .white, style: MaterialThemeValues.typography.labelLarge)
}

/// The position, and what is buffered beyond it. Thicker with a round mark while it has the focus.
@Composable
private func Bar(_ c: TvControls) {
    let focused = remember { mutableStateOf(false) }
    let length = remember(ObjectIdentifier(c.engine)) { derivedStateOf { c.engine.snapshot.value.durationMs } }
    let accent = MaterialThemeValues.colorScheme.primary, rtl = c.rtl
    guard length.value > 0 else { return }
    Canvas(Modifier.empty.fillMaxWidth().height(20).focusRequester(c.bar).focusProperties { $0.down = c.buttons }.onFocusChanged { c.onBar = $0.isFocused; focused.value = $0.isFocused }.focusable()
            .semantics { $0.contentDescription = "Position" }) { d in
        let s = c.engine.snapshot.value, on = focused.value, thick: CGFloat = on ? 6 : 4, w = d.size.width, mid = d.size.height / 2
        let at = w * CGFloat(PlaybackTime.fraction(c.state.value.target ?? s.positionMs, s.durationMs))
        for (length, color) in [(w, Color(0x33FFFFFF)), (w * CGFloat(PlaybackTime.fraction(s.bufferedMs, s.durationMs)), Color(0x4DFFFFFF)), (at, accent)] where length > 0 {
            d.drawRoundRect(color, topLeft: CGPoint(x: rtl ? w - length : 0, y: mid - thick / 2), size: CGSize(width: length, height: thick), cornerRadius: thick / 2)
        }
        if on { d.drawCircle(.white, radius: 8, center: CGPoint(x: rtl ? w - at : at, y: mid)) }
    }
}

private func speedName(_ v: Float) -> String { v == v.rounded() ? "\(Int(v))x" : "\(v)x" }

struct TvChoice { let id: String, title: String, isSelected: Bool, choose: () -> Void }

private func choices(_ panel: TvPanel, _ engine: any VideoPlayerEngine, tracks all: [MediaTrack], speed: Float) -> [TvChoice] {
    switch panel {
    case .speed: return speeds.map { v in TvChoice(id: "\(v)", title: speedName(v), isSelected: v == speed) { engine.setSpeed(v) } }
    case .audio: return all.filter { $0.kind == .audio }.map { t in TvChoice(id: t.id, title: t.label, isSelected: t.isSelected) { engine.selectTrack(.audio, id: t.id) } }
    case .subtitles:
        let tracks = all.filter { $0.kind == .subtitle }
        return [TvChoice(id: "", title: "Off", isSelected: !tracks.contains { $0.isSelected }) { engine.selectTrack(.subtitle, id: nil) }]
            + tracks.map { t in TvChoice(id: t.id, title: t.label, isSelected: t.isSelected) { engine.selectTrack(.subtitle, id: t.id) } }
    }
}

/// The list at the end of the screen. The focus starts on what is chosen and stays inside until something is picked or Back is pressed.
@Composable
private func Panel(_ c: TvControls, _ panel: TvPanel, _ modifier: Modifier) {
    let first = remember { FocusRequester() }
    let tracks = remember(ObjectIdentifier(c.engine)) { derivedStateOf { c.engine.snapshot.value.tracks } }
    let speed = remember(ObjectIdentifier(c.engine)) { derivedStateOf { c.engine.snapshot.value.speed } }
    let list = choices(panel, c.engine, tracks: tracks.value, speed: speed.value), selected = list.firstIndex { $0.isSelected } ?? 0
    Surface(modifier.fillMaxHeight().width(320).focusProperties { $0.onExit = { if c.state.value.panel != nil { $0.cancelFocusChange() } } }.focusGroup(), shape: .rectangle,
            colors: SurfaceDefaults.colors(containerColor: MaterialThemeValues.colorScheme.surfaceVariant)) {
        Column(Modifier.empty.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal: 24, vertical: 32), spacing: 8) {
            Text(panel == .subtitles ? "Subtitles" : panel == .audio ? "Audio" : "Speed", modifier: Modifier.empty.padding(horizontal: 16, vertical: 8), style: MaterialThemeValues.typography.titleLarge)
            for (i, item) in list.enumerated() {
                key(item.id) {
                    ListItem(selected: item.isSelected, onClick: { c.pick(panel, item.choose) }, headlineContent: { Text(item.title, maxLines: 1) },
                             modifier: i == selected ? Modifier.empty.focusRequester(first) : .empty, trailingContent: item.isSelected ? { Text("✓") } : nil)
                }
            }
        }
    }
    LaunchedEffect(panel == .subtitles ? 0 : panel == .audio ? 1 : 2) { _ in _ = first.requestFocus() }
}

/// Three quarters of a ring that turns: Android TV's Material has no progress indicator.
@Composable
private func Buffering(_ modifier: Modifier) {
    let turn = rememberInfiniteTransition().animateFloat(initialValue: 0, targetValue: 360, animationSpec: infiniteRepeatable(tween(durationMillis: 900, easing: LinearEasing)))
    Canvas(modifier.size(56).semantics { $0.contentDescription = "Loading" }) { d in
        let line: CGFloat = 4
        d.drawArc(.white, startAngle: CGFloat(turn.value), sweepAngle: 270, useCenter: false, topLeft: CGPoint(x: line / 2, y: line / 2),
                  size: CGSize(width: d.size.width - line, height: d.size.height - line), style: Stroke(width: line, cap: .round))
    }
}
#endif
