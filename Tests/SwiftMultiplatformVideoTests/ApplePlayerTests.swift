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
// Modified for SwiftMultiplatform: the Apple engines with real files: AetherEngine.
#if canImport(UIKit)
import AVFoundation
import MediaPlayer
import XCTest
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatform
@testable import SwiftMultiplatformVideo

#if canImport(AetherEngine)
private typealias Player = AetherPlayerEngine
private extension AetherPlayerEngine {
    var avPlayer: AVPlayer? { MainActor.assumeIsolated { engine?.currentAVPlayer } }
}
#else
private typealias Player = AVPlayerEngine
private extension AVPlayerEngine {
    var avPlayer: AVPlayer? { player }
}
#endif

private func media(_ name: String) -> String {
    Bundle.module.url(forResource: "Media/\(name)", withExtension: nil)!.path
}

@MainActor
final class ApplePlayerTests: XCTestCase {
    private func wait(_ what: @autoclosure () -> String, _ seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line, until ok: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !ok() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(ok(), what(), file: file, line: line)
    }
    private let all = PlayerOptions(mediaSession: true, backgroundPlayback: true, pictureInPicture: true)

    func testPlaysPausesSeeksAndEnds() {
        let e = Player(options: all)
        defer { e.release() }
        e.open(MediaSource(media("clip.mp4"), title: "Clip"))
        wait("plays: \(e.snapshot.value)") { e.snapshot.value.state == .playing && e.snapshot.value.positionMs > 200 }
        XCTAssertGreaterThan(e.snapshot.value.durationMs, 10_000)
        XCTAssertGreaterThan(e.snapshot.value.videoWidth, 0)
        XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback, "or the sound stops with the screen locked")
        // The simulator decodes by itself: there is no AVPlayer.
        if let player = e.avPlayer { XCTAssertEqual(player.audiovisualBackgroundPlaybackPolicy, .continuesIfPossible) }
        e.pause()
        wait("pauses: \(e.snapshot.value)") { e.snapshot.value.state == .paused }
        e.setVolume(0.4); e.setMuted(true); e.setVolume(3); e.setMuted(false)
        XCTAssertEqual(e.snapshot.value.volume, 1); XCTAssertFalse(e.snapshot.value.isMuted)
        e.setVolume(0.4)
        e.seek(toMs: 8_000, exact: false)
        wait("near 8 s: \(e.snapshot.value)") { (3_000..<13_000).contains(e.snapshot.value.positionMs) && e.snapshot.value.state == .paused }
        XCTAssertEqual(e.snapshot.value.volume, 0.4)
        e.seek(toMs: e.snapshot.value.durationMs - 700)
        e.play()
        wait("ends: \(e.snapshot.value)") { e.snapshot.value.state == .ended }
        e.play()
        wait("starts over: \(e.snapshot.value)") { e.snapshot.value.state == .playing && e.snapshot.value.positionMs < 5_000 }
        XCTAssertGreaterThan(e.snapshot.value.durationMs, 10_000, "the length stays known while it starts over")
        XCTAssertFalse(e.snapshot.value.tracks.isEmpty)
        e.seek(toMs: e.snapshot.value.durationMs - 700)
        wait("ends again: \(e.snapshot.value)") { e.snapshot.value.state == .ended }
        e.seek(toMs: 6_000)
        wait("goes on from there: \(e.snapshot.value)") { e.snapshot.value.state == .playing && (5_500..<12_000).contains(e.snapshot.value.positionMs) }
    }

    func testALoopStartsOver() {
        let e = Player(options: PlayerOptions(loops: true))
        defer { e.release() }
        e.open(MediaSource(media("clip.mp4")))
        wait("plays: \(e.snapshot.value)") { e.snapshot.value.state == .playing && e.snapshot.value.durationMs > 10_000 }
        e.seek(toMs: e.snapshot.value.durationMs - 700)
        wait("is near its end: \(e.snapshot.value)") { e.snapshot.value.positionMs > 14_000 }
        wait("starts over: \(e.snapshot.value)") { e.snapshot.value.state == .playing && e.snapshot.value.positionMs < 5_000 }
    }

    func testAMissingFileFails() {
        let e = Player()
        defer { e.release() }
        e.open(MediaSource("/no/such/file.mp4"))
        wait("fails: \(e.snapshot.value)") { if case .failed = e.snapshot.value.state { return true }; return false }
        e.open(MediaSource(media("clip.mp4")))
        wait("and can play another: \(e.snapshot.value)") { e.snapshot.value.state == .playing }
    }

    func testReleasedEnginesGoAway() {
        weak var gone: Player?
        autoreleasepool {
            let e = Player(options: all)
            e.open(MediaSource(media("clip.mp4"), title: "Clip"))
            gone = e
            wait("plays: \(e.snapshot.value)") { e.snapshot.value.state == .playing }
            e.release()
        }
        wait("nothing keeps it", 5) { gone == nil }
    }

    func testThePageShowsThePictureBelowCompose() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("needs an app around it, which this package's tests don't have on the Mac; MacTestApp's ApplePlayerTests has the same test")
        #endif
        try runComposeUiTest(size: CGSize(width: 400, height: 800)) { t in
            var engine: (any VideoPlayerEngine)?
            try t.setContent {
                let e = rememberVideoPlayer(options: self.all)
                engine = e
                SwiftMultiplatformVideo.VideoSurface(engine: e, modifier: Modifier.size(320, 180))
            }
            let view = try XCTUnwrap(t.view), box = try XCTUnwrap(view.interopContainers.first)
            XCTAssertFalse(box.placedAsOverlay, "controls have to lie over the picture")
            let surface = try XCTUnwrap(box.subviews.first as? PlayerSurfaceView)
            let player = try XCTUnwrap(engine as? Player)
            player.open(MediaSource(media("clip.mp4")))
            self.wait("plays: \(player.snapshot.value)") { player.snapshot.value.state == .playing }
            self.wait("its layer is in the surface") {
                var layers = [surface.layer]
                while let l = layers.popLast() {
                    if (l as? AVPlayerLayer)?.player === player.avPlayer { return true }
                    layers += l.sublayers ?? []
                }
                return false
            }
        }
    }

    /// Without the options for them, a player neither goes on in the background nor asks for it.
    func testADefaultPlayerDoesNotAskForBackgroundPlayback() {
        let e = Player()
        defer { e.release() }
        e.open(MediaSource(media("clip.mp4")))
        wait("plays: \(e.snapshot.value)") { e.snapshot.value.state == .playing }
        if let player = e.avPlayer { XCTAssertNotEqual(player.audiovisualBackgroundPlaybackPolicy, .continuesIfPossible) }
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle])
    }

    /// An http source is asked for with the headers it was given.
    func testHeadersAreSent() throws {
        let server = try XCTUnwrap(HeaderServer())
        defer { server.stop() }
        let e = Player()
        defer { e.release() }
        e.open(MediaSource("http://127.0.0.1:\(server.port)/film.mp4", headers: ["X-Key": "abc"]))
        wait("asks", 30) { !server.requests.isEmpty }
        let first = try XCTUnwrap(server.requests.first)
        XCTAssertTrue(first.contains("/film.mp4 "), first)
        XCTAssertTrue(first.lowercased().contains("x-key: abc\r\n"), first)
    }

    /// A live stream plays and has no length.
    func testALiveStreamPlaysAndHasNoLength() throws {
        let live = LiveStream(segments: try (0..<16).map { [UInt8](try Data(contentsOf: URL(fileURLWithPath: media("live/\($0).ts")))) })
        let server = try XCTUnwrap(HeaderServer(answer: live.answer))
        defer { server.stop() }
        let e = Player()
        defer { e.release() }
        e.open(MediaSource("http://127.0.0.1:\(server.port)/live.m3u8"))
        wait("plays: \(e.snapshot.value) \(server.requests.count)", 30) { e.snapshot.value.state == .playing && e.snapshot.value.positionMs > 0 }
        XCTAssertEqual(e.snapshot.value.durationMs, 0)
        let at = e.snapshot.value.positionMs
        wait("goes on: \(e.snapshot.value)") { e.snapshot.value.positionMs > at + 1000 }
        XCTAssertEqual(e.snapshot.value.durationMs, 0)
    }

    func testASeekBeforeTheStartGoesToTheStart() {
        let e = Player()
        defer { e.release() }
        e.open(MediaSource(media("clip.mp4"), startPositionMs: 4_000))
        wait("plays: \(e.snapshot.value)") { e.snapshot.value.state == .playing }
        e.seek(toMs: -700)
        XCTAssertEqual(e.snapshot.value.positionMs, 0)
    }

    func testStartsWhereAskedAndRefusesMpv() {
        let e = Player()
        defer { e.release() }
        e.open(MediaSource(media("clip.mp4"), startPositionMs: 4_000))
        wait("starts at 4 s: \(e.snapshot.value)") { e.snapshot.value.state == .playing && e.snapshot.value.positionMs >= 3_500 }
        e.open(MediaSource(media("clip.mp4"), preferredBackend: .mpv))
        wait("says so: \(e.snapshot.value)") { e.snapshot.value.state == .failed(PlayerBackendPreference.mpvUnavailable) }
    }

    #if canImport(AetherEngine)
    private func playing(_ name: String, _ e: Player, subtitles: [SubtitleFile] = []) {
        e.open(MediaSource(media(name), subtitles: subtitles))
        wait("\(name) plays: \(e.snapshot.value)", 40) { e.snapshot.value.state == .playing && e.snapshot.value.positionMs > 700 }
        XCTAssertEqual(e.snapshot.value.videoWidth, 640, name)
    }

    func testAnMkvWithTwoAudioTracksAndSubtitles() {
        let e = Player()
        defer { e.release() }
        playing("h264.mkv", e)
        let audio = e.snapshot.value.tracks(.audio), subtitles = e.snapshot.value.tracks(.subtitle)
        XCTAssertEqual(audio.count, 2, "\(audio)")
        XCTAssertEqual(subtitles.count, 2, "\(subtitles)")
        guard audio.count == 2, subtitles.count == 2 else { return }
        #if canImport(AetherEngine) && !targetEnvironment(macCatalyst)
        XCTAssertEqual((audio + subtitles).map(\.fileID), ["1", "2", "3", "4"]); XCTAssertEqual(audio.map(\.codec), ["aac", "aac"])
        XCTAssertEqual(audio.map(\.isDefault), [true, false]); XCTAssertGreaterThan(audio[0].channels, 0)
        #endif
        e.selectTrack(.audio, id: audio[1].id)
        wait("the second audio track: \(e.snapshot.value)") { e.snapshot.value.tracks(.audio).last?.isSelected == true && e.snapshot.value.state == .playing }
        e.seek(toMs: 1_000)
        e.selectTrack(.subtitle, id: subtitles[0].id)
        wait("its text: \(e.snapshot.value)") { e.snapshot.value.cues.map(\.text) == ["Hello from the MKV"] }
        e.seek(toMs: 1_000)
        e.selectTrack(.subtitle, id: subtitles[1].id)
        wait("a picture: \(e.snapshot.value.cues.count)") { e.snapshot.value.cues.first?.bitmap != nil }
        if let b = e.snapshot.value.cues.first?.bitmap {
            XCTAssertEqual(b.width, 400)
            XCTAssertEqual(b.height, 100)
            XCTAssertEqual(b.x, 760.0 / 1920, accuracy: 0.01)
            XCTAssertEqual(b.y, 900.0 / 1080, accuracy: 0.01)
            XCTAssertEqual(b.displayWidth, 400.0 / 1920, accuracy: 0.01)
            XCTAssertGreaterThan(b.rgba[0], 200, "red")
            XCTAssertLessThan(b.rgba[1], 80)
        }
        e.selectTrack(.subtitle, id: nil)
        wait("off") { e.snapshot.value.cues.isEmpty }
    }

    /// The picture that the engine hands over is seen on the page, at its place on a letterboxed video and nowhere else.
    func testAPictureSubtitleIsDrawn() throws {
        let e = Player()
        defer { e.release() }
        playing("h264.mkv", e)
        e.pause(); e.seek(toMs: 1_000)
        e.selectTrack(.subtitle, id: e.snapshot.value.tracks(.subtitle).last?.id)
        wait("a picture: \(e.snapshot.value.cues.count)") { e.snapshot.value.cues.first?.bitmap != nil }
        let b = try XCTUnwrap(e.snapshot.value.cues.first?.bitmap), video = Double(e.snapshot.value.videoHeight) / Double(e.snapshot.value.videoWidth)
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("the picture came; drawing it needs an app around the test, which this package has none of on the Mac")
        #endif
        try runComposeUiTest(size: CGSize(width: 400, height: 400)) { t in
            try t.setContent { Box(Modifier.empty.size(400, 400).background(.black)) { SubtitlePictures(engine: e, modifier: Modifier.empty.fillMaxSize()) } }
            let image = try XCTUnwrap(t.onRoot().captureToImage().cgImage), w = image.width, h = image.height
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let c = try XCTUnwrap(CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            var box = CGRect.null
            for y in 0..<h { for x in 0..<w where data[(y * w + x) * 4] > 100 { box = box.union(CGRect(x: x, y: y, width: 1, height: 1)) } }
            XCTAssertFalse(box.isNull, "nothing is drawn")
            let scale = Double(w) / 400, height = 400 * video, top = (400 - height) / 2
            XCTAssertEqual(box.minX / scale, b.x * 400, accuracy: 2); XCTAssertEqual(box.width / scale, b.displayWidth * 400, accuracy: 3)
            XCTAssertEqual(box.minY / scale, top + b.y * height, accuracy: 2); XCTAssertEqual(box.height / scale, b.displayHeight * height, accuracy: 3)
        }
    }

    /// The controls in Apple's look: they press, they hide while it plays, a tap brings them back.
    func testTheControls() throws {
        let p = FakePlayer()
        p.snapshot.value.state = .paused; p.snapshot.value.durationMs = 16_000
        p.snapshot.value.tracks = Media3State.tracks("1\t1:0\ten\t1\tEnglish\n1\t1:1\tfr\t0\tFrench\n2\t2:0\tes\t0\tSpanish")
        p.snapshot.value.cues = [SubtitleCue("A caption")]
        try runComposeUiTest(size: CGSize(width: 400, height: 400)) { t in
            try t.setContent { SwiftMultiplatformVideo.VideoPlayer(engine: p, modifier: Modifier.empty.size(400, 240)) }
            try t.onNodeWithText("0:00 / 0:16").assertIsDisplayed(); try t.onNodeWithText("A caption").assertIsDisplayed()
            for label in ["Subtitles", "Audio track", "Playback speed 1x", "Position"] { XCTAssertFalse(try t.onAllNodesWithContentDescription(label).fetchSemanticsNodes().isEmpty, label) }
            try self.keepPicture(of: t, "controls")
            let caption = try t.onNodeWithText("A caption").fetchSemanticsNode().boundsInRoot
            XCTAssertLessThanOrEqual(caption.maxY, try t.onNodeWithContentDescription("Position").fetchSemanticsNode().boundsInRoot.minY + 0.5, "the text is above the bar")
            XCTAssertGreaterThanOrEqual(caption.minY, try t.onNodeWithContentDescription("Play").fetchSemanticsNode().boundsInRoot.maxY, "and below the buttons")
            try t.onNodeWithContentDescription("Forward 10 seconds").performClick()
            try t.onNodeWithContentDescription("Full screen").performClick(); XCTAssertTrue(p.snapshot.value.isFullScreen)
            try t.onNodeWithContentDescription("Play").performClick()
            XCTAssertEqual(p.calls, ["seek 10000", "play"])
            try t.waitForIdle(); try t.onNodeWithContentDescription("Pause").assertIsDisplayed()
            self.wait("they hide while it plays", Double(ControlsRules.hideAfterMs) / 1000 + 5) { try? t.waitForIdle(); return (try? t.onAllNodesWithContentDescription("Pause").fetchSemanticsNodes().isEmpty) ?? false }
            XCTAssertEqual(try t.onNodeWithText("A caption").fetchSemanticsNode().boundsInRoot.maxY, 240 - 28, accuracy: 3, "and back down without it")
            try t.onRoot().performTouchInput { $0.click(CGPoint(x: 30, y: 30)) }; try t.waitForIdle()
            try t.onNodeWithContentDescription("Pause").assertIsDisplayed()
        }
    }

    /// With `MC_SHOTS=<folder>`, to look at.
    private func keepPicture(of t: ComposeUiTest, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["MC_SHOTS"] else { return }
        try t.onRoot().captureToImage().pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("video-\(name).png"))
    }

    func testASubtitleFileOfItsOwn() {
        let e = Player()
        defer { e.release() }
        playing("hevc.mkv", e, subtitles: [SubtitleFile(media("side.srt"), mimeType: "application/x-subrip", language: "en", label: "Side")])
        let subtitles = e.snapshot.value.tracks(.subtitle)
        XCTAssertEqual(subtitles.map(\.label), ["Side"])
        e.seek(toMs: 1_000)
        e.selectTrack(.subtitle, id: subtitles.first?.id)
        wait("its text: \(e.snapshot.value)") { e.snapshot.value.cues.map(\.text) == ["A file of its own"] }
    }

    /// The system's commands that go back are off while they are refused, and nothing else is.
    func testGoingBackFromOutsideCanBeRefusedWhileItPlays() throws {
        let e = Player(options: PlayerOptions(mediaSession: true, sessionGoesBack: false))
        defer { e.release() }
        playing("h264.mkv", e)
        let engine = try XCTUnwrap(e.engine)
        let center = engine.videoNowPlayingSession?.remoteCommandCenter ?? .shared()
        func refuses() -> Bool { !center.skipBackwardCommand.isEnabled && !center.changePlaybackPositionCommand.isEnabled }
        func others() -> [Bool] { [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand, center.skipForwardCommand].map(\.isEnabled) }
        wait("refuses at the start", 3) { refuses() }
        XCTAssertEqual(others(), [true, true, true, true])
        e.setSessionGoesBack(true)
        XCTAssertFalse(refuses()); XCTAssertTrue(center.skipBackwardCommand.isEnabled && center.changePlaybackPositionCommand.isEnabled)
        e.setSessionGoesBack(false)
        XCTAssertTrue(refuses())
        // The engine switches its commands on again with changes of its own.
        e.pause(); e.seek(toMs: 1_000); e.play()
        wait("plays on") { e.snapshot.value.state == .playing && e.snapshot.value.positionMs > 1_300 }
        wait("still refuses", 3) { refuses() }
        XCTAssertEqual(others(), [true, true, true, true])
        e.open(MediaSource(media("clip.mp4")))
        wait("the next one plays: \(e.snapshot.value)") { e.snapshot.value.state == .playing && e.snapshot.value.durationMs > 10_000 }
        let next = engine.videoNowPlayingSession?.remoteCommandCenter ?? .shared()
        wait("and refuses too", 3) { !next.skipBackwardCommand.isEnabled && !next.changePlaybackPositionCommand.isEnabled }
        e.release()
        XCTAssertTrue(center.skipBackwardCommand.isEnabled && next.skipBackwardCommand.isEnabled, "left as they were")
    }

    func testAPlayerThatIsDroppedGivesTheCommandsBack() {
        let center = MPRemoteCommandCenter.shared()
        autoreleasepool {
            let e = Player(options: PlayerOptions(mediaSession: true, sessionGoesBack: false))
            playing("h264.mkv", e)
            // The simulator decodes by itself, so there is no session and the app's own commands are used.
            if e.engine?.videoNowPlayingSession == nil { wait("refuses", 3) { !center.skipBackwardCommand.isEnabled } }
        }
        wait("given back", 5) { center.skipBackwardCommand.isEnabled && center.changePlaybackPositionCommand.isEnabled }
    }

    func testAv1AndSpeed() {
        let e = Player()
        defer { e.release() }
        e.setSpeed(2)
        playing("av1.mkv", e)
        XCTAssertEqual(e.snapshot.value.speed, 2)
        let from = e.snapshot.value.positionMs, at = Date()
        wait("goes on") { Date().timeIntervalSince(at) > 2 }
        XCTAssertGreaterThan(e.snapshot.value.positionMs - from, 3_000, "twice as fast")
    }
    #endif
}
#endif
