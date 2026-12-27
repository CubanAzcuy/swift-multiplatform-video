// The players of a list of videos.
import SwiftMultiplatformRuntime

/// Players for a list or grid of videos. A row that leaves hands its player to the next one: making one takes far longer than going
/// on with one, and a phone decodes only so many videos at a time. With `limit` players out, further rows wait for one. Rows in view
/// come first: a lazy list composes rows before they are seen, and such a row gives its player up to one that is.
/// A player no row wants is paused a second later.
public final class VideoPlayerPool {
    public let limit: Int
    private let make: () -> any VideoPlayerEngine
    private var all: [any VideoPlayerEngine] = []
    /// Not in a row now, the one used last at the end. They still play until their time is up.
    private var free: [(player: any VideoPlayerEngine, source: MediaSource?, pause: Task<Void, Never>)] = []
    /// The one that came, or came into view, last at the end.
    private var waiting: [Ticket] = []
    /// Tickets with a player whose rows are not in view, the one that has waited longest first.
    private var unseen: [Ticket] = []
    private var closed = false
    /// Players in rows now.
    public let live = mutableStateOf(0)
    public var created: Int { all.count }

    public init(limit: Int = 6, make: @escaping () -> any VideoPlayerEngine) { self.limit = max(1, limit); self.make = make }

    /// One row's claim on a player; it has one from the start or as soon as another row gives one back.
    public final class Ticket: RememberObserver {
        public let player = mutableStateOf(Optional<any VideoPlayerEngine>.none, policy: neverEqualPolicy())
        let source: MediaSource
        fileprivate(set) var isInView = false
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
        if !closed { if give(to: t) { unseen.append(t) } else { waiting.append(t) } }
        return t
    }
    /// Whether the row of `t` is in view now. One that comes into view and has no player gets that of a row that is not.
    public func setInView(_ t: Ticket, _ inView: Bool) {
        guard !closed, t.isInView != inView else { return }
        t.isInView = inView
        unseen.removeAll { $0 === t }
        guard inView else {
            if t.player.value != nil { unseen.append(t); serveRowsInView() }
            return
        }
        if t.player.value == nil, let i = waiting.firstIndex(where: { $0 === t }) {
            waiting.append(waiting.remove(at: i))
            serveRowsInView()
        }
    }
    /// Rows in view that wait get the players of rows that are not.
    private func serveRowsInView() {
        while let i = waiting.lastIndex(where: { $0.isInView }), !unseen.isEmpty {
            let next = waiting.remove(at: i), from = unseen.removeFirst()
            letGo(from)
            _ = give(to: next)
            waiting.insert(from, at: 0)
        }
    }
    public func giveBack(_ t: Ticket) {
        waiting.removeAll { $0 === t }; unseen.removeAll { $0 === t }
        guard !closed, t.player.value != nil else { return }     // after `release` its player is gone
        letGo(t)
        guard let i = waiting.lastIndex(where: { $0.isInView }) ?? waiting.indices.last else { return }
        let next = waiting.remove(at: i)
        if !give(to: next) { waiting.append(next) } else if !next.isInView { unseen.append(next) }
    }
    private func letGo(_ t: Ticket) {
        guard let p = t.player.value else { return }
        t.player.value = nil; live.value -= 1
        let pause = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if !Task.isCancelled { p.pause() }
        }
        free.append((p, t.source, pause))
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
        free.forEach { $0.pause.cancel() }; free = []; waiting = []; unseen = []
        all.forEach { $0.release() }; all = []
    }
}

#if canImport(UIKit) || os(Android) || os(Linux)
import SwiftMultiplatform

private final class InView { var now = false }

/// The picture of `source`, played by one of the pool's players while this is in the composition. `placeholder` stands in until
/// it moves. Players are handed on, so whether it is `muted` is said here. `overlay` lies over the picture and gets the player, for
/// controls. As movable content it goes from a list to a page of its own with its player and without a stop.
@Composable
public func PooledVideo(_ source: MediaSource, pool: VideoPlayerPool, modifier: Modifier = .empty, contentMode: VideoContentMode = .fill,
                        muted: Bool = true, placeholder: @escaping () -> Void = {},
                        overlay: @escaping (any VideoPlayerEngine) -> Void = { _ in }) {
    let ticket = remember(source, ObjectIdentifier(pool)) { pool.take(source) }
    // The position changes several times a second; only this is read here, or the row would be composed as often.
    let hasPicture = remember(ObjectIdentifier(ticket)) { derivedStateOf { (ticket.player.value?.snapshot.value.videoWidth ?? 0) > 0 } }
    let inView = remember { InView() }
    SideEffect { pool.setInView(ticket, inView.now) }      // another source in a row that is in view already
    Box(modifier.onVisibilityChanged(minFractionVisible: 0) { inView.now = $0; pool.setInView(ticket, $0) }) {
        if let player = ticket.player.value {
            SideEffect { if player.snapshot.value.isMuted != muted { player.setMuted(muted) } }
            VideoSurface(engine: player, modifier: Modifier.empty.fillMaxSize(), contentMode: contentMode)
            if !hasPicture.value { placeholder() }
            overlay(player)
        } else { placeholder() }
    }
}
#endif
