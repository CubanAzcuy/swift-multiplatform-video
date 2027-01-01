// Opens a page in Apple's web engine and waits for it to say how it went: `globalThis.result`, a string that starts with "ok"
// when all is well. What the page logs is printed. A window is made but kept behind everything.
//
//   swiftc Tests/Web/webkit.swift -o webkit && ./webkit ADDRESS SECONDS
import AppKit
import WebKit

setvbuf(stdout, nil, _IOLBF, 0)
final class Log: NSObject, WKScriptMessageHandler {
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { print("page:", String(describing: m.body).prefix(400)) }
}
let address = URL(string: CommandLine.arguments[1])!
let limit = Double(CommandLine.arguments[2])!
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let configuration = WKWebViewConfiguration()
configuration.websiteDataStore = .nonPersistent()
configuration.mediaTypesRequiringUserActionForPlayback = []
let hook = """
const say = (...a) => webkit.messageHandlers.log.postMessage(a.map(String).join(' '));
addEventListener('error', (e) => say('error', e.message));
addEventListener('unhandledrejection', (e) => say('rejection', e.reason));
for (const k of ['info', 'warn', 'error']) { const o = console[k]; console[k] = (...a) => { say(k, ...a); o.apply(console, a); }; }
"""
configuration.userContentController.addUserScript(WKUserScript(source: hook, injectionTime: .atDocumentStart, forMainFrameOnly: true))
configuration.userContentController.add(Log(), name: "log")
let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 360), configuration: configuration)
let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = view
// A window behind others still plays and draws.
let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
if view.responds(to: occlusion) {
    typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
    unsafeBitCast(view.method(for: occlusion), to: Set.self)(view, occlusion, false)
}
window.ignoresMouseEvents = true
window.orderBack(nil)
view.load(URLRequest(url: address))
Task { @MainActor in
    let end = Date().addingTimeInterval(limit)
    while Date() < end {
        if let result = (try? await view.evaluateJavaScript("globalThis.result ?? null")) as? String {
            print(result)
            exit(result.hasPrefix("ok") ? 0 : 1)
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
    }
    print("FAILED: the page did not finish in time")
    exit(1)
}
application.run()
