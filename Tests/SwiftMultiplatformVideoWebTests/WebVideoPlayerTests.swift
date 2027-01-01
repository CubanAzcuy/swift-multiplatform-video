import XCTest
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatformVideo

private final class FakeDriver: WebMediaDriver {
    var onEvent: ((WebMediaEvent) -> Void)?
    var calls: [String] = []
    var opened: WebMedia?
    var texts: [(url: String, headers: [String: String], done: (String?) -> Void)] = []

    func open(_ media: WebMedia) { opened = media; calls.append("open") }
    var switched: WebMedia?
    func switchTo(_ media: WebMedia) { switched = media; calls.append("switch") }
    func play() { calls.append("play") }
    func pause() { calls.append("pause") }
    func seek(toMs: Int64) { calls.append("seek \(toMs)") }
    func setSpeed(_ speed: Float) { calls.append("speed \(speed)") }
    func setMuted(_ muted: Bool) { calls.append("muted \(muted)") }
    func setVolume(_ volume: Float) { calls.append("volume \(volume)") }
    func setStatsWatched(_ on: Bool) { calls.append("stats \(on)") }
    func selectAudio(_ index: Int) { calls.append("audio \(index)") }
    func selectSubtitle(_ index: Int?) { calls.append("text \(index.map { String($0) } ?? "off")") }
    func fetchText(_ url: String, headers: [String: String], done: @escaping (String?) -> Void) { texts.append((url, headers, done)); calls.append("fetch") }
    /// The PGS file shown after each ask.
    var pictures: [String?] = []
    func showPictures(_ url: String?, headers: [String: String]) { pictures.append(url); pictureHeaders = headers }
    var pictureHeaders: [String: String] = [:]
    func setSession(title: String?, goesBack: Bool) { calls.append("session \(title ?? "-") \(goesBack)") }
    func setContentMode(_ mode: VideoContentMode) {}
    func setFullScreen(_ on: Bool) { calls.append("fullScreen \(on)") }
    func attach(_ host: String) {}
    func detach(_ host: String) {}
    func release() { calls.append("release") }

    func at(_ ms: Int64, paused: Bool = false, ready: Bool = true, waiting: Bool = false, ended: Bool = false) {
        var state = WebMediaState()
        state.positionMs = ms
        state.durationMs = 60_000
        state.paused = paused
        state.ready = ready
        state.waiting = waiting
        state.ended = ended
        onEvent?(.state(state))
    }
}

private let vtt = "WEBVTT\r\n\r\nNOTE made up\r\n\r\n1\r\n00:00:01.000 --> 00:00:02.500 line:80%\r\n<i>First</i> &amp; second\r\nline\r\n\r\n00:03.000 --> 00:04.000\r\n{\\an8}Later\r\n"

final class WebVideoPlayerTests: XCTestCase {
    private func made(_ options: PlayerOptions = PlayerOptions()) -> (WebVideoPlayer, FakeDriver) {
        let driver = FakeDriver()
        return (WebVideoPlayer(driver: driver, options: options), driver)
    }

    private func source(subtitle: Bool = false) -> MediaSource {
        MediaSource("https://media.example/v/master.m3u8?a=1", headers: ["Authorization": "made-up"], startPositionMs: 5000, title: "Lantern",
                    subtitles: subtitle ? [SubtitleFile("https://media.example/s.vtt", label: "sidecar-3")] : [])
    }

    func testStates() {
        let (player, driver) = made()
        player.open(source())
        XCTAssertEqual(player.snapshot.value.state, .buffering)
        XCTAssertEqual(player.snapshot.value.positionMs, 5000)
        XCTAssertEqual(driver.opened?.isHls, true)
        XCTAssertEqual(driver.opened?.headers, ["Authorization": "made-up"])
        driver.at(5000, ready: false)
        XCTAssertEqual(player.snapshot.value.state, .buffering)
        driver.at(5100)
        XCTAssertEqual(player.snapshot.value.state, .playing)
        driver.at(5200, waiting: true)
        XCTAssertEqual(player.snapshot.value.state, .buffering)
        driver.at(5200, paused: true, waiting: true)
        XCTAssertEqual(player.snapshot.value.state, .paused)
        driver.at(60_000, paused: true, ended: true)
        XCTAssertEqual(player.snapshot.value.state, .ended)
        player.seek(toMs: 90_000)
        XCTAssertEqual(player.snapshot.value.positionMs, 60_000)
        XCTAssertEqual(driver.calls.last, "seek 60000")
    }

