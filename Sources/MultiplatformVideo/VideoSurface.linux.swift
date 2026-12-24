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
// Modified for MetalCompose: Linux has no player yet (libmpv is to come); a black box holds the picture's place.
#if os(Linux)
import ComposeFoundation
import MetalCompose
import MetalComposeRuntime

public func VideoSurface(engine: any VideoPlayerEngine, modifier: Modifier = .empty, contentMode: VideoContentMode = .fit,
                         file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    Box(modifier.background(Color(0xFF000000)), file: file, line: line, column: column) {}
}

private final class UnavailablePlayer: VideoPlayerEngine {
    let snapshot = mutableStateOf(PlaybackSnapshot())
    func open(_ source: MediaSource) { snapshot.value.state = .failed("There is no video player on Linux yet.") }
    func play() {}
    func pause() {}
    func seek(toMs: Int64) {}
    func setSpeed(_ speed: Float) {}
    func selectTrack(_ kind: TrackKind, id: String?) {}
    func release() {}
}
public func rememberVideoPlayer(options: PlayerOptions = PlayerOptions(), file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> any VideoPlayerEngine {
    remember(file: file, line: line, column: column) { UnavailablePlayer() }
}

/// There is no player here yet.
func subtitleImage(_ bitmap: SubtitleBitmap) -> ImageBitmap? { nil }
#endif
