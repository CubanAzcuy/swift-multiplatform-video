// swift-tools-version:6.1
import PackageDescription

// Where SwiftMultiplatform is: next to this package, or where SWIFT_MULTIPLATFORM_PATH says.
let swiftMultiplatform = Context.environment["SWIFT_MULTIPLATFORM_PATH"] ?? "../swift-multiplatform"
let core: (String) -> Target.Dependency = { .product(name: $0, package: "SwiftMultiplatform") }

let package = Package(
    name: "swift-multiplatform-video",
    // 17.4 and 14.4 are AetherEngine's.
    platforms: [.iOS("17.4"), .tvOS("17.4"), .macCatalyst("17.4"), .macOS("14.4")],
    products: [.library(name: "SwiftMultiplatformVideo", targets: ["SwiftMultiplatformVideo"])],
    dependencies: [.package(name: "SwiftMultiplatform", path: swiftMultiplatform)],
    targets: [
        .target(name: "SwiftMultiplatformVideo", dependencies: [
            core("SwiftMultiplatform"), core("SwiftMultiplatformRuntime"),
        ]),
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

// AetherEngine, unmodified and by version (LGPL-3.0): the player on iPhone, iPad and Apple TV. Its FFmpeg binaries have no
// Mac Catalyst slice, so Catalyst plays with AVPlayer. A Linux host neither fetches nor builds it.
#if os(macOS)
package.dependencies.append(.package(url: "https://github.com/superuser404notfound/AetherEngine", exact: "7.85.0"))
package.targets[0].dependencies.append(.product(name: "AetherEngine", package: "AetherEngine", condition: .when(platforms: [.iOS, .tvOS, .visionOS])))
#endif
