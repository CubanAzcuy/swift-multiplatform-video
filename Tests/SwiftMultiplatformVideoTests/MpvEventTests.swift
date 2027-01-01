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
// Modified for SwiftMultiplatform: the libmpv engine against a made-up mpv: which commands it sends and what its events do to the snapshot.
// Real mpv is in MpvTests.
import XCTest
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatformVideo
@testable import SwiftMultiplatformVideoMpv

private final class FakeMpv: MpvClient {
    func watchStats(_ on: Bool) { statsAsked.append(on) }
    var statsAsked: [Bool] = []
    var commands: [[String]] = [], replies: [UInt64] = [], observes = 0, shutdowns = 0
    func command(_ args: [String], reply: UInt64) { commands.append(args); replies.append(reply) }
    func observe() { observes += 1 }
    func file(_ address: String) -> String { address.replacingOccurrences(of: "asset:", with: "/app/assets/") }
    func setSurface(_ width: Int, _ height: Int) {}
    func frame() -> VideoFrame? { nil }
    func shutdown() { shutdowns += 1 }
    /// The commands since the last call.
    func sent() -> [[String]] { defer { commands = []; replies = [] }; return commands }
}

final class MpvEventTests: XCTestCase {
    private var mpv: FakeMpv!, link: MpvLink!, engine: MpvPlayerEngine!
    private var posts: [() -> Void] = [], options: [String: String] = [:]

    private func make(_ player: PlayerOptions = PlayerOptions()) {
        mpv = FakeMpv()
        engine = MpvPlayerEngine(options: player, post: { [unowned self] in posts.append($0) },
                           client: { [unowned self] in link = $0; options = $1; return mpv })
    }
    /// The main thread takes what was posted to it.
    private func turn() { let due = posts; posts = []; due.forEach { $0() } }
    private func send(_ events: MpvEvent...) { events.forEach { link.handle($0) }; turn() }
    private func property(_ name: String, _ value: MpvValue) { send(.property(name, value)) }
    private var snapshot: PlaybackSnapshot { engine.snapshot.value }

    /// Opens and answers as mpv does, up to a file that is read and playing.
    private func play(_ source: MediaSource = MediaSource("/a.mkv"), entry: Int64 = 1) {
        engine.open(source)
        let generation = mpv.replies.last!
        send(.loadReply(generation: generation, entry: entry, error: nil), .startFile(entry: entry), .fileLoaded)
        property("pause", .flag(false)); property("duration", .number(10))
    }

    func testOpenTellsMpvEverythingAndLoadfileLast() {
        make()
        engine.open(MediaSource("asset:a.mkv", headers: ["B": "2\r\nEvil: 1", "A": "x, y"], startPositionMs: 4_500, title: "A"))
        XCTAssertEqual(mpv.replies.last, 1)
        XCTAssertEqual(mpv.replies.dropLast().filter { $0 != 0 }, [])
        XCTAssertEqual(mpv.sent(), [
            ["change-list", "http-header-fields", "clr", ""],
            ["change-list", "http-header-fields", "append", "A: x, y"],
            ["change-list", "http-header-fields", "append", "B: 2Evil: 1"],
            ["set", "start", "4.5"], ["set", "force-media-title", "A"],
            ["set", "aid", "auto"], ["set", "sid", "no"], ["set", "vid", "auto"], ["set", "pause", "no"],
            ["loadfile", "/app/assets/a.mkv", "replace"],
        ])
        XCTAssertEqual(snapshot.state, .buffering)
    }

    func testOptions() {
        make()
        XCTAssertEqual(options, ["mute": "no", "loop-file": "no"])
        make(PlayerOptions(loops: true, muted: true))
        XCTAssertEqual(options, ["mute": "yes", "loop-file": "inf"])
        XCTAssertTrue(snapshot.isMuted)
    }

