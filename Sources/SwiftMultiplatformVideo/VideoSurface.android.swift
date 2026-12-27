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
// Modified for SwiftMultiplatform: a SurfaceView below the Compose content, seen through the hole it punches, as AndroidExternalSurface.
#if os(Android) // Android only
import SwiftMultiplatformFoundation
import SwiftMultiplatform
import SwiftMultiplatformRuntime

/// The engine's picture. It can be clipped to rectangles but not faded or turned; what Compose draws after it lies over it.
public func VideoSurface(engine: any VideoPlayerEngine, modifier: Modifier = .empty, contentMode: VideoContentMode = .fit,
                         file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let player = engine as? ExoPlayerEngine
    AndroidView(factory: { context in JavaObject("dev.swiftmultiplatform.player.PlayerSurface", .object(context)) ?? JavaObject("android.view.View", .object(context))! },
                modifier: modifier, onRelease: { $0.call("attach", nil) },
                update: { view in if let p = player?.player { view.call("attach", .object(p)); view.call("setContentMode", .int(Int32(contentMode.rawValue))) } },
                file: file, line: line, column: column)
}

/// Android made the picture already.
func subtitleImage(_ bitmap: SubtitleBitmap) -> ImageBitmap? { SubtitleImages.image(bitmap.id) }
#endif