    func testRefusedToStartByItself() {
        let (player, driver) = made()
        player.open(source())
        driver.onEvent?(.blocked)
        XCTAssertEqual(player.snapshot.value.state, .paused)
        XCTAssertTrue(player.snapshot.value.needsTap)
        driver.at(0, paused: true, ready: false)
        XCTAssertEqual(player.snapshot.value.state, .paused)
        driver.at(5000, paused: true)
        XCTAssertTrue(player.snapshot.value.needsTap)
        player.play()
        XCTAssertFalse(player.snapshot.value.needsTap)
        XCTAssertEqual(driver.calls.last, "play")
    }

    func testMutedForWantOfAClickItPlaysAndSaysSo() {
        let (player, driver) = made()
        player.open(source())
        driver.onEvent?(.soundRefused)
        driver.at(5000)
        XCTAssertEqual(player.snapshot.value.state, .playing)
        XCTAssertTrue(player.snapshot.value.needsTap && player.snapshot.value.isMuted)
        // The app asking it to play is not the click; the next source keeps the sign.
        player.play()
        player.open(source())
        XCTAssertTrue(player.snapshot.value.needsTap)
        player.setMuted(false)
        XCTAssertFalse(player.snapshot.value.needsTap || player.snapshot.value.isMuted)
    }

    func testWhatTheMouseIsDoingIsPassedOn() {
        let (player, driver) = made()
        player.open(source())
        driver.onEvent?(.pointer(.moving))
        XCTAssertEqual(player.snapshot.value.pointer, .moving)
        player.open(source())
        XCTAssertEqual(player.snapshot.value.pointer, .moving)
    }

    func testTroubleAndWhatTheStreamDoesArePassedOnUntilTheNextSource() {
        let (player, driver) = made()
        player.open(source())
        driver.onEvent?(.trouble(.server))
        var stats = PlaybackStats()
        stats.speed = 1.4
        driver.onEvent?(.stats(stats))
        XCTAssertEqual(player.snapshot.value.trouble, .server)
        XCTAssertEqual(player.snapshot.value.stats?.speed, 1.4)
        player.open(source())
        XCTAssertNil(player.snapshot.value.trouble)
        XCTAssertNil(player.snapshot.value.stats)
    }

    func testRoomIsSaidUntilTheStreamChanges() {
        let (player, driver) = made()
        player.open(source())
        XCTAssertNil(player.snapshot.value.roomBps)
        driver.onEvent?(.room(8_000_000))
        XCTAssertEqual(player.snapshot.value.roomBps, 8_000_000)
        player.open(source())
        XCTAssertNil(player.snapshot.value.roomBps)
    }

    func testSwitchingGoesOnWhereTheVideoIs() {
        let (player, driver) = made()
        player.open(source(subtitle: true))
        driver.at(9000)
        driver.onEvent?(.room(8_000_000))
        driver.onEvent?(.trouble(.network))
        var better = source(subtitle: true)
        better.url = "https://media.example/v/better.m3u8"
        player.switchTo(better)
        XCTAssertEqual(driver.switched?.url, better.url)
        XCTAssertEqual(driver.switched?.startMs, 9000)
        XCTAssertEqual(driver.switched?.isHls, true)
        XCTAssertEqual(driver.calls.filter { $0 == "open" }.count, 1)
        XCTAssertEqual(player.snapshot.value.state, .playing)
        XCTAssertNil(player.snapshot.value.roomBps)
        XCTAssertNil(player.snapshot.value.trouble)
        XCTAssertEqual(player.snapshot.value.tracks.filter(\.isSelected).map(\.id), ["sidecar:0"])
    }

    func testSwitchingWithNothingPlayingOpens() {
        let (player, driver) = made()
        player.switchTo(source())
        XCTAssertEqual(driver.opened?.startMs, 0)
        XCTAssertNil(driver.switched)
    }

