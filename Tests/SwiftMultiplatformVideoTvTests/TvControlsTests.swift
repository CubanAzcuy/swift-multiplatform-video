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
// Modified for SwiftMultiplatform: the remote's keys on the TV player's controls.
import XCTest
import SwiftMultiplatformVideo
import SwiftMultiplatformVideoTv

final class TvControlsTests: XCTestCase {
    private let hidden = TvControlsState().hidden(), shown = TvControlsState()

    func testKeysWhileHidden() {
        XCTAssertEqual(TvKeys.action(.center, state: hidden, onBar: false, rtl: false), .togglePlayPause)
        XCTAssertEqual(TvKeys.action(.right, state: hidden, onBar: false, rtl: false), .move(forwards: true))
        XCTAssertEqual(TvKeys.action(.right, state: hidden, onBar: false, rtl: true), .move(forwards: false))
        XCTAssertEqual(TvKeys.action(.up, state: hidden, onBar: false, rtl: false), .show)
        XCTAssertEqual(TvKeys.action(.other, state: hidden, onBar: false, rtl: false), .pass)
    }
    func testKeysWhileShown() {
        XCTAssertEqual(TvKeys.action(.right, state: shown, onBar: false, rtl: false), .pass, "between the buttons the focus moves")
        XCTAssertEqual(TvKeys.action(.right, state: shown, onBar: true, rtl: false), .move(forwards: true))
        XCTAssertEqual(TvKeys.action(.up, state: shown, onBar: true, rtl: false), .pass)
        XCTAssertEqual(TvKeys.action(.center, state: shown, onBar: false, rtl: false), .pass, "the focused button is pressed")
        XCTAssertEqual(TvKeys.action(.center, state: shown, onBar: true, rtl: false), .togglePlayPause)
        let moved = shown.moved(forwards: true, held: false, positionMs: 0, durationMs: 600_000)
        XCTAssertEqual(TvKeys.action(.center, state: moved, onBar: true, rtl: false), .settle)
        XCTAssertEqual(TvKeys.action(.left, state: shown.opened(.speed), onBar: false, rtl: false), .pass, "an open list keeps the arrows")
        XCTAssertEqual(TvKeys.action(.playPause, state: shown.opened(.speed), onBar: false, rtl: false), .togglePlayPause)
    }
    func testMovingAddsUpAndStaysInside() {
        let hour: Int64 = 3_600_000
        var s = hidden.moved(forwards: true, held: false, positionMs: 5000, durationMs: hour)
        XCTAssertTrue(s.isVisible); XCTAssertEqual(s.target, 15_000)
        s = s.moved(forwards: true, held: false, positionMs: 5000, durationMs: hour)
        XCTAssertEqual(s.target, 25_000, "from where the bar is, not from the video")
        for _ in 0..<30 { s = s.moved(forwards: true, held: true, positionMs: 5000, durationMs: hour) }
        XCTAssertEqual(s.steps, 30)
        XCTAssertEqual(s.target, 995_000, "7 steps of 10 seconds, 16 of 30 and 7 of 60: faster the longer it is held")
        s = s.moved(forwards: false, held: false, positionMs: 5000, durationMs: hour)
        XCTAssertEqual(s.steps, 0)
        for _ in 0..<200 { s = s.moved(forwards: false, held: true, positionMs: 5000, durationMs: hour) }
        XCTAssertEqual(s.target, 0)
        XCTAssertNil(s.arrived().target)
    }
    func testShortVideosMoveInSmallerSteps() {
        XCTAssertEqual(TvSeek.stepMs(repeats: 0, durationMs: 16_000), 1333)
        XCTAssertEqual(TvSeek.stepMs(repeats: 0, durationMs: 6000), 1000)
        XCTAssertEqual(TvSeek.stepMs(repeats: 0, durationMs: 0), 10_000, "a live stream has no length")
    }
    func testHidingForgetsTheListAndTheBarsPlace() {
        let s = shown.moved(forwards: true, held: false, positionMs: 0, durationMs: 100_000).opened(.audio).hidden()
        XCTAssertFalse(s.isVisible); XCTAssertNil(s.panel); XCTAssertNil(s.target)
        XCTAssertGreaterThan(s.touches, shown.touches, "every event starts the time to hide again")
    }
}
