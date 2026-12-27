import SwiftMultiplatformTvMaterial

/// Android calls this when the app starts.
@_cdecl("compose_main")
public func composeMain() {
    ComposeApp.setContent { TvPlayerApp() }
}
