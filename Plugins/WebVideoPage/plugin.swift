import Foundation
import PackagePlugin

/// Puts the player's scripts (and hls.js, with its licence) beside what `swift package js` made, as `smw-video/`:
///
///     swift package --allow-writing-to-package-directory web-video-page --output site
@main
struct WebVideoPage: CommandPlugin {
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        guard arguments.count == 2, arguments[0] == "--output" else {
            throw Problem("usage: swift package web-video-page --output <the folder `swift package js` wrote>")
        }
        let output = URL(fileURLWithPath: arguments[1], relativeTo: context.package.directoryURL).absoluteURL
        let files = FileManager.default
        guard files.fileExists(atPath: output.appendingPathComponent("instantiate.js").path) else {
            throw Problem("\(output.path) has no instantiate.js: build into it first, with `swift package js --output`")
        }
        // Plugins/WebVideoPage/plugin.swift, in this package wherever it was checked out.
        let page = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("page")
        let scripts = output.appendingPathComponent("smw-video")
        if files.fileExists(atPath: scripts.path) { try files.removeItem(at: scripts) }
        try files.copyItem(at: page, to: scripts)
    }

    struct Problem: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
