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
// Modified for SwiftMultiplatform: the libmpv engine with real files on Linux: decoded pictures against ffmpeg's, seeking, loop, mute,
// tracks, subtitles, errors and many opens.
#if os(Linux)
import Foundation
import Glibc
import XCTest
import SwiftMultiplatformRuntime
import SwiftMultiplatform
@testable import SwiftMultiplatformVideo
@testable import SwiftMultiplatformVideoMpv

private func media(_ name: String) -> String { Bundle.module.path(forResource: "Media/\(name)", ofType: nil)! }

/// SplitMix64: the same numbers for the same seed.
private struct SeededNumbers: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@MainActor
final class MpvTests: XCTestCase {
    // libmpv is no longer needed to build, so a machine without it skips these; the build machine must have it.
    override func setUpWithError() throws { try XCTSkipUnless(MpvPlayerEngine.isAvailable, MpvPlayerEngine.unavailable) }
    private func wait(_ what: @autoclosure () -> String, _ seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line, until ok: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !ok() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(ok(), what(), file: file, line: line)
    }
    private func sleep(_ seconds: Double) { let end = Date().addingTimeInterval(seconds); while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
    private func player(_ options: PlayerOptions = PlayerOptions()) -> MpvPlayerEngine { MpvPlayerEngine(options: options, mpvOptions: ["ao": "null"]) }
    private func playing(_ e: MpvPlayerEngine, _ source: MediaSource, file: StaticString = #filePath, line: UInt = #line) {
        e.open(source)
        wait("\(source.url) plays: \(e.snapshot.value)", file: file, line: line) { e.snapshot.value.state == .playing && e.snapshot.value.videoWidth > 0 }
    }
    /// The mean difference of each colour between the picture, averaged down to 16 by 9, and ffmpeg's.
    private func difference(_ f: VideoFrame, _ reference: String) -> Double {
        let want = [UInt8](FileManager.default.contents(atPath: media(reference))!)
        XCTAssertEqual(want.count, 16 * 9 * 3)
        var total = 0.0
        for cy in 0..<9 { for cx in 0..<16 {
            var sum = [0.0, 0.0, 0.0], n = 0.0
            for y in cy * f.height / 9..<(cy + 1) * f.height / 9 { for x in cx * f.width / 16..<(cx + 1) * f.width / 16 {
                for c in 0..<3 { sum[c] += Double(f.rgba[(y * f.width + x) * 4 + c]) }
                n += 1
            } }
            for c in 0..<3 { total += abs(sum[c] / n - Double(want[(cy * 16 + cx) * 3 + c])) }
        } }
        return total / (16 * 9 * 3)
    }
    private func still(_ e: MpvPlayerEngine, at ms: Int64, matching reference: String, file: StaticString = #filePath, line: UInt = #line) {
        e.seek(toMs: ms)
        wait("the frame at \(ms) ms is ffmpeg's: off by \(e.frame().map { difference($0, reference) } ?? -1)", file: file, line: line) {
            e.frame().map { difference($0, reference) < 6 } == true
        }
    }

    func testDecodesTheRightPictureAndSeeks() {
        let e = player()
        defer { e.release() }
        playing(e, MediaSource(media("h264.mkv")))
        XCTAssertEqual(e.snapshot.value.videoWidth, 640); XCTAssertEqual(e.snapshot.value.videoHeight, 360)
        XCTAssertGreaterThan(e.snapshot.value.durationMs, 9_000)
        e.pause()
        wait("pauses") { e.snapshot.value.state == .paused }
        still(e, at: 2_000, matching: "h264-at-2s.rgb")
        XCTAssertGreaterThan(difference(e.frame()!, "h264-at-5s.rgb"), 6, "the two references differ")
        still(e, at: 5_000, matching: "h264-at-5s.rgb")
        wait("the position") { abs(e.snapshot.value.positionMs - 5_000) < 100 }
        XCTAssertEqual(e.frame()!.width, 640)
    }

    func testEndsStartsOverAndLoops() {
        let e = player()
        defer { e.release() }
        playing(e, MediaSource(media("clip.mp4")))
        e.seek(toMs: e.snapshot.value.durationMs - 700)
        wait("ends: \(e.snapshot.value)") { e.snapshot.value.state == .ended }
        e.play()
        wait("starts over: \(e.snapshot.value)") { e.snapshot.value.state == .playing && e.snapshot.value.positionMs < 5_000 }

        let l = player(PlayerOptions(loops: true, muted: true))
        defer { l.release() }
        playing(l, MediaSource(media("h264.mkv")))
        l.seek(toMs: 9_300)
        sleep(1.5)
        wait("goes round: \(l.snapshot.value)") { l.snapshot.value.state == .playing && l.snapshot.value.positionMs < 4_000 }
    }

    func testMuteSpeedAndStart() {
        let e = player(PlayerOptions(muted: true))
        defer { e.release() }
        XCTAssertTrue(e.snapshot.value.isMuted)
        playing(e, MediaSource(media("h264.mkv"), headers: ["X-Test": "a, b"], startPositionMs: 4_000))
        wait("starts at 4 s: \(e.snapshot.value)") { e.snapshot.value.positionMs >= 3_900 }
        XCTAssertTrue(e.snapshot.value.isMuted)
        e.setMuted(false)
        sleep(0.2)
        XCTAssertFalse(e.snapshot.value.isMuted)
        e.setSpeed(2)
        sleep(0.3)
        let from = e.snapshot.value.positionMs
        sleep(1.5)
        XCTAssertEqual(e.snapshot.value.speed, 2)
        XCTAssertGreaterThan(e.snapshot.value.positionMs - from, 2_400, "twice as fast")
        // What the snapshot said until now was our own word. With the next file mpv itself tells every property again.
        playing(e, MediaSource(media("clip.mp4")))
        sleep(0.5)
        XCTAssertFalse(e.snapshot.value.isMuted, "mpv never heard of it")
    }

    func testTracksAndSubtitles() {
        let e = player()
        defer { e.release() }
        playing(e, MediaSource(media("h264.mkv")))
        wait("tracks: \(e.snapshot.value.tracks)") { e.snapshot.value.tracks(.audio).count == 2 && e.snapshot.value.tracks(.subtitle).count == 2 }
        let audio = e.snapshot.value.tracks(.audio), subtitles = e.snapshot.value.tracks(.subtitle)
        guard audio.count == 2, subtitles.count == 2 else { return }
        XCTAssertEqual(audio.map(\.language), ["eng", "fre"]); XCTAssertEqual(audio.map(\.label), ["Low", "High"])
        XCTAssertEqual(audio.map(\.isSelected), [true, false]); XCTAssertFalse(subtitles.contains { $0.isSelected }, "none until asked")
        e.selectTrack(.audio, id: audio[1].id)
        wait("the second audio track") { e.snapshot.value.tracks(.audio).last?.isSelected == true }
        e.pause()
        e.selectTrack(.subtitle, id: subtitles[0].id)
        e.seek(toMs: 2_000)
        wait("its words: \(e.snapshot.value.cues)") { e.snapshot.value.cues.map(\.text) == ["Hello from the MKV"] }
        // Words are drawn by Compose, so the picture stays ffmpeg's.
        still(e, at: 2_000, matching: "h264-at-2s.rgb")

        // A picture subtitle is drawn into the video: a red box at (760, 900) 400 by 100 of 1920 by 1080.
        func red() -> Bool {
            guard let f = e.frame() else { return false }
            let i = (316 * f.width + 320) * 4
            return f.width == 640 && f.rgba[i] > 200 && f.rgba[i + 1] < 70 && f.rgba[i + 2] < 70
        }
        XCTAssertFalse(red())
        e.selectTrack(.subtitle, id: subtitles[1].id)
        e.seek(toMs: 2_000)
        wait("the red box") { red() }
        XCTAssertEqual(e.snapshot.value.cues, [])
        e.selectTrack(.subtitle, id: nil)
        e.seek(toMs: 2_000)
        wait("off again") { !red() && !e.snapshot.value.tracks(.subtitle).contains { $0.isSelected } }
    }

    func testASubtitleFileOfItsOwnAndOtherCodecs() {
        let e = player()
        defer { e.release() }
        playing(e, MediaSource(media("hevc.mkv"), subtitles: [SubtitleFile(media("side.srt"), mimeType: "application/x-subrip", language: "en", label: "Side")]))
        wait("listed: \(e.snapshot.value.tracks)") { e.snapshot.value.tracks(.subtitle).map(\.label) == ["Side"] }
        e.selectTrack(.subtitle, id: e.snapshot.value.tracks(.subtitle).first?.id)
        e.seek(toMs: 2_000)
        wait("its words: \(e.snapshot.value.cues)") { e.snapshot.value.cues.map(\.text) == ["A file of its own"] }
        playing(e, MediaSource(media("av1.mkv")))
        XCTAssertEqual(e.snapshot.value.tracks(.subtitle), [])
        XCTAssertEqual(e.snapshot.value.videoWidth, 640)
    }

    func testAMissingFileFailsAndTheNextPlays() {
        let e = player()
        defer { e.release() }
        e.open(MediaSource("/no/such/file.mp4"))
        wait("fails: \(e.snapshot.value)") { if case .failed = e.snapshot.value.state { return true }; return false }
        playing(e, MediaSource(media("clip.mp4")))
    }

    /// glibc's `malloc_trim`, which its Swift module does not declare.
    private let trimMemory: (@convention(c) (Int) -> Int32)? = dlsym(dlopen(nil, RTLD_NOW), "malloc_trim")
        .map { unsafeBitCast($0, to: (@convention(c) (Int) -> Int32).self) }

    /// After handing freed memory back: glibc keeps it in one arena per thread that used it, and a machine with more cores
    /// has more of them, which grows the count without any leak.
    private func residentMegabytes() -> Double {
        _ = trimMemory?(0)
        let status = (try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)) ?? ""
        let line = status.split(separator: "\n").first { $0.hasPrefix("VmRSS") } ?? ""
        return Double(line.split(separator: " ").dropFirst().first ?? "0")! / 1024
    }

