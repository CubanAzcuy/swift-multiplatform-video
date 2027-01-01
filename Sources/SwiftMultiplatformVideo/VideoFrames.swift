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
// Modified for SwiftMultiplatform: a player whose pictures Compose draws itself, as libmpv's on Linux. `VideoSurface` there draws any of them.
import SwiftMultiplatformRuntime

/// A decoded picture: `width * height * 4` bytes, red green blue and an unused 255.
public struct VideoFrame: Sendable {
    /// Tells one picture from the next.
    public let serial: Int
    public let width: Int, height: Int
    public let rgba: [UInt8]
    public init(serial: Int, width: Int, height: Int, rgba: [UInt8]) {
        self.serial = serial; self.width = width; self.height = height; self.rgba = rgba
    }
}

public protocol FrameVideoEngine: VideoPlayerEngine {
    /// Counts the pictures: a surface that reads it is drawn again for each.
    var frames: MutableState<Int> { get }
    /// The pixels of the surface that shows the picture: frames are not rendered larger than that.
    func setSurfaceSize(width: Int, height: Int)
    /// The newest picture, or nil before the first one.
    func frame() -> VideoFrame?
}
