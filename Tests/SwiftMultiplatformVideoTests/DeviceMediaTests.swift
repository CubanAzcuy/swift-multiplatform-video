import XCTest
@testable import SwiftMultiplatformVideo

final class DeviceMediaTests: XCTestCase {
    func testLines() {
        let m = DeviceMedia(lines: """
            decoder\tOMX.google.hevc.decoder\tvideo/hevc\t0\t4096\t4096\t0\t1:1048576
            decoder\tOMX.Nvidia.h265.decode\tvideo/hevc\t1\t3840\t2160\t0\t1:2097152,2:2097152,x
            decoder\tOMX.google.aac.decoder\taudio/mp4a-latm\t0\t0\t0\t8\t
            pass\taudio/ac3
            pass\taudio/true-hd
            hdr\thdr10
            hdr\tsomething new
            memory\t192
            a line of a later version
            """)
        XCTAssertEqual(m.decoders.count, 3)
        let best = m.videoDecoder(for: "video/hevc")
        XCTAssertEqual(best?.name, "OMX.Nvidia.h265.decode", "hardware goes before size")
        XCTAssertEqual(best?.maxHeight, 2160)
        XCTAssertEqual(best?.profiles, [.init(profile: 1, maxLevel: 2097152), .init(profile: 2, maxLevel: 2097152)])
        XCTAssertNil(m.videoDecoder(for: "video/av01")); XCTAssertNil(m.videoDecoder(for: "audio/mp4a-latm"))
        XCTAssertEqual(m.decoders[2].maxChannels, 8); XCTAssertEqual(m.decoders[2].profiles, [])
        XCTAssertEqual(m.audioPassThrough, ["audio/ac3", "audio/true-hd"]); XCTAssertEqual(m.hdr, [.hdr10]); XCTAssertEqual(m.appMemoryMB, 192)
    }
    func testNothingIsKnownWithoutAnAnswer() { XCTAssertEqual(DeviceMedia(lines: "").decoders, []) }
}
