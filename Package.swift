// swift-tools-version:6.1
import PackageDescription

// Where MetalCompose is: next to this package, or where METALCOMPOSE_PATH says.
let metalCompose = Context.environment["METALCOMPOSE_PATH"] ?? "../MetalCompose/MetalCompose"
let core: (String) -> Target.Dependency = { .product(name: $0, package: "MetalCompose") }

let package = Package(
    name: "swift-multiplatform-video",
    // 17.4 and 14.4 are AetherEngine's.
    platforms: [.iOS("17.4"), .tvOS("17.4"), .macCatalyst("17.4"), .macOS("14.4")],
    products: [.library(name: "MultiplatformVideo", targets: ["MultiplatformVideo"])],
    dependencies: [.package(name: "MetalCompose", path: metalCompose)],
    targets: [
        .target(name: "MultiplatformVideo", dependencies: [
            core("MetalCompose"), core("MetalComposeRuntime"),
        ]),
        .testTarget(name: "MultiplatformVideoTests", dependencies: ["MultiplatformVideo", core("MetalCompose"), core("MetalComposeRuntime")],
                    resources: [.copy("Media")]),
    ],
    swiftLanguageModes: [.v5]
)

// libmpv, the player on Linux, from the system (`apt install libmpv-dev`).
#if os(Linux)
package.targets.append(.systemLibrary(name: "CMpv", pkgConfig: "mpv", providers: [.apt(["libmpv-dev"])]))
package.targets[0].dependencies.append(.target(name: "CMpv", condition: .when(platforms: [.linux])))
#endif

// AetherEngine, unmodified and by version (LGPL-3.0): the player on iPhone, iPad and Apple TV. Its FFmpeg binaries have no
// Mac Catalyst slice, so Catalyst plays with AVPlayer. A Linux host neither fetches nor builds it.
#if os(macOS)
package.dependencies.append(.package(url: "https://github.com/superuser404notfound/AetherEngine", exact: "7.85.0"))
package.targets[0].dependencies.append(.product(name: "AetherEngine", package: "AetherEngine", condition: .when(platforms: [.iOS, .tvOS, .visionOS])))
#endif
