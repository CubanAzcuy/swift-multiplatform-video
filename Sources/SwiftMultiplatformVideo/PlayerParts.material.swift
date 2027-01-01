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
// Modified for SwiftMultiplatform: the parts of the player's controls in Material, for Android and Linux.
#if os(Android) || os(Linux)
import SwiftMultiplatformFoundation
import SwiftMultiplatform
import SwiftMultiplatformRuntime
import SwiftMultiplatformMaterial3

func PlayerButton(_ symbol: PlayerSymbol, _ label: String, size: CGFloat = 24, modifier: Modifier = .empty,
                     file: StaticString = #fileID, line: UInt = #line, column: UInt = #column, action: @escaping () -> Void) {
    IconButton(onClick: action, modifier: modifier.size(max(size + 16, 48)), file: file, line: line, column: column) {
        Icon(imageVector: PlayerIcons.of(symbol), contentDescription: label, modifier: Modifier.empty.size(size), tint: .white)
    }
}

/// The position, what is buffered beyond it, and a thumb to drag. The video moves there when the finger lets go.
@Composable
func PlayerSeekBar(engine: any VideoPlayerEngine, scrub: MutableState<Int64>, use: @escaping () -> Void,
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

func PlayerSpinner(_ modifier: Modifier, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    CircularProgressIndicator(modifier: modifier.size(72), color: .white, file: file, line: line, column: column)
}

/// A button with an icon or a title, and its menu. `menu` says which one is open, so the controls stay while one is.
func PlayerMenuButton(symbol: PlayerSymbol?, title: String, label: String, own: PlayerMenu, menu: MutableState<Int>, use: @escaping () -> Void, choices: [PlayerChoice],
                      file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    Box(file: file, line: line, column: column) {
        if let symbol { PlayerButton(symbol, label) { menu.value = own.rawValue; use() } }
        else {
            TextButton(onClick: { menu.value = own.rawValue; use() }, modifier: Modifier.empty.semantics { $0.contentDescription = label }) { Text(title, color: .white) }
        }
        DropdownMenu(expanded: menu.value == own.rawValue, onDismissRequest: { menu.value = 0; use() }) {
            for (i, c) in choices.enumerated() {
                key(i) { DropdownMenuItem(text: { Text(c.isSelected ? "\(c.title)  ✓" : c.title) }, onClick: { c.choose(); menu.value = 0; use() }) }
            }
        }
    }
}
#endif