    func testTwoHundredRandomOpensLeakNothing() {
        wait("the other tests' players are gone") { MpvLibrary.alive == 0 }
        let files = ["h264.mkv", "hevc.mkv", "av1.mkv", "clip.mp4", "missing.mp4"].map { $0 == "missing.mp4" ? "/no/such.mp4" : media($0) }
        // The same order again: OPENS_SEED=number.
        let seed = ProcessInfo.processInfo.environment["OPENS_SEED"].flatMap(UInt64.init) ?? UInt64.random(in: 1...UInt64.max)
        print("OPENS_SEED=\(seed)")
        var rng = SeededNumbers(state: seed)
        var e = player(), early = 0.0
        for i in 0..<200 {
            if Int.random(in: 0..<10, using: &rng) == 0 { e.release(); e = player() }
            e.open(MediaSource(files.randomElement(using: &rng)!))
            if Bool.random(using: &rng) { sleep(Double.random(in: 0...0.15, using: &rng)) }
            if i == 49 { early = residentMegabytes() }
        }
        playing(e, MediaSource(media("clip.mp4")))
        XCTAssertGreaterThan(e.snapshot.value.durationMs, 10_000, "the last file's, not an earlier one's")
        e.release()
        wait("every mpv is destroyed: \(MpvLibrary.alive)") { MpvLibrary.alive == 0 }
        let late = residentMegabytes()
        print("memory after 50 opens \(early) MB, after 200 \(late) MB")
        XCTAssertLessThan(late - early, 120)
    }

