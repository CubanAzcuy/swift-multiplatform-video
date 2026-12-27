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
// Modified for SwiftMultiplatform: what a remote's keys do to the TV player's controls, apart from the drawing.
import SwiftMultiplatformVideo

public enum TvPanel: Equatable, Sendable { case subtitles, audio, speed }

/// Where the focus belongs after a key.
public enum TvFocus: Equatable, Sendable { case stay, buttons, bar }

/// What the controls show. Each function gives the state after one event.
public struct TvControlsState: Equatable, Sendable {
    public var isVisible = true
    public var panel: TvPanel?
    /// Where the bar was moved to, before the video goes there.
    public var target: Int64?
    /// How many times in a row the bar was moved without letting go.
    public var steps = 0
    /// Counts what was pressed, so the time until the controls hide starts again.
    public var touches = 0
    public init() {}

    func copy(isVisible: Bool? = nil, panel: TvPanel?? = nil, target: Int64?? = nil, steps: Int? = nil) -> TvControlsState {
        var s = self
        s.isVisible = isVisible ?? self.isVisible; s.panel = panel ?? self.panel; s.target = target ?? self.target; s.steps = steps ?? self.steps
        s.touches += 1
        return s
    }
    public func shown() -> TvControlsState { copy(isVisible: true) }
    public func hidden() -> TvControlsState { copy(isVisible: false, panel: .some(nil), target: .some(nil), steps: 0) }
    public func opened(_ panel: TvPanel) -> TvControlsState { copy(isVisible: true, panel: .some(panel)) }
    public func closedPanel() -> TvControlsState { copy(panel: .some(nil)) }
    /// The bar moves one step; the video follows once the key is let go for a moment.
    public func moved(forwards: Bool, held: Bool, positionMs: Int64, durationMs: Int64) -> TvControlsState {
        let n = held ? steps + 1 : 0, step = TvSeek.stepMs(repeats: n, durationMs: durationMs)
        return copy(isVisible: true, target: .some(PlaybackTime.clamped((target ?? positionMs) + (forwards ? step : -step), durationMs)), steps: n)
    }
    public func arrived() -> TvControlsState { copy(target: .some(nil), steps: 0) }
}

public enum TvSeek {
    /// How long after the last press the video goes to where the bar is.
    public static let settleMs = 450
    /// Ten seconds; more the longer the key is held, and less in a short video.
    public static func stepMs(repeats: Int, durationMs: Int64) -> Int64 {
        let step: Int64 = repeats < 8 ? 10_000 : repeats < 24 ? 30_000 : 60_000
        return durationMs > 0 ? min(step, max(1000, durationMs / 12)) : step
    }
}

public enum TvKeyAction: Equatable, Sendable {
    /// Not the player's: the focus moves, or the focused button takes it.
    case pass
    case togglePlayPause, play, pause
    /// Shows the controls with the focus on the buttons.
    case show
    case move(forwards: Bool)
    /// The video goes to the bar's place now.
    case settle
}

public enum TvKeys {
    /// `onBar`: the focus is on the bar. Left and right follow the direction the bar fills in.
    public static func action(_ key: PlayerKey, state: TvControlsState, onBar: Bool, rtl: Bool) -> TvKeyAction {
        switch key {
        case .playPause: return .togglePlayPause
        case .play: return .play
        case .pause: return .pause
        case .forward: return .move(forwards: true)
        case .rewind: return .move(forwards: false)
        case .left, .right:
            if state.panel != nil || state.isVisible && !onBar { return .pass }
            return .move(forwards: (key == .right) != rtl)
        case .center:
            if !state.isVisible { return .togglePlayPause }
            if !onBar || state.panel != nil { return .pass }
            return state.target != nil ? .settle : .togglePlayPause
        case .up, .down: return state.isVisible ? .pass : .show
        case .other: return .pass
        }
    }
}
