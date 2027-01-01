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
// Modified for SwiftMultiplatform: the engine and its two threads against a made-up libmpv, a table of functions. No libmpv is needed.
#if os(Linux) || os(macOS)
import CMpv
import Foundation
import XCTest
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatformVideo
@testable import SwiftMultiplatformVideoMpv

/// What the table's functions do. They are C functions and capture nothing, so it is the one in `current`.
private final class FakeLibmpv: @unchecked Sendable {
    static var current = FakeLibmpv()
    private let lock = NSLock()
    let due = DispatchSemaphore(value: 0)
    private var events: [mpv_event] = []
    private var sentCommands: [[String]] = [], sentReplies: [UInt64] = [], destroys = 0, frees = 0
    /// The event handed out last; only the event thread touches it.
    let event = UnsafeMutablePointer<mpv_event>.allocate(capacity: 1)

    var commands: [[String]] { locked { sentCommands } }
    var replies: [UInt64] { locked { sentReplies } }
    var destroyed: Int { locked { destroys } }
    var freed: Int { locked { frees } }
    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    func sent(_ args: [String], _ reply: UInt64) { locked { sentCommands.append(args); sentReplies.append(reply) } }
    func destroy() { locked { destroys += 1 } }
    func free() { locked { frees += 1 } }
    func next() -> mpv_event { locked { events.isEmpty ? mpv_event() : events.removeFirst() } }

    // What an event points to is never freed: a test makes a handful.
    private func box<T>(_ value: T) -> UnsafeMutablePointer<T> {
        let p = UnsafeMutablePointer<T>.allocate(capacity: 1)
        p.initialize(to: value)
        return p
    }
    private func push<T>(_ id: mpv_event_id, _ data: T, reply: UInt64 = 0) {
        var e = mpv_event()
        e.event_id = id; e.reply_userdata = reply; e.data = UnsafeMutableRawPointer(box(data))
        locked { events.append(e) }
        due.signal()
    }
    func loadReply(_ generation: UInt64, entry: Int64) {
        var value = mpv_node()
        value.format = MPV_FORMAT_INT64; value.u.int64 = entry
        var list = mpv_node_list()
        list.num = 1; list.values = box(value); list.keys = box(Optional(strdup("playlist_entry_id")!))
        var result = mpv_node()
        result.format = MPV_FORMAT_NODE_MAP; result.u.list = box(list)
        var command = mpv_event_command()
        command.result = result
        push(MPV_EVENT_COMMAND_REPLY, command, reply: generation)
    }
    func startFile(_ entry: Int64) {
        var start = mpv_event_start_file()
        start.playlist_entry_id = entry
        push(MPV_EVENT_START_FILE, start)
    }
    func fileLoaded() { push(MPV_EVENT_FILE_LOADED, 0) }
    func endFile(_ entry: Int64, error: Int32) {
        var end = mpv_event_end_file()
        end.reason = MPV_END_FILE_REASON_ERROR; end.error = error; end.playlist_entry_id = entry
        push(MPV_EVENT_END_FILE, end)
    }
    private func property<T>(_ name: String, _ format: mpv_format, _ value: T) {
        var p = mpv_event_property()
        p.name = UnsafePointer(strdup(name)!); p.format = format; p.data = UnsafeMutableRawPointer(box(value))
        push(MPV_EVENT_PROPERTY_CHANGE, p)
    }
    func flag(_ name: String, _ on: Bool) { property(name, MPV_FORMAT_FLAG, Int32(on ? 1 : 0)) }
    func double(_ name: String, _ value: Double) { property(name, MPV_FORMAT_DOUBLE, value) }
    func whole(_ name: String, _ value: Int64) { property(name, MPV_FORMAT_INT64, value) }

