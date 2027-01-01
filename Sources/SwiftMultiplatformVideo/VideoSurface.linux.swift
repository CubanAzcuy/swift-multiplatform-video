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
// Modified for SwiftMultiplatform: on Linux a player's frames are drawn into the composition by Skia. The player is
// libmpv's, in SwiftMultiplatformVideoMpv.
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
    let player = engine as? any FrameVideoEngine
    let cache = remember(player.map { ObjectIdentifier($0) }, file: file, line: line, column: column) { FrameImage() }
    Canvas(modifier.clipToBounds().background(Color(0xFF000000)), file: file, line: line, column: column &+ 1) { scope in
        guard let player, player.frames.value > 0 else { return }
        player.setSurfaceSize(width: Int(scope.size.width * scope.density), height: Int(scope.size.height * scope.density))
        guard let f = player.frame(), let image = cache.of(f) else { return }
        let v = SubtitleLayout.picture(videoWidth: f.width, videoHeight: f.height, width: Double(scope.size.width), height: Double(scope.size.height), mode: contentMode)
        scope.drawImage(image, srcOffset: .zero, srcSize: CGSize(width: f.width, height: f.height),
                        dstOffset: CGPoint(x: v.x, y: v.y), dstSize: CGSize(width: v.width, height: v.height))
    }
}

/// For a cue that is a picture. (mpv draws its own into the video.)
func subtitleImage(_ bitmap: SubtitleBitmap) -> ImageBitmap? { bitmap.rgba.withUnsafeBytes { ImageBitmap(rgba: $0, width: bitmap.width, height: bitmap.height) } }
#endif
