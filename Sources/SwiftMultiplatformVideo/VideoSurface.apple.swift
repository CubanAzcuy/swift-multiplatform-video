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
// Modified for SwiftMultiplatform: what the two Apple engines share: the surface, picture in picture, addresses and subtitle pictures.
#if canImport(UIKit)
import AVKit
import SwiftMultiplatform
import SwiftMultiplatformRuntime
import UIKit

/// An engine that puts a view of its own into the surface.
protocol ApplePlayer: VideoPlayerEngine {
    func attach(_ surface: PlayerSurfaceView, contentMode: VideoContentMode)
    func detach(_ surface: PlayerSurfaceView)
}

/// The native view Compose lays out; the engine's view fills it.
final class PlayerSurfaceView: UIView {
    weak var player: (any ApplePlayer)?
    func show(_ view: UIView) {
        view.frame = bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(view)
    }
}

/// The picture, below what Compose draws, so controls can lie over it.
public func VideoSurface(engine: any VideoPlayerEngine, modifier: Modifier = .empty, contentMode: VideoContentMode = .fit,
                         file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let player = engine as? any ApplePlayer
    UIKitView(factory: { PlayerSurfaceView() }, modifier: modifier, update: { view in
        if view.player !== player { view.player?.detach(view); view.player = player }
        player?.attach(view, contentMode: contentMode)
    }, onRelease: { view in
        view.player?.detach(view)
    }, properties: UIKitInteropProperties(placedAsOverlay: false), file: file, line: line, column: column)
}

/// A player that lives as long as the place in the composition that asks for it.
public func rememberVideoPlayer(options: PlayerOptions = PlayerOptions(), file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> any VideoPlayerEngine {
    let engine = remember(AnyHashable(options), file: file, line: line, column: column) { makeApplePlayer(options) }
    DisposableEffect(ObjectIdentifier(engine), file: file, line: line, column: column &+ 1) { return { engine.release() } }
    return engine
}

/// Players for the videos of a list, released with the place in the composition that asks for them. For rows that play by themselves:
/// `PlayerOptions(loops: true, muted: true)`.
public func rememberVideoPlayerPool(limit: Int = 6, options: PlayerOptions = PlayerOptions(loops: true, muted: true),
                                    file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> VideoPlayerPool {
    let pool = remember(limit, AnyHashable(options), file: file, line: line, column: column) { VideoPlayerPool(limit: limit) { makeApplePlayer(options) } }
    DisposableEffect(ObjectIdentifier(pool), file: file, line: line, column: column &+ 1) { return { pool.release() } }
    return pool
}

private func makeApplePlayer(_ options: PlayerOptions) -> any VideoPlayerEngine {
    #if canImport(AetherEngine) && !targetEnvironment(macCatalyst)
    return AetherPlayerEngine(options: options)
    #else
    return AVPlayerEngine(options: options)
    #endif
}

/// `asset:` and a name in the app, a path, or an address.
func mediaURL(_ address: String) -> URL? {
    address.hasPrefix("asset:") ? Bundle.main.url(forResource: String(address.dropFirst(6)), withExtension: nil)
        : address.hasPrefix("/") ? URL(fileURLWithPath: address) : URL(string: address)
}

extension VideoContentMode {
    var gravity: AVLayerVideoGravity { self == .fit ? .resizeAspect : self == .fill ? .resizeAspectFill : .resize }
}

func subtitleImage(_ b: SubtitleBitmap) -> ImageBitmap? {
    guard b.width > 0, b.height > 0, b.rgba.count == b.width * b.height * 4, let data = CGDataProvider(data: Data(b.rgba) as CFData),
          let image = CGImage(width: b.width, height: b.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: b.width * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
    return ImageBitmap(cgImage: image)
}

/// The system's picture in picture around a controller. `changed` hears true as it starts and false when it is gone.
final class PictureInPicture: NSObject, AVPictureInPictureControllerDelegate {
    let controller: AVPictureInPictureController
    private let changed: (Bool) -> Void
    init?(_ controller: AVPictureInPictureController?, changed: @escaping (Bool) -> Void) {
        guard let controller else { return nil }
        self.controller = controller; self.changed = changed
        super.init()
        controller.delegate = self
        #if !os(tvOS)
        controller.canStartPictureInPictureAutomaticallyFromInline = true        // leaving the app while it plays, as on Android
        #endif
    }
    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) { changed(true) }
    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) { changed(true) }
    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) { changed(false) }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) { changed(false) }
    func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) { done(true) }
}
#endif
