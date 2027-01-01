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
// Modified for SwiftMultiplatform: what the player hands over as subtitles, drawn over the video on every platform.
#if canImport(UIKit) || os(Android) || os(Linux)
#if canImport(CoreGraphics)
import CoreGraphics
#else
import SwiftMultiplatformFoundation
#endif
import SwiftMultiplatform
import SwiftMultiplatformRuntime
#if canImport(UIKit)
import SwiftMultiplatformCupertino
#else
import SwiftMultiplatformMaterial3
#endif

/// The subtitles that are text. Place it at the bottom of the video.
public func SubtitleOverlay(engine: any VideoPlayerEngine, modifier: Modifier = .empty, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let text = engine.snapshot.value.cues.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
    guard !text.isEmpty else { return }
    Text(text, modifier: modifier.background(Color(0xB0000000), shape: .rounded(4)).padding(horizontal: 8, vertical: 2), size: 16, color: .white, textAlign: .center)
}

/// The subtitles that are pictures, where they belong on the video. Lay it over the `VideoSurface`, at its size.
public func SubtitlePictures(engine: any VideoPlayerEngine, contentMode: VideoContentMode = .fit, modifier: Modifier = .empty,
                             file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let s = engine.snapshot.value
    let pictures = s.cues.compactMap(\.bitmap)
    guard !pictures.isEmpty else { return }
    let images = remember(pictures.map(\.id), file: file, line: line, column: column) { pictures.compactMap { b in subtitleImage(b).map { (b, $0) } } }
    Canvas(modifier, file: file, line: line, column: column &+ 1) { scope in
        let v = SubtitleLayout.picture(videoWidth: s.videoWidth, videoHeight: s.videoHeight, width: Double(scope.size.width), height: Double(scope.size.height), mode: contentMode)
        for (b, image) in images {
            scope.drawImage(image, srcOffset: .zero, srcSize: CGSize(width: b.width, height: b.height),
                            dstOffset: CGPoint(x: v.x + b.x * v.width, y: v.y + b.y * v.height),
                            dstSize: CGSize(width: b.displayWidth * v.width, height: b.displayHeight * v.height))
        }
    }
}
#endif
