// The players of a list of videos.
import SwiftMultiplatformRuntime

/// Players for a list or grid of videos. A row that leaves hands its player to the next one: making one takes far longer than going
/// on with one, and a phone decodes only so many videos at a time. With `limit` players out, further rows wait for one.
/// A player no row wants is paused a second later.
public final class VideoPlayerPool {
    public let limit: Int
    private let make: () -> any VideoPlayerEngine
    private var all: [any VideoPlayerEngine] = []
    /// Not in a row now, the one used last at the end. They still play until their time is up.
    private var free: [(player: any VideoPlayerEngine, source: MediaSource?, pause: Task<Void, Never>)] = []
    private var waiting: [Ticket] = []
    private var closed = false
    /// Players in rows now.
    public let live = mutableStateOf(0)
    public var created: Int { all.count }

    public init(limit: Int = 6, make: @escaping () -> any VideoPlayerEngine) { self.limit = max(1, limit); self.make = make }

    /// One row's claim on a player; it has one from the start or as soon as another row gives one back.
    public final class Ticket: RememberObserver {
        public let player = mutableStateOf(Optional<any VideoPlayerEngine>.none, policy: neverEqualPolicy())
        let source: MediaSource
        fileprivate weak var pool: VideoPlayerPool?
        init(_ source: MediaSource) { self.source = source }
        public func onRemembered() {}
        public func onForgotten() { pool?.giveBack(self) }
        /// A pass that was thrown away, a cancelled prefetch of a lazy row for one.
        public func onAbandoned() { pool?.giveBack(self) }
    }

    public func take(_ source: MediaSource) -> Ticket {
        let t = Ticket(source)
        t.pool = self
        if !closed, !give(to: t) { waiting.append(t) }
        return t
    }
    public func giveBack(_ t: Ticket) {
        waiting.removeAll { $0 === t }
        guard !closed, let p = t.player.value else { return }     // after `release` its player is gone
        t.player.value = nil; live.value -= 1
        let pause = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if !Task.isCancelled { p.pause() }
        }
        free.append((p, t.source, pause))
        // The row that came last is the one in view.
        if let next = waiting.popLast(), !give(to: next) { waiting.append(next) }
    }
    private func give(to t: Ticket) -> Bool {
        // One that already plays this goes on where it is.
        let same = free.lastIndex { $0.source == t.source }
        if let i = same ?? free.indices.first {
            let f = free.remove(at: i)
            f.pause.cancel()
            if same == nil { f.player.open(t.source) } else { f.player.play() }
            t.player.value = f.player
        } else if all.count < limit {
            let p = make(); all.append(p); p.open(t.source)
            t.player.value = p
        } else { return false }
        live.value += 1
        return true
    }
    public func release() {
        closed = true
        free.forEach { $0.pause.cancel() }; free = []; waiting = []
        all.forEach { $0.release() }; all = []
    }
}

#if canImport(UIKit) || os(Android) || os(Linux)
import SwiftMultiplatform

/// The picture of `source`, played by one of the pool's players while this is in the composition. `placeholder` stands in until
/// it moves. Players are handed on, so whether it is `muted` is said here.
@Composable
public func PooledVideo(_ source: MediaSource, pool: VideoPlayerPool, modifier: Modifier = .empty, contentMode: VideoContentMode = .fill,
                        muted: Bool = true, placeholder: @escaping () -> Void = {}) {
    let ticket = remember(source, ObjectIdentifier(pool)) { pool.take(source) }
    // The position changes several times a second; only this is read here, or the row would be composed as often.
    let hasPicture = remember(ObjectIdentifier(ticket)) { derivedStateOf { (ticket.player.value?.snapshot.value.videoWidth ?? 0) > 0 } }
    Box(modifier) {
        if let player = ticket.player.value {
            SideEffect { if player.snapshot.value.isMuted != muted { player.setMuted(muted) } }
            VideoSurface(engine: player, modifier: Modifier.empty.fillMaxSize(), contentMode: contentMode)
            if !hasPicture.value { placeholder() }
        } else { placeholder() }
    }
}
#endif
