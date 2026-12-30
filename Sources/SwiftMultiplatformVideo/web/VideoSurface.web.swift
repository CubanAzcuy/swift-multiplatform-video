import SwiftMultiplatformRuntime
import SwiftMultiplatformWeb

/// The names of the places a video can be put, one for each surface on the page.
private final class SurfaceName {
    nonisolated(unsafe) static var last = 0
    let name: String
    init() {
        Self.last += 1
        name = "smw-video-\(Self.last)"
    }
}

/// The picture, below what is drawn after it, so controls can lie over it.
public func VideoSurface(engine: any VideoPlayerEngine, modifier: Modifier = .empty, contentMode: VideoContentMode = .fit,
                         file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let player = engine as? WebVideoPlayer
    let surface = remember(file: file, line: line, column: column) { SurfaceName() }
    DisposableEffect(player.map(ObjectIdentifier.init), file: file, line: line, column: column &+ 1) {
        player?.driver.attach(surface.name)
        return { player?.driver.detach(surface.name) }
    }
    SideEffect { player?.driver.setContentMode(contentMode) }
    // The name is on an element of its own, which no test tag of the app's can take over.
    Box(modifier.clipToBounds().background(Color(0xFF000000)), file: file, line: line, column: column &+ 2) {
        Box(Modifier.fillMaxSize().testTag(surface.name)) {}
    }
}
