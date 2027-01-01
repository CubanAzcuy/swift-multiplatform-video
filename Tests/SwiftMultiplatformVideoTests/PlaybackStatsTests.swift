import XCTest
@testable import SwiftMultiplatformVideo
@testable import SwiftMultiplatformVideoMpv

/// What the native players' readings mean, and the pauses by one rule: made-up readings, on every machine.
final class PlaybackStatsTests: XCTestCase {
    /// Plays for ten seconds, then runs dry with `ahead` loaded and goes on two seconds later.
    private func stall(ahead: Double) -> PlaybackPauseLog {
        var log = PlaybackPauseLog()
        log.opened(now: 0)
        for second in 0..<10 { log.follow(.playing, position: Double(second), ahead: 20, now: Double(second)) }
        log.follow(.buffering, position: 9, ahead: ahead, now: 10)
        log.follow(.playing, position: 9, ahead: 5, now: 12)
        return log
    }

    func testAPauseSaysWhereHowLongAndWhatWasLoadedBefore() {
        let pause = stall(ahead: 0).pauses[0]
        XCTAssertEqual(pause.atSeconds, 9)
        XCTAssertEqual(pause.lengthMs, 2000)
        XCTAssertEqual(pause.aheadBeforeSeconds, 20)
        XCTAssertEqual(pause.waitedFor, .data)
    }

    func testWithASecondLoadedTheDecoderWasSlow() {
        XCTAssertEqual(stall(ahead: 3).pauses[0].waitedFor, .decoder)
    }

    func testTheStartAndASeekAreNoPauses() {
        var log = PlaybackPauseLog()
        log.opened(now: 0)
        log.follow(.buffering, position: 0, ahead: 0, now: 0)
        log.follow(.playing, position: 0, ahead: 10, now: 1)
        log.sought(now: 2)
        log.follow(.buffering, position: 600, ahead: 0, now: 2.5)
        XCTAssertEqual(log.pauses, [])
        // A seek from the system's controls: the place jumps.
        log.follow(.playing, position: 600, ahead: 10, now: 10)
        log.follow(.buffering, position: 1200, ahead: 0, now: 10.2)
        XCTAssertEqual(log.pauses, [])
    }

    func testAPauseOfTheUsersEndsAStallAndThePausesOutlastTheStream() {
        var log = PlaybackPauseLog()
        log.follow(.playing, position: 1, ahead: 10, now: 0)
        log.follow(.buffering, position: 2, ahead: 0, now: 1)
        XCTAssertNil(log.pauses[0].lengthMs)
        log.follow(.paused, position: 2, ahead: 0, now: 4)
        XCTAssertEqual(log.pauses[0].lengthMs, 3000)
        log.opened(now: 5)
        XCTAssertEqual(log.pauses.count, 1)
    }

    func testMedia3sLinesBecomeStats() {
        let text = "dropped\t2\nrendered\t98\nbandwidth\t40000000\nloadMs\t500\nmediaMs\t6000\nopenRequests\t1\nvideoBitrate\t8000000\n"
            + "videoMime\tvideo/hevc\naudioCodecs\tmp4a.40.2\ndecoder\tc2.android.hevc.decoder\nhardware\t0\nerrors\t0\n"
        let stats = ExoStats.stats(text, base: PlaybackStats())
        XCTAssertEqual(stats.frames, 100)
        XCTAssertEqual(stats.droppedFrames, 2)
        XCTAssertEqual(stats.arrivalBitrate, 40_000_000)
        XCTAssertEqual(stats.speed, 12)
        XCTAssertEqual(stats.videoCodec, "hevc")
        XCTAssertEqual(stats.audioCodec, "mp4a.40.2")
        XCTAssertEqual(stats.decoder, "c2.android.hevc.decoder, software")
        XCTAssertEqual(stats.bitrate, 8_000_000)
        XCTAssertNil(stats.waitMs)
    }

    func testWhatAnOlderKotlinHalfDoesNotSayIsNotKnown() {
        let stats = ExoStats.stats("", base: PlaybackStats())
        XCTAssertNil(stats.frames)
        XCTAssertNil(stats.droppedFrames)
        XCTAssertNil(stats.decoder)
        XCTAssertNil(stats.arrivalBitrate)
        XCTAssertNil(stats.openRequests)
    }

    func testTheAccessLog() {
        let reading = AccessLogReading(observedBitrate: 30_000_000, indicatedBitrate: 10_000_000, droppedFrames: [3, -1, 4], errors: 1, keepsUp: true,
                                       videoFormat: 0x68766331, audioFormat: 0x61616320)
        let stats = reading.stats(base: PlaybackStats())
        XCTAssertEqual(stats.speed, 3)
        XCTAssertEqual(stats.droppedFrames, 7)
        XCTAssertEqual(stats.videoCodec, "hvc1")
        XCTAssertEqual(stats.audioCodec, "aac")
        XCTAssertEqual(stats.loadErrors, 1)
        XCTAssertNil(stats.frames)
        XCTAssertNil(stats.decoder)
        // A file played as it is has no log.
        let none = AccessLogReading(observedBitrate: -1, indicatedBitrate: -1).stats(base: PlaybackStats())
        XCTAssertNil(none.arrivalBitrate)
        XCTAssertNil(none.droppedFrames)
        XCTAssertEqual(none.bitrate, 0)
    }

    func testAetherEnginesDecoderLabel() {
        XCTAssertEqual(AetherReading.decoder("VideoToolbox HEVC (HW)"), "VideoToolbox, hardware")
        XCTAssertEqual(AetherReading.decoder("dav1d AV1 (SW)"), "dav1d, software")
        XCTAssertNil(AetherReading.decoder(nil))
        let stats = AetherReading(throughputMbps: 25, droppedFrames: 0).stats(base: PlaybackStats())
        XCTAssertEqual(stats.arrivalBitrate, 25_000_000)
        XCTAssertEqual(stats.droppedFrames, 0)
    }

    func testMpvsProperties() {
        var reading = MpvStatsReading()
        XCTAssertNil(reading.stats(base: PlaybackStats()).droppedFrames)
        reading.cacheSeconds = 12; reading.bytesPerSecond = 1_000_000; reading.droppedFrames = 2; reading.decoderDroppedFrames = 1; reading.hardwareDecoder = "no"
        let stats = reading.stats(base: PlaybackStats())
        XCTAssertEqual(stats.loadedSeconds, 12)
        XCTAssertEqual(stats.arrivalBitrate, 8_000_000)
        XCTAssertEqual(stats.droppedFrames, 3)
        XCTAssertEqual(stats.decoder, "software")
        XCTAssertEqual(MpvStatsReading.decoder("vaapi"), "vaapi, hardware")
    }

    func testMpvIsAskedForItsNumbersOnlyWhileTheyAreWatched() {
        XCTAssertTrue(Set(MpvStatsReading.properties).isDisjoint(with: MpvSession.observed))
    }
}
