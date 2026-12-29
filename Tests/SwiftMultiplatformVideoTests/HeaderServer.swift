/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Modified for SwiftMultiplatform: a server for the player tests. It keeps the first lines of each request and answers 404, or with what `answer` has for the path.
#if canImport(UIKit) || os(Android)
import XCTest
#if os(Android)
import Android
#else
import Darwin
#endif

final class HeaderServer: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32, lock = NSLock()
    private var seen: [String] = []
    /// The requests so far, each with its headers.
    var requests: [String] { lock.withLock { seen } }

    private let answer: @Sendable (String) -> (type: String, body: [UInt8])?

    init?(answer: @escaping @Sendable (String) -> (type: String, body: [UInt8])? = { _ in nil }) {
        self.answer = answer
        signal(SIGPIPE, SIG_IGN)
        let s = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, length) == 0 && listen(s, 16) == 0 && getsockname(s, $0, &length) == 0 }
        }
        guard ok else { return nil }
        port = UInt16(bigEndian: a.sin_port)
        fd = s
        let each = DispatchQueue(label: "serve", attributes: .concurrent)
        DispatchQueue(label: "accept").async { [weak self] in
            while true {
                let c = accept(s, nil, nil)
                if c < 0 { break }
                each.async { [weak self] in self?.serve(c); close(c) }
            }
        }
    }
    func stop() { shutdown(fd, 2); close(fd) }

    private func serve(_ c: Int32) {
        var text = "", buffer = [UInt8](repeating: 0, count: 4096)
        while !text.hasSuffix("\r\n\r\n") {
            let n = recv(c, &buffer, buffer.count, 0)
            if n <= 0 { return }
            text += String(decoding: buffer[..<n], as: UTF8.self)
        }
        lock.withLock { seen.append(text) }
        let path = text.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let found = answer(path)
        let head = found.map { "200 OK\r\nContent-Type: \($0.type)\r\nCache-Control: no-cache" } ?? "404 Not Found"
        var bytes = Array("HTTP/1.1 \(head)\r\nConnection: close\r\nContent-Length: \(found?.body.count ?? 0)\r\n\r\n".utf8)
        if !text.hasPrefix("HEAD") { bytes += found?.body ?? [] }
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { send(c, $0.baseAddress! + sent, $0.count - sent, 0) }
            if n <= 0 { return }
            sent += n
        }
    }
}

/// A live HLS stream: every second one more of the segments `0.ts`... joins the list, which never says it has ended.
struct LiveStream: Sendable {
    let start = LiveStream.now
    let segments: [[UInt8]]
    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    func answer(_ path: String) -> (type: String, body: [UInt8])? {
        if path == "/live.m3u8" {
            let last = min(segments.count, 5 + Int(LiveStream.now - start)), first = max(0, last - 5)
            let list = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:1\n#EXT-X-MEDIA-SEQUENCE:\(first)\n" + (first..<last).map { "#EXTINF:1.0,\n\($0).ts\n" }.joined()
            return ("application/vnd.apple.mpegurl", Array(list.utf8))
        }
        guard path.hasSuffix(".ts"), let i = Int(path.dropFirst().dropLast(3)), segments.indices.contains(i) else { return nil }
        return ("video/mp2t", segments[i])
    }
}
#endif
