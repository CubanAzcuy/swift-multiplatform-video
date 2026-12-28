/*
 * Copyright 2026 The Android Open Source Project
 *
 * SPDX-License-Identifier: Apache-2.0
 */
// Modified for SwiftMultiplatform: a server for the player tests. It answers 404 and keeps the first lines of each request.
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

    init?() {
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
        DispatchQueue(label: "accept").async { [weak self] in
            while true {
                let c = accept(s, nil, nil)
                if c < 0 { break }
                self?.serve(c)
                close(c)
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
        let answer = Array("HTTP/1.1 404 Not Found\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)
        _ = answer.withUnsafeBytes { send(c, $0.baseAddress!, $0.count, 0) }
    }
}
#endif