    func testStates() {
        make()
        play()
        XCTAssertGreaterThan(mpv.observes, 0, "the properties are asked for once the file is the wanted one")
        XCTAssertEqual(snapshot.state, .playing)
        XCTAssertEqual(snapshot.durationMs, 10_000)
        property("time-pos", .number(1.2345)); XCTAssertEqual(snapshot.positionMs, 1_235)
        property("demuxer-cache-time", .number(7)); XCTAssertEqual(snapshot.bufferedMs, 7_000)
        property("pause", .flag(true)); XCTAssertEqual(snapshot.state, .paused)
        property("pause", .flag(false)); property("paused-for-cache", .flag(true)); XCTAssertEqual(snapshot.state, .buffering)
        property("paused-for-cache", .flag(false)); property("eof-reached", .flag(true))
        XCTAssertEqual(snapshot.state, .ended)
        XCTAssertEqual(snapshot.positionMs, 10_000)
    }

    func testPlayAtTheEndStartsOver() {
        make()
        play()
        property("eof-reached", .flag(true))
        _ = mpv.sent()
        engine.play()
        XCTAssertEqual(mpv.replies, [MpvSession.seekReply, 0])
        XCTAssertEqual(mpv.sent(), [["seek", "0.0", "absolute+exact"], ["set", "pause", "no"]])
    }

    func testSeekHoldsThePlaceUntilMpvIsThere() {
        make()
        play()
        engine.seek(toMs: 5_000)
        XCTAssertEqual(snapshot.positionMs, 5_000)
        property("time-pos", .number(1))
        XCTAssertEqual(snapshot.positionMs, 5_000, "the old place is not shown again")
        XCTAssertEqual(snapshot.state, .buffering)
        let before = mpv.observes
        send(.restarted)
        XCTAssertEqual(snapshot.state, .playing)
        XCTAssertEqual(mpv.observes, before + 1)
        property("time-pos", .number(5.5)); XCTAssertEqual(snapshot.positionMs, 5_500)
    }

    func testARefusedSeekDoesNotStayBuffering() {
        make()
        play()
        engine.seek(toMs: 5_000)
        send(.seekFailed)
        XCTAssertEqual(snapshot.state, .playing)
    }

    func testAQuickSeekGoesToAKeyframe() {
        make()
        play()
        _ = mpv.sent()
        engine.seek(toMs: 5_000, exact: false)
        XCTAssertEqual(mpv.sent(), [["seek", "5.0", "absolute+keyframes"]])
        XCTAssertEqual(snapshot.positionMs, 5_000)
    }

    func testASeekBeforeTheFileIsReadWaits() {
        make()
        engine.open(MediaSource("/a.mkv"))
        _ = mpv.sent()
        engine.seek(toMs: 3_000)
        XCTAssertEqual(mpv.sent(), [])
        send(.loadReply(generation: 1, entry: 1, error: nil), .startFile(entry: 1), .fileLoaded)
        XCTAssertEqual(mpv.sent(), [["seek", "3.0", "absolute+exact"]])
    }

    func testSubtitleFilesAreAddedOnceTheFileIsRead() {
        make()
        engine.open(MediaSource("/a.mkv", subtitles: [SubtitleFile("asset:b.srt", mimeType: "application/x-subrip", language: "en", label: "B")]))
        _ = mpv.sent()
        // The answer to loadfile may come after the file is read.
        send(.startFile(entry: 4), .fileLoaded)
        XCTAssertEqual(mpv.sent(), [])
        send(.loadReply(generation: 1, entry: 4, error: nil))
        XCTAssertEqual(mpv.sent(), [["sub-add", "/app/assets/b.srt", "auto", "B", "en"]])
        send(.loadReply(generation: 1, entry: 4, error: nil))
        XCTAssertEqual(mpv.sent(), [])
    }

    func testMuteAndSpeedReachMpvAndStayAndAPlainEndIsNoFailure() {
        make()
        play()
        _ = mpv.sent()
        engine.setMuted(true); engine.setSpeed(2)
        XCTAssertEqual(mpv.sent(), [["set", "mute", "yes"], ["set", "speed", "2.0"]])
        engine.open(MediaSource("/b.mkv"))
        XCTAssertTrue(snapshot.isMuted)
        XCTAssertEqual(snapshot.speed, 2)
        send(.loadReply(generation: 2, entry: 2, error: nil), .startFile(entry: 2), .fileLoaded, .endFile(entry: 2, error: nil))
        if case .failed = snapshot.state { XCTFail("an end without an error: \(snapshot.state)") }
    }

