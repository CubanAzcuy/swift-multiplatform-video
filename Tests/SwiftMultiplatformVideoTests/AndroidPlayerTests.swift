/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Modified for SwiftMultiplatform: Android's ExoPlayer engine with real files, which lie in the test app's assets
// (TestApp/uitests-android with UITESTS_PACKAGES=video).
#if os(Android)
import XCTest
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatform
@testable import SwiftMultiplatformVideo

private func media(_ name: String) -> String { "asset:///Media/\(name)" }

@MainActor
final class AndroidPlayerTests: XCTestCase {
    private func wait(_ e: ExoPlayerEngine, _ what: String, _ seconds: Int = 15, file: StaticString = #filePath, line: UInt = #line,
                      until ok: (PlaybackSnapshot) -> Bool) async throws {
        for _ in 0 ..< seconds * 20 where !ok(e.snapshot.value) { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(ok(e.snapshot.value), "\(what): \(e.snapshot.value)", file: file, line: line)
    }

    private func player() throws -> ExoPlayerEngine {
        var context: JavaObject?
        try runComposeUiTest { t in try t.setContent { context = LocalContext.current } }
        return ExoPlayerEngine(context: try XCTUnwrap(context), options: PlayerOptions())
    }

    func testPlaysPausesSeeksAndEnds() async throws {
        let e = try player()
        defer { e.release() }
        e.open(MediaSource(media("clip.mp4"), title: "Clip"))
        try await wait(e, "plays") { $0.state == .playing && $0.positionMs > 200 }
        XCTAssertGreaterThan(e.snapshot.value.durationMs, 10_000)
        e.pause()
        try await wait(e, "pauses") { $0.state == .paused }
        e.setVolume(3); XCTAssertEqual(e.snapshot.value.volume, 1)
        e.seek(toMs: 8_000)
        try await Task.sleep(nanoseconds: 500_000_000)
        try await wait(e, "is at 8 s") { (7_900 ... 8_100).contains($0.positionMs) && $0.state == .paused }
        e.seek(toMs: e.snapshot.value.durationMs - 700)
        e.play()
        try await wait(e, "ends") { $0.state == .ended }
        e.play()
        try await wait(e, "starts over") { $0.state == .playing && $0.positionMs < 5_000 }
        e.seek(toMs: -700)
        XCTAssertEqual(e.snapshot.value.positionMs, 0)
    }

    /// ExoPlayer decodes pictures only for a surface, so the size comes when a page shows the video.
    func testAPageThatShowsItGetsThePicturesSize() async throws {
        try await runSuspendingComposeUiTest { t in
            var engine: (any VideoPlayerEngine)?
            try t.setContent {
                let e = rememberVideoPlayer(options: PlayerOptions())
                engine = e
                VideoSurface(engine: e, modifier: Modifier.size(320, 180))
            }
            let e = try XCTUnwrap(engine as? ExoPlayerEngine)
            e.open(MediaSource(media("clip.mp4")))
            try await self.wait(e, "says how large the picture is") { $0.videoWidth > 0 && $0.videoHeight > 0 }
        }
    }

    func testStartsWhereAskedAndRefusesMpv() async throws {
        let e = try player()
        defer { e.release() }
        e.open(MediaSource(media("clip.mp4"), startPositionMs: 4_000))
        try await wait(e, "starts at 4 s") { $0.state == .playing && $0.positionMs >= 3_500 }
        e.open(MediaSource(media("clip.mp4"), preferredBackend: .mpv))
        try await wait(e, "says so") { $0.state == .failed(PlayerBackendPreference.mpvUnavailable) }
    }

    func testAMissingFileFails() async throws {
        let e = try player()
        defer { e.release() }
        e.open(MediaSource("/no/such/file.mp4"))
        try await wait(e, "fails") { if case .failed = $0.state { return true }; return false }
        e.open(MediaSource(media("clip.mp4")))
        try await wait(e, "and can play another") { $0.state == .playing }
    }

    func testAnMkvWithTwoAudioTracksAndSubtitles() async throws {
        let e = try player()
        defer { e.release() }
        e.open(MediaSource(media("h264.mkv")))
        try await wait(e, "plays") { $0.state == .playing && $0.positionMs > 200 }
        let audio = e.snapshot.value.tracks(.audio), subtitles = e.snapshot.value.tracks(.subtitle)
        XCTAssertEqual(audio.count, 2, "\(audio)")
        XCTAssertEqual(subtitles.count, 2, "\(subtitles)")
        guard audio.count == 2, subtitles.count == 2 else { return }
        e.selectTrack(.audio, id: audio[1].id)
        try await wait(e, "the second audio track") { $0.tracks(.audio).last?.isSelected == true }
        e.selectTrack(.subtitle, id: subtitles[0].id)
        e.seek(toMs: 1_000)
        try await wait(e, "its text") { $0.cues.map(\.text) == ["Hello from the MKV"] }
        e.selectTrack(.subtitle, id: nil)
        try await wait(e, "off") { $0.cues.isEmpty }
    }

    /// An http source is asked for with the headers it was given.
    func testHeadersAreSent() async throws {
        let server = try XCTUnwrap(HeaderServer())
        defer { server.stop() }
        let e = try player()
        defer { e.release() }
        e.open(MediaSource("http://127.0.0.1:\(server.port)/film.mp4", headers: ["X-Key": "abc"]))
        try await wait(e, "a 404 fails", 30) { if case .failed = $0.state { return true }; return false }
        let first = try XCTUnwrap(server.requests.first)
        XCTAssertTrue(first.hasPrefix("GET /film.mp4 "), first)
        XCTAssertTrue(first.lowercased().contains("x-key: abc\r\n"), first)
    }
}
#endif
