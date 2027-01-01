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
// Modified for SwiftMultiplatform: the mapping of the players' states, seeking and the controls, with a fake player.
import XCTest
import SwiftMultiplatform
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatformVideo
#if os(Linux)
import Foundation
@testable import SwiftMultiplatform
#endif

final class FakePlayer: VideoPlayerEngine {
    let snapshot = mutableStateOf(PlaybackSnapshot())
    var calls: [String] = []
    var opened: MediaSource?
    func open(_ source: MediaSource) { opened = source; calls.append("open \(source.url)") }
    func play() { calls.append("play"); snapshot.value.state = .playing }
    func pause() { calls.append("pause"); snapshot.value.state = .paused }
    func seek(toMs: Int64) { calls.append("seek \(toMs)"); snapshot.value.positionMs = toMs }
    func setSpeed(_ speed: Float) { snapshot.value.speed = speed }
    func setMuted(_ muted: Bool) { snapshot.value.isMuted = muted }
    func selectTrack(_ kind: TrackKind, id: String?) { calls.append("track \(kind) \(id ?? "off")") }
    func release() { calls.append("release") }
}

final class PlayerTests: XCTestCase {
    func testMedia3States() {
        XCTAssertEqual(Media3State.state(1, playWhenReady: true, error: ""), .idle)
        XCTAssertEqual(Media3State.state(2, playWhenReady: true, error: ""), .buffering)
        XCTAssertEqual(Media3State.state(2, playWhenReady: false, error: ""), .paused)
        XCTAssertEqual(Media3State.state(3, playWhenReady: true, error: ""), .playing)
        XCTAssertEqual(Media3State.state(3, playWhenReady: false, error: ""), .paused)
        XCTAssertEqual(Media3State.state(4, playWhenReady: true, error: ""), .ended)
        XCTAssertEqual(Media3State.state(1, playWhenReady: true, error: "ERROR_CODE_IO_BAD_HTTP_STATUS"), .failed("ERROR_CODE_IO_BAD_HTTP_STATUS"))
    }
    func testTracks() {
        let t = Media3State.tracks("0\t0:0\t\t1\t240p\n1\t1:0\ten\t1\tEnglish\n2\t2:0\tes\t0\t\nbad line")
        XCTAssertEqual(t.map(\.kind), [.video, .audio, .subtitle])
        XCTAssertEqual(t[1], MediaTrack(id: "1:0", kind: .audio, label: "English", language: "en", isSelected: true))
        XCTAssertEqual(t[2].label, "")
        var s = PlaybackSnapshot(); s.tracks = t
        XCTAssertEqual(s.tracks(.audio).count, 1)
        XCTAssertEqual(Media3State.tracks(""), [])
        let same = SubtitleLayout.media3("0.25\t0.8\t0.5\t0.1\t1920.0\t1080.0", videoWidth: 1280, videoHeight: 720)
        XCTAssertEqual(same.map { [$0.x, $0.y, $0.width, $0.height] } ?? [], [0.25, 0.8, 0.5, 0.1])
        // A film cut to 1920x800: what stood at 0.9 of the disc's picture stands in the bar below.
        let wide = SubtitleLayout.media3("0.25\t0.9\t0.5\t0.05\t1920.0\t1080.0", videoWidth: 1920, videoHeight: 800)
        XCTAssertEqual(wide?.y ?? 0, (0.9 * 1080 - 140) / 800, accuracy: 0.0001); XCTAssertEqual(wide?.height ?? 0, 54.0 / 800, accuracy: 0.0001)
        XCTAssertNil(SubtitleLayout.media3("0.25\tNaN\t0.5", videoWidth: 1, videoHeight: 1))
        let known = Media3State.tracks("1\t1:0\ten\t1\tEnglish\n2\t2:0\tes\t0\tSpanish\n2\t3:0\t\t0\tTrack 3",
                                       details: "0:0\tvideo/avc\tavc1\t0\t1\t1\t0\n1:0\taudio/eac3-joc\t\t6\t1\t2\t0\n2:0\tapplication/x-subrip\t\t0\t2\t\t1")
        XCTAssertEqual(known.map(\.codec), ["eac3", "subrip", ""]); XCTAssertEqual(known.map(\.channels), [6, 0, 0])
        XCTAssertEqual(known.map(\.isDefault), [true, false, false]); XCTAssertEqual(known.map(\.isForced), [false, true, false])
        XCTAssertEqual(known.map(\.fileID), ["2", "", ""]); XCTAssertEqual(known.map(\.isExternal), [false, true, false])
    }
    func testPictureCuesAndBackends() {
        XCTAssertEqual(MediaSource("a").preferredBackend, .auto)
        XCTAssertNotEqual(MediaSource("a", preferredBackend: .mpv), MediaSource("a"))
        let box = SubtitleBitmap(id: 1, width: 1, height: 1, rgba: [255, 0, 0, 255], x: 0.4, y: 0.8, displayWidth: 0.2, displayHeight: 0.1)
        XCTAssertEqual(SubtitleCue(bitmap: box).text, "")
        XCTAssertNil(SubtitleCue("words").bitmap)
        XCTAssertNotEqual(SubtitleCue(bitmap: box), SubtitleCue(""))
    }

