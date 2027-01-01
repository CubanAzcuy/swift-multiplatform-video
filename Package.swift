// swift-tools-version:6.1
import PackageDescription

// The neighbours come from GitHub, or from the folder SWIFT_MULTIPLATFORM_LOCAL, where each has its repo's name.
func library(_ repo: String) -> Package.Dependency {
    Context.environment["SWIFT_MULTIPLATFORM_LOCAL"].map { .package(path: "\($0)/\(repo)") } ?? .package(url: "https://github.com/CubanAzcuy/\(repo).git", branch: "main")
}
let core: (String) -> Target.Dependency = { .product(name: $0, package: "swift-multiplatform") }
// A web page has its own player, over swift-multiplatform-web. COMPOSE_PLATFORM=web also builds and tests its logic on a Mac.
let isWeb = Context.environment["COMPOSE_PLATFORM"] == "web"

let package = Package(
    name: "swift-multiplatform-video",
    // 17.4 and 14.4 are AetherEngine's.
    platforms: [.iOS("17.4"), .tvOS("17.4"), .macCatalyst("17.4"), .macOS("14.4")],
    products: [
        .library(name: "SwiftMultiplatformVideo", targets: ["SwiftMultiplatformVideo"]),
        // The controls for a television's remote, in Android TV's Material. Import it beside SwiftMultiplatformVideo.
        .library(name: "SwiftMultiplatformVideoTv", targets: ["SwiftMultiplatformVideoTv"]),
        // Linux's players, over the libmpv the user or the app brings. Import it beside SwiftMultiplatformVideo.
        .library(name: "SwiftMultiplatformVideoMpv", targets: ["SwiftMultiplatformVideoMpv"]),
    ],
    dependencies: [library("swift-multiplatform"), library("swift-multiplatform-player")],
    targets: [
        .target(name: "SwiftMultiplatformVideo", dependencies: [
            core("SwiftMultiplatform"), core("SwiftMultiplatformRuntime"),
            // Its controls: Material 3's on Android and Linux, Cupertino's on Apple.
            .product(name: "SwiftMultiplatformMaterial3", package: "swift-multiplatform", condition: .when(platforms: [.android, .linux])),
            .product(name: "SwiftMultiplatformCupertino", package: "swift-multiplatform", condition: .when(platforms: [.iOS, .tvOS, .macOS, .macCatalyst, .visionOS])),
            // For its Kotlin half with Media3, which both players use.
            .product(name: "SwiftMultiplatformPlayer", package: "swift-multiplatform-player", condition: .when(platforms: [.android])),
        ]),
        .target(name: "SwiftMultiplatformVideoMpv", dependencies: [
            "SwiftMultiplatformVideo", core("SwiftMultiplatform"), core("SwiftMultiplatformRuntime"),
            // libmpv's types only; a Mac has them for the tests.
            .target(name: "CMpv", condition: .when(platforms: [.linux, .macOS])),
        ], linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
        // mpv's own headers (ISC). Nothing links libmpv: it is loaded at run time.
        .target(name: "CMpv"),
        .target(name: "SwiftMultiplatformVideoTv", dependencies: ["SwiftMultiplatformVideo", core("SwiftMultiplatformTvMaterial"), core("SwiftMultiplatformRuntime")]),
        .testTarget(name: "SwiftMultiplatformVideoTvTests", dependencies: ["SwiftMultiplatformVideoTv", "SwiftMultiplatformVideo"]),
        .testTarget(name: "SwiftMultiplatformVideoTests", dependencies: ["SwiftMultiplatformVideo", "SwiftMultiplatformVideoMpv", core("SwiftMultiplatform"), core("SwiftMultiplatformRuntime"),
                                                                        .target(name: "CMpv", condition: .when(platforms: [.linux, .macOS]))],
                    resources: [.copy("Media")]),
    ],
    swiftLanguageModes: [.v5]
)

// AetherEngine, unmodified and by version (LGPL-3.0): the player on every Apple platform. Mac Catalyst needs 7.87. A Linux host
// neither fetches nor builds it, nor does `compose-android` (it sets COMPOSE_PLATFORM): it brings 900 MB of FFmpeg.
#if os(macOS)
if Context.environment["COMPOSE_PLATFORM"] != "android" && !isWeb {
    package.dependencies.append(.package(url: "https://github.com/superuser404notfound/AetherEngine", exact: "7.87.0"))
    package.targets[0].dependencies.append(.product(name: "AetherEngine", package: "AetherEngine", condition: .when(platforms: [.iOS, .tvOS, .macCatalyst, .visionOS])))
}
#endif

if isWeb {
    let web: (String) -> Target.Dependency = { .product(name: $0, package: "swift-multiplatform-web") }
    let javaScript: (String) -> Target.Dependency = { .product(name: $0, package: "JavaScriptKit", condition: .when(platforms: [.wasi])) }
    package.products = [
        .library(name: "SwiftMultiplatformVideo", targets: ["SwiftMultiplatformVideo"]),
        // The page's side of the player: the one module here that imports JavaScriptKit.
        .library(name: "SwiftMultiplatformVideoBrowser", targets: ["SwiftMultiplatformVideoBrowser"]),
        // `swift package web-video-page`: puts the player's scripts beside a build.
        .plugin(name: "WebVideoPage", targets: ["WebVideoPage"]),
    ]
    package.dependencies = [library("swift-multiplatform"), library("swift-multiplatform-web"),
                            .package(url: "https://github.com/swiftwasm/JavaScriptKit.git", .upToNextMinor(from: "0.65.0"))]
    package.targets = [
        // What every platform shares, and the web's player over the `WebMediaDriver` interface. No JavaScript.
        .target(name: "SwiftMultiplatformVideo", dependencies: [core("SwiftMultiplatformRuntime"), web("SwiftMultiplatformWeb")],
                exclude: ["AetherPlayerEngine.apple.swift", "AVPlayerEngine.apple.swift", "DeviceMedia.swift", "ExoPlayerEngine.android.swift",
                          "PlaybackStatsLogic.swift", "PlayerControls.swift", "PlayerIcons.swift",
                          "PlayerParts.apple.swift", "PlayerParts.material.swift", "Subtitles.swift", "VideoSurface.android.swift",
                          "VideoSurface.apple.swift", "VideoSurface.linux.swift"]),
        .target(name: "SwiftMultiplatformVideoBrowser", dependencies: ["SwiftMultiplatformVideo", core("SwiftMultiplatformRuntime"),
                                                                       javaScript("JavaScriptKit")]),
        .plugin(name: "WebVideoPage", capability: .command(
            intent: .custom(verb: "web-video-page", description: "Puts the video player's scripts beside what `js` built"),
            permissions: [.writeToPackageDirectory(reason: "writes the scripts into the build's output folder")])),
        .testTarget(name: "SwiftMultiplatformVideoWebTests", dependencies: ["SwiftMultiplatformVideo", core("SwiftMultiplatformRuntime")]),
        // The page that Tests/Web/run.ts drives in a browser.
        .executableTarget(name: "WebVideoTest", dependencies: ["SwiftMultiplatformVideoBrowser", web("SwiftMultiplatformWebBrowser"),
                                                              javaScript("JavaScriptKit"), core("SwiftMultiplatformRuntime")], path: "Tests/Web/app"),
    ]
    package.products.append(.executable(name: "WebVideoTest", targets: ["WebVideoTest"]))
} else {
    for target in package.targets where target.name == "SwiftMultiplatformVideo" { target.exclude.append("web") }
}
