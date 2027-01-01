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
// Modified for SwiftMultiplatform: the players of a Linux app, libmpv's. An app chooses them by importing this module.
#if os(Linux)
import SwiftMultiplatform
import SwiftMultiplatformRuntime
import SwiftMultiplatformVideo

/// A player that lives as long as the place in the composition that asks for it.
public func rememberVideoPlayer(options: PlayerOptions = PlayerOptions(), file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> any VideoPlayerEngine {
    let engine = remember(AnyHashable(options), file: file, line: line, column: column) { MpvPlayerEngine(options: options) }
    DisposableEffect(ObjectIdentifier(engine), file: file, line: line, column: column &+ 1) { return { engine.release() } }
    return engine
}

/// Players for the videos of a list, released with the place in the composition that asks for them. For rows that play by themselves:
/// `PlayerOptions(loops: true, muted: true)`.
public func rememberVideoPlayerPool(limit: Int = 6, options: PlayerOptions = PlayerOptions(loops: true, muted: true),
                                    file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> VideoPlayerPool {
    let pool = remember(limit, AnyHashable(options), file: file, line: line, column: column) { VideoPlayerPool(limit: limit) { MpvPlayerEngine(options: options) } }
    DisposableEffect(ObjectIdentifier(pool), file: file, line: line, column: column &+ 1) { return { pool.release() } }
    return pool
}
#endif