    func testSubtitlePlaces() {
        let fit = SubtitleLayout.picture(videoWidth: 1920, videoHeight: 1080, width: 400, height: 800, mode: .fit)
        XCTAssertEqual(fit.y, (800 - 225) / 2); XCTAssertEqual(fit.width, 400); XCTAssertEqual(fit.height, 225)
        let fill = SubtitleLayout.picture(videoWidth: 1920, videoHeight: 1080, width: 400, height: 800, mode: .fill)
        XCTAssertEqual(fill.height, 800); XCTAssertLessThan(fill.x, 0)
        // A 16:9 canvas on a film cut to 1920x800 reaches into the bars.
        let low = SubtitleLayout.onVideo(x: 0.25, y: 0.9, width: 0.5, height: 0.1, canvasWidth: 1920, canvasHeight: 1080, videoWidth: 1920, videoHeight: 800)
        XCTAssertEqual(low.x, 0.25); XCTAssertGreaterThan(low.y + low.height, 1)
        let same = SubtitleLayout.onVideo(x: 0.25, y: 0.9, width: 0.5, height: 0.1, canvasWidth: 0, canvasHeight: 0, videoWidth: 1920, videoHeight: 800)
        XCTAssertEqual(same.y, 0.9)
    }

    func testTimes() {
        XCTAssertEqual(PlaybackTime.text(0), "0:00")
        XCTAssertEqual(PlaybackTime.text(65_999), "1:05")
        XCTAssertEqual(PlaybackTime.text(3_725_000), "1:02:05")
        XCTAssertEqual(PlaybackTime.text(-5), "0:00")
        XCTAssertEqual(PlaybackTime.spoken(0), "0 seconds")
        XCTAssertEqual(PlaybackTime.spoken(61_000), "1 minute 1 second")
        XCTAssertEqual(PlaybackTime.spoken(7_200_000), "2 hours")
        XCTAssertEqual(PlaybackTime.fraction(5_000, 10_000), 0.5)
        XCTAssertEqual(PlaybackTime.fraction(5_000, 0), 0)
        XCTAssertEqual(PlaybackTime.position(0.25, 10_000), 2_500)
        XCTAssertEqual(PlaybackTime.position(2, 10_000), 10_000)
    }
    func testSkipAndToggle() {
        let p = FakePlayer()
        p.snapshot.value.durationMs = 16_000; p.snapshot.value.positionMs = 12_000
        p.skip(byMs: 10_000); p.skip(byMs: -60_000)
        p.togglePlayPause(); p.togglePlayPause()
        p.snapshot.value.state = .buffering; p.togglePlayPause()
        XCTAssertEqual(p.calls, ["seek 16000", "seek 0", "play", "pause", "pause"])
        // A live stream has no end to stop at.
        p.snapshot.value.durationMs = 0; p.snapshot.value.positionMs = 50_000; p.skip(byMs: 10_000)
        XCTAssertEqual(p.calls.last, "seek 60000")
        p.setFullScreen(true)
        XCTAssertTrue(p.snapshot.value.isFullScreen)
    }
    func testSwitchingOpensWhereTheVideoIs() {
        let p = FakePlayer()
        p.snapshot.value.positionMs = 12_000
        p.switchTo(MediaSource("made-up.mp4", startPositionMs: 500))
        XCTAssertEqual(p.calls, ["open made-up.mp4"])
        XCTAssertEqual(p.opened?.startPositionMs, 12_000)
    }
    func testControlsRules() {
        XCTAssertTrue(ControlsRules.hides(state: .playing, scrubbing: false, menuOpen: false, screenReader: false))
        for s in [PlaybackState.idle, .paused, .buffering, .ended, .failed("x")] { XCTAssertFalse(ControlsRules.hides(state: s, scrubbing: false, menuOpen: false, screenReader: false)) }
        XCTAssertFalse(ControlsRules.hides(state: .playing, scrubbing: true, menuOpen: false, screenReader: false))
        XCTAssertFalse(ControlsRules.hides(state: .playing, scrubbing: false, menuOpen: true, screenReader: false))
        XCTAssertFalse(ControlsRules.hides(state: .playing, scrubbing: false, menuOpen: false, screenReader: true))
        XCTAssertEqual(ControlsRules.action(.left, controlsVisible: false), .skip(-10_000))
        XCTAssertEqual(ControlsRules.action(.left, controlsVisible: true), .pass)
        XCTAssertEqual(ControlsRules.action(.center, controlsVisible: false), .togglePlayPause)
        XCTAssertEqual(ControlsRules.action(.center, controlsVisible: true), .pass)
        XCTAssertEqual(ControlsRules.action(.up, controlsVisible: false), .show)
        XCTAssertEqual(ControlsRules.action(.playPause, controlsVisible: true), .togglePlayPause)
        XCTAssertEqual(ControlsRules.action(.rewind, controlsVisible: true), .skip(-10_000))
    }
    #if os(Linux)
    /// The controls compose, hide while it plays and come back.
    func testControlsOnAPlayer() {
        MainActor.assumeIsolated {
            let p = FakePlayer()
            p.snapshot.value.state = .paused; p.snapshot.value.durationMs = 16_000
            p.snapshot.value.tracks = Media3State.tracks("1\t1:0\ten\t1\tEnglish\n1\t1:1\tfr\t0\tFrench\n2\t2:0\tes\t0\tSpanish")
            p.snapshot.value.cues = [SubtitleCue("A caption")]
            let h = HeadlessHost(density: 1) { VideoPlayer(engine: p, modifier: Modifier.empty.size(360, 240)) }
            h.frame(); h.frame()
            let time = "\(PlaybackTime.text(p.snapshot.value.positionMs)) / \(PlaybackTime.text(16_000))"
            XCTAssertTrue(h.shows(time), "paused: the controls are there\n" + h.dump()); XCTAssertTrue(h.shows("A caption"))
            p.snapshot.value.state = .playing; h.frame()
            XCTAssertTrue(h.shows(time), "it only just began to play")
            // The wait is one of real time.
            let end = Date().addingTimeInterval(Double(ControlsRules.hideAfterMs) / 1000 + 5)
            while h.shows(time), Date() < end { h.frame(); usleep(20_000) }
            XCTAssertFalse(h.shows(time), "hidden while it plays"); XCTAssertTrue(h.shows("A caption"), "the words stay")
            h.tap(20, 20)
            XCTAssertTrue(h.shows(time), "a tap brings them back")
            p.snapshot.value.state = .failed("Gone"); h.frame(); h.settle()
            XCTAssertTrue(h.shows("Gone")); XCTAssertTrue(h.shows(time), "stopped: they are there")
            h.close()
        }
    }
    #endif
}