    func testAPoolOfPlayers() {
        let pool = VideoPlayerPool(limit: 2) { MpvPlayerEngine(options: PlayerOptions(loops: true, muted: true), mpvOptions: ["ao": "null"]) }
        let a = pool.take(MediaSource(media("h264.mkv"))), b = pool.take(MediaSource(media("hevc.mkv"))), c = pool.take(MediaSource(media("av1.mkv")))
        XCTAssertNil(c.player.value)
        wait("both play") { [a, b].allSatisfy { $0.player.value?.snapshot.value.state == .playing } }
        pool.giveBack(a)
        wait("the third takes its player") { c.player.value?.snapshot.value.state == .playing }
        XCTAssertEqual(pool.created, 2)
        pool.release()
        wait("all destroyed: \(MpvLibrary.alive)") { MpvLibrary.alive == 0 }
    }

    /// The surface in a composition, drawn by Skia. The picture goes to VIDEO_SHOT, to be looked at.
    func testTheSurfaceDrawsThePicture() throws {
        var engine: MpvPlayerEngine?
        let e = player()
        engine = e
        defer { e.release() }
        let host = SkiaHost(width: 400, height: 300, density: 1) {
            Box(Modifier.empty.fillMaxSize().background(Color(0xFFFFFFFF))) {
                VideoSurface(engine: engine!, modifier: Modifier.empty.fillMaxWidth().height(225))
            }
        }
        defer { host.close() }
        playing(e, MediaSource(media("h264.mkv")))
        e.pause()
        still(e, at: 2_000, matching: "h264-at-2s.rgb")
        for _ in 0..<5 { host.advance(16); sleep(0.05) }
        let path = ProcessInfo.processInfo.environment["VIDEO_SHOT"] ?? NSTemporaryDirectory() + "video-shot.png"
        XCTAssertTrue(host.save(png: path))
        XCTAssertGreaterThan(e.frames.value, 0)
        // The page is 400 x 300 and the picture 400 x 225 at its top: ffmpeg's picture there, white below.
        let page = host.rgba()
        guard page.width == 400, page.height == 300 else { XCTFail("\(page.width) x \(page.height)"); return }
        let drawn = VideoFrame(serial: 0, width: 400, height: 225, rgba: Array(page.bytes[0..<400 * 225 * 4]))
        XCTAssertLessThan(difference(drawn, "h264-at-2s.rgb"), 8)
        XCTAssertTrue(page.bytes[(400 * 230 * 4)...].allSatisfy { $0 == 255 }, "nothing below the picture")
    }
}
#endif
