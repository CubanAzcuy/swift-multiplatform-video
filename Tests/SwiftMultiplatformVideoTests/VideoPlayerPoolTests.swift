import SwiftMultiplatformRuntime
import XCTest
@testable import SwiftMultiplatformVideo

private final class FakeEngine: VideoPlayerEngine {
    let snapshot = mutableStateOf(PlaybackSnapshot())
    var log: [String] = []
    func open(_ s: MediaSource) { log.append("open \(s.url)") }
    func play() { log.append("play") }
    func pause() { log.append("pause") }
    func seek(toMs: Int64) {}
    func setSpeed(_ speed: Float) {}
    func setMuted(_ muted: Bool) {}
    func selectTrack(_ kind: TrackKind, id: String?) {}
    func release() { log.append("release") }
}

/// SplitMix64: the same scroll again from the same seed.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        return z ^ (z >> 27)
    }
}

@MainActor final class VideoPlayerPoolTests: XCTestCase {
    private var made: [FakeEngine] = []
    private func pool(_ limit: Int) -> VideoPlayerPool { made = []; return VideoPlayerPool(limit: limit) { let e = FakeEngine(); self.made.append(e); return e } }
    private func number(_ t: VideoPlayerPool.Ticket) -> Int? { t.player.value.flatMap { p in made.firstIndex { $0 === p } } }

    func testAHandOverMakesNoPlayerAndOpensTheNextVideo() {
        let p = pool(4), a = p.take(MediaSource("a"))
        p.giveBack(a)
        let b = p.take(MediaSource("b"))
        XCTAssertEqual(number(b), 0); XCTAssertEqual(made.count, 1); XCTAssertEqual(made[0].log, ["open a", "open b"]); XCTAssertEqual(p.live.value, 1)
    }
    func testAVideoThatComesBackGoesOnWithItsOwnPlayer() {
        let p = pool(4), a = p.take(MediaSource("a")), b = p.take(MediaSource("b"))
        p.giveBack(a); p.giveBack(b)
        XCTAssertEqual(number(p.take(MediaSource("b"))), 1)
        XCTAssertEqual(made[1].log, ["open b", "play"])
    }
    func testRowsOverTheLimitWaitAndTheLastOneComesFirst() {
        let p = pool(2), rows = ["a", "b", "c", "d"].map { p.take(MediaSource($0)) }
        XCTAssertEqual(rows.map { number($0) != nil }, [true, true, false, false])
        p.giveBack(rows[0])
        XCTAssertEqual(number(rows[3]), 0); XCTAssertNil(number(rows[2]))
        p.giveBack(rows[1])
        XCTAssertEqual(number(rows[2]), 1); XCTAssertEqual(made.count, 2); XCTAssertEqual(p.live.value, 2)
    }
    /// A lazy list composes rows before they are seen: they must not keep the players from the rows in view.
    func testARowInViewTakesThePlayerOfOneThatIsNot() {
        let p = pool(2), seen = p.take(MediaSource("a")), ahead = p.take(MediaSource("b")), next = p.take(MediaSource("c")), further = p.take(MediaSource("d"))
        p.setInView(seen, true)
        XCTAssertNotNil(number(ahead)); XCTAssertNil(number(next))
        p.setInView(next, true)
        XCTAssertEqual(number(next), 1); XCTAssertEqual(number(seen), 0); XCTAssertNil(number(ahead)); XCTAssertEqual(p.live.value, 2)
        p.setInView(ahead, true)
        XCTAssertNil(number(ahead), "both players are in rows in view")
        p.setInView(seen, false)
        XCTAssertEqual(number(ahead), 0); XCTAssertNil(number(seen)); XCTAssertNil(number(further))
        p.giveBack(next)
        XCTAssertEqual(number(further), 1, "nobody in view waits")
        XCTAssertEqual(made.count, 2)
    }
    func testAWaitingRowThatLeavesGetsNone() {
        let p = pool(1), a = p.take(MediaSource("a")), b = p.take(MediaSource("b"))
        p.giveBack(b); p.giveBack(a)
        XCTAssertNil(number(b)); XCTAssertEqual(p.live.value, 0)
    }
    func testAPlayerNobodyTakesIsPausedAndOneInUseIsNot() async throws {
        let p = pool(2), a = p.take(MediaSource("a")), b = p.take(MediaSource("b"))
        p.giveBack(a); p.giveBack(b)
        let again = p.take(MediaSource("a"))
        for _ in 0 ..< 500 where made[1].log.last != "pause" { try await Task.sleep(nanoseconds: 10_000_000) }      // after a second
        XCTAssertEqual(number(again), 0)
        XCTAssertFalse(made[0].log.contains("pause")); XCTAssertEqual(made[1].log.last, "pause")
    }
    func testARowThatLeavesAfterReleaseTouchesNothing() async throws {
        let p = pool(1), a = p.take(MediaSource("a"))
        p.release()
        p.giveBack(a)
        let late = p.take(MediaSource("b"))
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(made[0].log.last, "release")
        XCTAssertNil(number(late))
        XCTAssertEqual(made.count, 1)
    }
    func testAPoolOfNoneHasOne() {
        let p = pool(0)
        XCTAssertEqual(number(p.take(MediaSource("a"))), 0)
    }
    func testRandomScrollingNeverSharesOrLeaksAPlayer() {
        let seed = UInt64.random(in: .min ... .max)
        print("scrolling seed \(seed)")                     // run a failure again with it
        var rng = Seeded(state: seed)
        for _ in 0..<200 {
            let limit = Int.random(in: 1...5, using: &rng), p = pool(limit)
            var rows: [VideoPlayerPool.Ticket] = []
            for _ in 0..<60 {
                if rows.isEmpty || Bool.random(using: &rng) { rows.append(p.take(MediaSource("\(Int.random(in: 0..<6, using: &rng))"))) }
                else if Bool.random(using: &rng) { p.setInView(rows[Int.random(in: rows.indices, using: &rng)], Bool.random(using: &rng)) }
                else { p.giveBack(rows.remove(at: Int.random(in: rows.indices, using: &rng))) }
                let wants = rows.contains { $0.isInView && number($0) == nil }, spare = rows.contains { !$0.isInView && number($0) != nil }
                XCTAssertFalse(wants && spare, "a row in view waits while one out of view has a player")
                let used = rows.compactMap { number($0) }
                XCTAssertEqual(Set(used).count, used.count); XCTAssertEqual(used.count, min(limit, rows.count)); XCTAssertEqual(p.live.value, used.count)
                XCTAssertLessThanOrEqual(made.count, limit)
            }
            p.release()
            XCTAssertTrue(made.allSatisfy { $0.log.last == "release" })
        }
    }
}