    func testEventsOfTheFileBeforeChangeNothing() {
        make()
        play(entry: 1)
        engine.open(MediaSource("/b.mkv"))
        property("time-pos", .number(8)); property("duration", .number(10))
        send(.endFile(entry: 1, error: "old"), .startFile(entry: 1), .fileLoaded, .loadReply(generation: 1, entry: 1, error: nil))
        XCTAssertEqual(snapshot.state, .buffering)
        XCTAssertEqual(snapshot.positionMs, 0)
        XCTAssertEqual(snapshot.durationMs, 0)
        send(.loadReply(generation: 2, entry: 2, error: nil), .startFile(entry: 2), .fileLoaded)
        property("duration", .number(20))
        XCTAssertEqual(snapshot.durationMs, 20_000)
    }

    func testFailures() {
        make()
        engine.open(MediaSource("/no"))
        send(.loadReply(generation: 1, entry: 1, error: nil), .startFile(entry: 1), .endFile(entry: 1, error: "loading failed"))
        XCTAssertEqual(snapshot.state, .failed("It can't be played: loading failed."))
        engine.open(MediaSource("/no2"))
        send(.loadReply(generation: 2, entry: nil, error: "invalid parameter"))
        XCTAssertEqual(snapshot.state, .failed("It can't be played: invalid parameter."))
        play(entry: 3)
        XCTAssertEqual(snapshot.state, .playing)
    }

    func testTracksAndWhoDrawsSubtitles() {
        make()
        play()
        func tracks(_ selected: Int?) -> MpvValue {
            .tracks([MpvTrack(kind: .audio, id: 1, language: "eng", title: "Low", selected: true),
                     MpvTrack(kind: .subtitle, id: 1, language: "eng", codec: "subrip", selected: selected == 1),
                     MpvTrack(kind: .subtitle, id: 2, codec: "hdmv_pgs_subtitle", selected: selected == 2)])
        }
        _ = mpv.sent()
        property("track-list", tracks(nil))
        XCTAssertEqual(snapshot.tracks.map(\.label), ["Low", "eng", "Track 2"])
        XCTAssertEqual(mpv.sent(), [["set", "sub-visibility", "no"]])
        property("track-list", tracks(1)); property("sub-text", .string("Hello"))
        XCTAssertEqual(snapshot.cues.map(\.text), ["Hello"])
        XCTAssertEqual(mpv.sent(), [["set", "sub-visibility", "no"]])
        property("track-list", tracks(2))
        XCTAssertEqual(snapshot.cues, [], "mpv draws pictures itself")
        XCTAssertEqual(mpv.sent(), [["set", "sub-visibility", "yes"]])
        engine.selectTrack(.subtitle, id: nil); engine.selectTrack(.audio, id: "2")
        XCTAssertEqual(mpv.sent(), [["set", "sid", "no"], ["set", "aid", "2"]])
    }

    func testManyEventsAreOnePostToTheMainThread() {
        make()
        play()
        for i in 0..<100 { link.handle(.property("time-pos", .number(Double(i) / 10))) }
        XCTAssertEqual(posts.count, 1)
        turn()
        XCTAssertEqual(snapshot.positionMs, 9_900)
    }

    func testReleaseEndsMpvOnceAndIgnoresWhatFollows() {
        make()
        play()
        link.handle(.property("pause", .flag(true)))
        engine.release()
        turn()
        XCTAssertEqual(snapshot.state, .playing)
        _ = mpv.sent()
        engine.play(); engine.open(MediaSource("/c"))
        XCTAssertEqual(mpv.sent(), [], "nothing reaches an mpv that is gone")
        engine = nil
        XCTAssertEqual(mpv.shutdowns, 1)
    }
}