    func testAnErrorStaysUntilTheNextSource() {
        let (player, driver) = made()
        player.open(source())
        driver.onEvent?(.failed("ERROR_CODE_IO_BAD_HTTP_STATUS"))
        driver.at(0, paused: true)
        XCTAssertEqual(player.snapshot.value.state, .failed("ERROR_CODE_IO_BAD_HTTP_STATUS"))
        player.open(source())
        XCTAssertEqual(player.snapshot.value.state, .buffering)
    }

    func testCueFiles() {
        XCTAssertEqual(subtitleCues(vtt), [TimedCue(startMs: 1000, endMs: 2500, text: "First & second\nline"),
                                           TimedCue(startMs: 3000, endMs: 4000, text: "Later")])
        XCTAssertEqual(subtitleCues("1\n00:00:01,500 --> 00:00:02,000\n<b>Bold</b>\n"), [TimedCue(startMs: 1500, endMs: 2000, text: "Bold")])
        XCTAssertEqual(subtitleCues("<html>not subtitles</html>"), [])
    }

    func testASubtitleFile() {
        let (player, driver) = made()
        player.open(source(subtitle: true))
        XCTAssertEqual(driver.texts.map(\.url), ["https://media.example/s.vtt"])
        XCTAssertEqual(driver.texts[0].headers, ["Authorization": "made-up"])
        XCTAssertEqual(player.snapshot.value.tracks.map(\.label), ["sidecar-3"])
        XCTAssertEqual(player.snapshot.value.tracks.first?.isSelected, true)
        driver.texts[0].done(vtt)
        driver.at(1200)
        XCTAssertEqual(player.snapshot.value.cues, [SubtitleCue("First & second\nline")])
        driver.at(2600)
        XCTAssertEqual(player.snapshot.value.cues, [])
        driver.at(3500)
        player.selectTrack(.subtitle, id: nil)
        XCTAssertEqual(player.snapshot.value.cues, [])
        player.selectTrack(.subtitle, id: "sidecar:0")
        XCTAssertEqual(player.snapshot.value.cues, [SubtitleCue("Later")])
        XCTAssertEqual(driver.texts.count, 1, "fetched once")
    }

    func testAFileOfPicturesIsThePagesToDraw() {
        let (player, driver) = made()
        let url = "https://media.example/s.pgssub"
        player.open(MediaSource("https://media.example/v/master.m3u8", headers: ["Authorization": "made-up"],
                                subtitles: [SubtitleFile(url, mimeType: "application/pgs", label: "sidecar-3")]))
        XCTAssertEqual(driver.pictures.last, url)
        XCTAssertEqual(driver.pictureHeaders, ["Authorization": "made-up"])
        XCTAssertTrue(driver.texts.isEmpty, "not fetched as text")
        XCTAssertEqual(player.snapshot.value.tracks.first?.isSelected, true)
        XCTAssertEqual(player.snapshot.value.cues, [])
        player.selectTrack(.subtitle, id: nil)
        XCTAssertEqual(driver.pictures.last, .some(nil))
        player.selectTrack(.subtitle, id: "sidecar:0")
        XCTAssertEqual(driver.pictures.last, url)
        player.open(source(subtitle: true))
        XCTAssertEqual(driver.pictures.last, .some(nil), "a text file takes the pictures away")
    }

    /// `open` drops what was being fetched for the source before, so the file is asked for after it.
    func testASubtitleFileIsAskedForAfterItsVideo() {
        let (player, driver) = made()
        player.open(source(subtitle: true))
        XCTAssertLessThan(driver.calls.firstIndex(of: "open") ?? .max, driver.calls.firstIndex(of: "fetch") ?? -1)
    }

    func testAFileThatComesLateIsDropped() {
        let (player, driver) = made()
        player.open(source(subtitle: true))
        player.open(source())
        driver.texts[0].done(vtt)
        driver.at(1200)
        XCTAssertEqual(player.snapshot.value.cues, [])
    }

    func testTracksOfTheStream() {
        let (player, driver) = made()
        player.open(source())
        driver.onEvent?(.audioTracks([WebMediaTrack(label: "English", language: "en", isSelected: true),
                                      WebMediaTrack(label: "Deutsch", language: "de", isSelected: false)]))
        driver.onEvent?(.subtitleTracks([WebMediaTrack(label: "English", language: "en", isSelected: false)]))
        XCTAssertEqual(player.snapshot.value.tracks.map(\.id), ["audio:0", "audio:1", "text:0"])
        player.selectTrack(.audio, id: "audio:1")
        XCTAssertEqual(driver.calls.last, "audio 1")
        player.selectTrack(.subtitle, id: "text:0")
        driver.onEvent?(.cues(["Hello"]))
        XCTAssertEqual(player.snapshot.value.cues, [SubtitleCue("Hello")])
        XCTAssertTrue(driver.calls.contains("text 0"))
    }

