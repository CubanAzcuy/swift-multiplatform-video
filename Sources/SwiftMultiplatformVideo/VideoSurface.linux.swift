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
// Modified for SwiftMultiplatform: Linux plays with libmpv; its frames are drawn into the composition by Skia.
#if os(Linux)
import SwiftMultiplatformFoundation
import SwiftMultiplatform
import SwiftMultiplatformRuntime

/// The image of the newest frame, made once for each.
private final class FrameImage {
    private var serial = -1, image: ImageBitmap?
    func of(_ f: VideoFrame) -> ImageBitmap? {
        if f.serial != serial {
            serial = f.serial
            image = f.rgba.withUnsafeBytes { ImageBitmap(rgba: $0, width: f.width, height: f.height, hasAlpha: false) }
        }
        return image
    }
}

/// The engine's picture. Unlike on the phones it is part of the composition: it can be faded, turned and clipped like anything else.
public func VideoSurface(engine: any VideoPlayerEngine, modifier: Modifier = .empty, contentMode: VideoContentMode = .fit,
                         file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let player = engine as? MpvEngine
    let cache = remember(player.map(ObjectIdentifier.init), file: file, line: line, column: column) { FrameImage() }
    Canvas(modifier.clipToBounds().background(Color(0xFF000000)), file: file, line: line, column: column &+ 1) { scope in
        guard let player, player.frames.value > 0 else { return }
        player.setSurfaceSize(width: Int(scope.size.width * scope.density), height: Int(scope.size.height * scope.density))
        guard let f = player.frame(), let image = cache.of(f) else { return }
        let v = SubtitleLayout.picture(videoWidth: f.width, videoHeight: f.height, width: Double(scope.size.width), height: Double(scope.size.height), mode: contentMode)
        scope.drawImage(image, srcOffset: .zero, srcSize: CGSize(width: f.width, height: f.height),
                        dstOffset: CGPoint(x: v.x, y: v.y), dstSize: CGSize(width: v.width, height: v.height))
    }
}

/// A player that lives as long as the place in the composition that asks for it.
public func rememberVideoPlayer(options: PlayerOptions = PlayerOptions(), file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> any VideoPlayerEngine {
    let engine = remember(AnyHashable(options), file: file, line: line, column: column) { MpvEngine(options: options) }
    DisposableEffect(ObjectIdentifier(engine), file: file, line: line, column: column &+ 1) { return { engine.release() } }
    return engine
}

/// Players for the videos of a list, released with the place in the composition that asks for them. For rows that play by themselves:
/// `PlayerOptions(loops: true, muted: true)`.
public func rememberVideoPlayerPool(limit: Int = 6, options: PlayerOptions = PlayerOptions(loops: true, muted: true),
                                    file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> VideoPlayerPool {
    let pool = remember(limit, AnyHashable(options), file: file, line: line, column: column) { VideoPlayerPool(limit: limit) { MpvEngine(options: options) } }
    DisposableEffect(ObjectIdentifier(pool), file: file, line: line, column: column &+ 1) { return { pool.release() } }
    return pool
}

/// For a cue that is a picture. (mpv draws its own into the video.)
func subtitleImage(_ bitmap: SubtitleBitmap) -> ImageBitmap? { bitmap.rgba.withUnsafeBytes { ImageBitmap(rgba: $0, width: bitmap.width, height: bitmap.height) } }
#endif
