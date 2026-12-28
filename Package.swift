// swift-tools-version:6.1
import PackageDescription

// The neighbours come from GitHub, or from the folder SWIFT_MULTIPLATFORM_LOCAL, where each has its repo's name.
func library(_ repo: String) -> Package.Dependency {
    Context.environment["SWIFT_MULTIPLATFORM_LOCAL"].map { .package(path: "\($0)/\(repo)") } ?? .package(url: "https://github.com/CubanAzcuy/\(repo).git", branch: "main")
}
let core: (String) -> Target.Dependency = { .product(name: $0, package: "swift-multiplatform") }

let package = Package(
    name: "swift-multiplatform-video",
    // 17.4 and 14.4 are AetherEngine's.
    platforms: [.iOS("17.4"), .tvOS("17.4"), .macCatalyst("17.4"), .macOS("14.4")],
    products: [
        .library(name: "SwiftMultiplatformVideo", targets: ["SwiftMultiplatformVideo"]),
        // The controls for a television's remote, in Android TV's Material. Import it beside SwiftMultiplatformVideo.
        .library(name: "SwiftMultiplatformVideoTv", targets: ["SwiftMultiplatformVideoTv"]),
    ],
    dependencies: [library("swift-multiplatform"), library("swift-multiplatform-player")],
    targets: [
        .target(name: "SwiftMultiplatformVideo", dependencies: [
            core("SwiftMultiplatform"), core("SwiftMultiplatformRuntime"),
            // For its Kotlin half with Media3, which both players use.
            .product(name: "SwiftMultiplatformPlayer", package: "swift-multiplatform-player", condition: .when(platforms: [.android])),
        ]),
        .target(name: "SwiftMultiplatformVideoTv", dependencies: ["SwiftMultiplatformVideo", core("SwiftMultiplatformTvMaterial"), core("SwiftMultiplatformRuntime")]),
        .testTarget(name: "SwiftMultiplatformVideoTvTests", dependencies: ["SwiftMultiplatformVideoTv", "SwiftMultiplatformVideo"]),
        .testTarget(name: "SwiftMultiplatformVideoTests", dependencies: ["SwiftMultiplatformVideo", core("SwiftMultiplatform"), core("SwiftMultiplatformRuntime")],
                    resources: [.copy("Media")]),
    ],
    swiftLanguageModes: [.v5]
)

// libmpv, the player on Linux, from the system (`apt install libmpv-dev`).
#if os(Linux)
package.targets.append(.systemLibrary(name: "CMpv", pkgConfig: "mpv", providers: [.apt(["libmpv-dev"])]))
package.targets[0].dependencies.append(.target(name: "CMpv", condition: .when(platforms: [.linux])))
#endif

// AetherEngine, unmodified and by version (LGPL-3.0): the player on every Apple platform. Mac Catalyst needs 7.87. A Linux host
// neither fetches nor builds it, nor does `compose-android` (it sets COMPOSE_PLATFORM): it brings 900 MB of FFmpeg.
#if os(macOS)
if Context.environment["COMPOSE_PLATFORM"] != "android" {
    package.dependencies.append(.package(url: "https://github.com/superuser404notfound/AetherEngine", exact: "7.87.0"))
    package.targets[0].dependencies.append(.product(name: "AetherEngine", package: "AetherEngine", condition: .when(platforms: [.iOS, .tvOS, .macCatalyst, .visionOS])))
}
#endif
