// The parts of the player's controls on Apple's systems: SF Symbols, the system's slider, spinner and menus.
#if canImport(UIKit)
import UIKit
import SwiftMultiplatform
import SwiftMultiplatformRuntime
import SwiftMultiplatformCupertino

private func symbolName(_ s: PlayerSymbol) -> String {
    switch s {
    case .play: return "play.fill"
    case .pause: return "pause.fill"
    case .back10: return "gobackward.10"
    case .forward10: return "goforward.10"
    case .fullscreen: return "arrow.up.left.and.arrow.down.right"
    case .fullscreenExit: return "arrow.down.right.and.arrow.up.left"
    case .subtitles: return "captions.bubble"
    case .audio: return "waveform"
    case .pip: return "pip.enter"
    }
}

private func PlayerGlyph(_ symbol: PlayerSymbol, size: CGFloat) {
    Box(Modifier.empty.size(max(size + 16, 44)), contentAlignment: .center) { Icon(systemName: symbolName(symbol), contentDescription: nil, pointSize: size * 0.8, tint: .white) }
}

func PlayerButton(_ symbol: PlayerSymbol, _ label: String, size: CGFloat = 24, modifier: Modifier = .empty,
                  file: StaticString = #fileID, line: UInt = #line, column: UInt = #column, action: @escaping () -> Void) {
    Button(action: action, modifier: modifier.semantics { $0.contentDescription = label }, style: .plain, file: file, line: line, column: column) { PlayerGlyph(symbol, size: size) }
}

func PlayerSpinner(_ modifier: Modifier, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    ActivityIndicator(modifier, style: .large, color: .white, file: file, line: line, column: column)
}

/// The position and a thumb to drag. The video moves there when the finger lets go.
@Composable
func PlayerSeekBar(engine: any VideoPlayerEngine, scrub: MutableState<Int64>, use: @escaping () -> Void,
                   file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let s = engine.snapshot.value, duration = s.durationMs, at = scrub.value >= 0 ? scrub.value : s.positionMs
    let position = Binding<Double>(get: { Double(PlaybackTime.fraction(at, duration)) }, set: { scrub.value = PlaybackTime.position(Float($0), duration); use() })
    Slider(value: position, modifier: Modifier.empty.fillMaxWidth().padding(horizontal: 8).semantics {
        $0.contentDescription = "Position"; $0.stateDescription = "\(PlaybackTime.spoken(at)) of \(PlaybackTime.spoken(duration))"
    }, tint: .white, enabled: duration > 0, onEditingChanged: { editing in
        if !editing { if scrub.value >= 0 { engine.seek(toMs: scrub.value) }; scrub.value = -1 }
        use()
    }, file: file, line: line, column: column)
}

/// A button with a symbol or a title, and its menu.
func PlayerMenuButton(symbol: PlayerSymbol?, title: String, label: String, own: PlayerMenu, menu: MutableState<Int>, use: @escaping () -> Void, choices: [PlayerChoice],
                      file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let items = choices.map { c in MenuItem(c.title, isChecked: c.isSelected) { c.choose(); use() } }
    Menu(items: items, modifier: Modifier.empty.semantics { $0.contentDescription = label }, file: file, line: line, column: column) {
        if let symbol { PlayerGlyph(symbol, size: 24) }
        else { Box(Modifier.empty.size(48, 44), contentAlignment: .center) { Text(title, color: .white) } }
    }
}
#endif