    func testMediaKeys() {
        let (player, driver) = made(PlayerOptions(mediaSession: true, sessionGoesBack: false))
        player.open(source())
        XCTAssertEqual(driver.calls.last, "session Lantern false")
        driver.at(20_000)
        driver.onEvent?(.command(.seekBy(ms: -10_000)))
        driver.onEvent?(.command(.seekTo(ms: 1000)))
        XCTAssertEqual(player.snapshot.value.positionMs, 20_000, "nothing outside goes back")
        driver.onEvent?(.command(.seekBy(ms: 10_000)))
        XCTAssertEqual(player.snapshot.value.positionMs, 30_000)
        driver.onEvent?(.command(.pause))
        XCTAssertEqual(driver.calls.last, "pause")
    }

    func testReleased() {
        let (player, driver) = made()
        player.open(source(subtitle: true))
        player.release()
        player.release()
        XCTAssertEqual(driver.calls.filter { $0 == "release" }.count, 1)
        XCTAssertNil(driver.onEvent)
        player.play()
        player.open(source())
        XCTAssertEqual(driver.calls.last, "release")
    }
}

/// A browser that plays the types with these codecs, smoothly unless named.
private struct MadeUpAbilities: WebMediaAbilities {
    var codecs: [String] = []
    var stutters: [String] = []
    var screenShowsHdr = false
    var audioChannels = 2
    func playsType(_ type: String) -> Bool { codecs.contains { type.contains($0) } }
    func playsSmoothly(_ question: WebVideoQuestion) async -> Bool { !stutters.contains { question.type.contains($0) } }
}

final class WebVideoSupportTests: XCTestCase {
    func testABrowserThatSaysNothingGetsH264AndAac() async {
        let support = await WebVideoSupport.asking(MadeUpAbilities(screenShowsHdr: true))
        XCTAssertEqual(support, WebVideoSupport(video: ["h264": 8], audio: ["aac"]))
    }

    func testWhatABrowserIsGivenFollowsFromWhatItAnswers() async {
        let codecs = ["avc1.64", "avc1.6e", "hvc1.1.", "hvc1.2.", "av01", "vp09", "mp4a.40", "ec-3", "flac"]
        let all = await WebVideoSupport.asking(MadeUpAbilities(codecs: codecs, screenShowsHdr: true, audioChannels: 8))
        XCTAssertEqual(all, WebVideoSupport(video: ["h264": 10, "hevc": 10, "av1": 10, "vp9": 10], audio: ["aac", "eac3", "flac"],
                                            audioChannels: 6, hdr10: true, hlg: true))
        // It can decode AV1 but not without dropping pictures, and 10-bit H.264 not at all.
        let some = await WebVideoSupport.asking(MadeUpAbilities(codecs: ["avc1.64", "hvc1.1.", "av01"], stutters: ["av01"],
                                                                screenShowsHdr: true))
        XCTAssertEqual(some, WebVideoSupport(video: ["h264": 8, "hevc": 8], audio: ["aac"]))
    }

    func testHdrNeedsTheScreenToo() async {
        let support = await WebVideoSupport.asking(MadeUpAbilities(codecs: ["hvc1.1.", "hvc1.2."]))
        XCTAssertEqual(support.video["hevc"], 10)
        XCTAssertFalse(support.hdr10 || support.hlg)
    }

    func testANumberTooBigForABrowsersIntIsKeptInside() {
        XCTAssertEqual(wholeNumber(8_800_000_000), 2_147_483_647)
        XCTAssertEqual(wholeNumber(.infinity), 2_147_483_647)
        XCTAssertEqual(wholeNumber(-.infinity), -2_147_483_648)
        XCTAssertEqual(wholeNumber(.nan), 0)
        XCTAssertEqual(wholeNumber(80_000_000), 80_000_000)
    }
}