    static var table: MpvAPI {
        MpvAPI(
            clientAPIVersion: { 2 << 16 },
            create: { OpaquePointer(bitPattern: 1) },
            initialize: { _ in 0 },
            terminateDestroy: { _ in FakeLibmpv.current.destroy() },
            setOptionString: { _, _, _ in 0 },
            commandAsync: { _, reply, args in
                var all: [String] = [], i = 0
                while let a = args![i] { all.append(String(cString: a)); i += 1 }
                FakeLibmpv.current.sent(all, reply)
                return 0
            },
            observeProperty: { _, _, _, _ in 0 },
            unobserveProperty: { _, _ in 0 },
            waitEvent: { _, _ in
                let fake = FakeLibmpv.current
                fake.due.wait()
                fake.event.pointee = fake.next()
                return fake.event
            },
            wakeup: { _ in FakeLibmpv.current.due.signal() },
            errorString: { _ in UnsafePointer(strdup("loading failed")) },
            renderContextCreate: { made, _, _ in made!.pointee = OpaquePointer(bitPattern: 2); return 0 },
            renderContextSetUpdateCallback: { _, _, _ in },
            renderContextUpdate: { _ in 0 },
            renderContextRender: { _, params in
                var size: UnsafeMutablePointer<Int32>?, stride = 0, pixels: UnsafeMutableRawPointer?, i = 0
                while params![i].type != MPV_RENDER_PARAM_INVALID {
                    let p = params![i]
                    if p.type == MPV_RENDER_PARAM_SW_SIZE { size = p.data!.assumingMemoryBound(to: Int32.self) }
                    if p.type == MPV_RENDER_PARAM_SW_STRIDE { stride = p.data!.load(as: Int.self) }
                    if p.type == MPV_RENDER_PARAM_SW_POINTER { pixels = p.data }
                    i += 1
                }
                memset(pixels!, 7, stride * Int(size![1]))
                return 0
            },
            renderContextFree: { _ in FakeLibmpv.current.free() })
    }
}

final class MpvLibraryTests: XCTestCase {
    private var fake: FakeLibmpv!, engine: MpvPlayerEngine!

    override func setUp() {
        fake = FakeLibmpv()
        FakeLibmpv.current = fake
        engine = MpvPlayerEngine(options: PlayerOptions(), api: FakeLibmpv.table)
    }
    /// Both threads end before the next test takes `current`.
    override func tearDown() {
        engine.release()
        wait("destroyed") { fake.destroyed == 1 }
        XCTAssertEqual(fake.freed, 1, "the renderer goes with it")
    }
    private func wait(_ what: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line, until ok: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while !ok() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(ok(), what(), file: file, line: line)
    }
    private var snapshot: PlaybackSnapshot { engine.snapshot.value }

    private func play() {
        engine.open(MediaSource("/a.mkv"))
        XCTAssertEqual(fake.commands.last, ["loadfile", "/a.mkv", "replace"])
        fake.loadReply(fake.replies.last!, entry: 3)
        fake.startFile(3); fake.fileLoaded()
        fake.flag("pause", false); fake.double("duration", 10)
        wait("plays: \(snapshot)") { snapshot.state == .playing && snapshot.durationMs == 10_000 }
    }

    func testEventsBecomeTheState() {
        play()
        fake.double("time-pos", 2.5)
        wait("the position: \(snapshot)") { snapshot.positionMs == 2_500 }
        fake.flag("pause", true)
        wait("paused: \(snapshot)") { snapshot.state == .paused }
        engine.play()
        XCTAssertEqual(fake.commands.last, ["set", "pause", "no"])
    }

    func testAnEndWithAnErrorFails() {
        play()
        fake.endFile(3, error: -13)
        wait("fails: \(snapshot)") { snapshot.state == .failed("It can't be played: loading failed.") }
    }

    func testAPictureIsHandedOver() {
        play()
        fake.whole("dwidth", 4); fake.whole("dheight", 2)
        wait("a picture of 4 by 2") { engine.frame()?.width == 4 && engine.frame()?.height == 2 }
        XCTAssertEqual(engine.frame()?.rgba.prefix(8), [7, 7, 7, 255, 7, 7, 7, 255])
        wait("the surface is told") { engine.frames.value > 0 }
    }
}

final class MpvMissingTests: XCTestCase {
    func testNoLibraryAndNoFunctionGiveNoTable() {
        XCTAssertNil(MpvAPI.load("libmpv-that-is-not-there.so"))
        XCTAssertNil(MpvAPI(symbols: { _ in nil }))
    }

    func testWithoutLibmpvThePlayerSaysSo() {
        let e = MpvPlayerEngine(options: PlayerOptions(), api: nil)
        XCTAssertEqual(e.snapshot.value.state, .failed(MpvPlayerEngine.unavailable))
        e.open(MediaSource("/a.mkv")); e.play(); e.seek(toMs: 5)
        XCTAssertEqual(e.snapshot.value.state, .failed(MpvPlayerEngine.unavailable))
        e.release()
    }
}
#endif
