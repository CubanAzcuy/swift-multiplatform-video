// swift-tools-version:6.1
import PackageDescription

// A small app for Android TV: a list of videos, and the player with its controls for a remote.
func library(_ repo: String) -> Package.Dependency {
    Context.environment["SWIFT_MULTIPLATFORM_LOCAL"].map { .package(path: "\($0)/\(repo)") } ?? .package(url: "https://github.com/CubanAzcuy/\(repo).git", branch: "main")
}
let package = Package(
    name: "TvPlayer",
    platforms: [.iOS("17.4"), .tvOS("17.4"), .macCatalyst("17.4"), .macOS("14.4")],
    products: [.library(name: "TvPlayer", type: .dynamic, targets: ["TvPlayer"])],
    dependencies: [library("swift-multiplatform"), library("swift-multiplatform-video")],
    targets: [.target(name: "TvPlayer", dependencies: [
        .product(name: "SwiftMultiplatformTvMaterial", package: "swift-multiplatform"), .product(name: "SwiftMultiplatformRuntime", package: "swift-multiplatform"),
        .product(name: "SwiftMultiplatformVideo", package: "swift-multiplatform-video"), .product(name: "SwiftMultiplatformVideoTv", package: "swift-multiplatform-video"),
    ], path: "source")],
    swiftLanguageModes: [.v5]
)
