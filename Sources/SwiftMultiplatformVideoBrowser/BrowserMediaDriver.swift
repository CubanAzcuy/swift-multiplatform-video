// The web player on a page. `import SwiftMultiplatformVideoBrowser` also brings the shared names.
@_exported import SwiftMultiplatformVideo
#if os(WASI)
import JavaScriptKit
import SwiftMultiplatformRuntime

/// Loads `smw-video/video.js`, and hls.js with it, the first time a video starts. `swift package web-video-page` puts them there.
private final class PlayerScript {
    nonisolated(unsafe) static let shared = PlayerScript()
    private var waiting: [(JSObject?) -> Void] = []
    private var loading = false
    fileprivate var closures: [JSClosure] = []

    func module(_ use: @escaping (JSObject?) -> Void) {
        if let module = JSObject.global.smwVideo.object { return use(module) }
        waiting.append(use)
        guard !loading else { return }
        loading = true
        let document = JSObject.global.document.object!
        let script = document.createElement!("script").object!
        let finish = { [self] in
            loading = false
            let module = JSObject.global.smwVideo.object
            // One that didn't load is asked for again with the next video.
            if module == nil { _ = script.remove!() }
            let ready = waiting
            waiting = []
            for use in ready { use(module) }
        }
        let loaded = JSClosure { _ in finish(); return .undefined }
        closures = [loaded]
        script.type = "module"
        script.src = "./smw-video/video.js"
        script.onload = .object(loaded)
        script.onerror = .object(loaded)
        _ = document.head.object!.appendChild!(script)
    }
}

/// A `<video>` element with hls.js. What is asked before the script has arrived is done when it has.
public final class BrowserMediaDriver: WebMediaDriver {
    public var onEvent: ((WebMediaEvent) -> Void)?
    private var player: JSObject?
    private var queued: [(JSObject) -> Void] = []
    private var emit: JSClosure?
    private var textAnswers: [Int: JSClosure] = [:]
    private var lastText = 0
    private var released = false
    private var loading = false

    /// The player's script is asked for at once: it then arrives while the server is still being asked about the video.
    public init() { PlayerScript.shared.module { _ in } }

    private func run(_ call: @escaping (JSObject) -> Void) {
        guard !released else { return }
        if let player { return call(player) }
        queued.append(call)
        guard !loading else { return }
        loading = true
        PlayerScript.shared.module { [weak self] module in
            guard let self, !released else { return }
            loading = false
            guard let create = module?.create.function else {
                queued = []
                onEvent?(.failed("ERROR_CODE_DECODER_INIT_FAILED"))
                return
            }
            let emit = JSClosure { [weak self] arguments in
                if let self, let event = Self.event(arguments) { onEvent?(event) }
                return .undefined
            }
            self.emit = emit
            player = create(emit).object!
            let calls = queued
            queued = []
            for call in calls { call(player!) }
        }
    }

    private static func event(_ a: [JSValue]) -> WebMediaEvent? {
        func text(_ i: Int) -> String { a.indices.contains(i) ? a[i].string ?? "" : "" }
        func number(_ i: Int) -> Double { a.indices.contains(i) ? a[i].number ?? 0 : 0 }
        func flag(_ i: Int) -> Bool { a.indices.contains(i) && a[i].boolean == true }
        func strings(_ i: Int) -> [String] {
            guard a.indices.contains(i), let array = a[i].object, let count = array.length.number else { return [] }
            return (0 ..< Int(count)).map { array[$0].string ?? "" }
        }
        switch text(0) {
        case "state":
            var state = WebMediaState()
            state.positionMs = Int64(number(1))
            state.durationMs = Int64(number(2))
            state.bufferedMs = Int64(number(3))
            state.paused = flag(4)
            state.ready = flag(5)
            state.waiting = flag(6)
            state.ended = flag(7)
            state.width = wholeNumber(number(8))
            state.height = wholeNumber(number(9))
            return .state(state)
        case "blocked": return .blocked
        case "soundRefused": return .soundRefused
        case "trouble": return PlaybackTrouble(rawValue: text(1)).map { .trouble($0) }
        case "room": return .room(wholeNumber(number(1)))
        case "stats":
            var stats = PlaybackStats()
            stats.width = wholeNumber(number(1))
            stats.height = wholeNumber(number(2))
            stats.bitrate = wholeNumber(number(3))
            stats.speed = number(4)
            stats.loadedSeconds = number(7)
            func known(_ i: Int) -> Int? { number(i) >= 0 && a.indices.contains(i) ? wholeNumber(number(i)) : nil }
            stats.frames = known(5)
            stats.droppedFrames = known(6)
            stats.videoCodec = text(8).isEmpty ? nil : text(8)
            stats.audioCodec = text(9).isEmpty ? nil : text(9)
            stats.waitMs = known(10)
            stats.loadMs = known(11)
            stats.arrivalBitrate = known(12)
            stats.openRequests = known(13)
            stats.loadingMs = known(14)
            stats.firstPictureMs = known(15)
            stats.pixelRatio = number(16) > 0 ? number(16) : nil
            stats.pauses = a.indices.contains(17) ? pauses(a[17]) : nil
            return .stats(stats)
        case "failed": return .failed(text(1))
        case "audioTracks", "subtitleTracks":
            let languages = strings(2), selected = wholeNumber(number(3))
            let tracks = strings(1).enumerated().map { i, label in
                WebMediaTrack(label: label, language: languages.indices.contains(i) ? languages[i] : "", isSelected: i == selected)
            }
            return text(0) == "audioTracks" ? .audioTracks(tracks) : .subtitleTracks(tracks)
        case "cues": return .cues(strings(1))
        case "fullScreen": return .fullScreen(flag(1))
        case "pointer": return PointerUse(rawValue: text(1)).map { .pointer($0) }
        case "command":
            let ms = Int64(number(2))
            switch text(1) {
            case "play": return .command(.play)
            case "pause": return .command(.pause)
            case "seekBy": return .command(.seekBy(ms: ms))
            default: return .command(.seekTo(ms: ms))
            }
        default: return nil
        }
    }

    /// Four values to a pause: where, how long (-1: still), loaded ahead before, what for.
    private static func pauses(_ value: JSValue) -> [PlaybackPause] {
        guard let array = value.object, let count = array.length.number else { return [] }
        return stride(from: 0, to: Int(count) - 3, by: 4).map { i in
            let length = array[i + 1].number ?? -1
            return PlaybackPause(atSeconds: array[i].number ?? 0, lengthMs: length < 0 ? nil : wholeNumber(length),
                                 aheadBeforeSeconds: array[i + 2].number ?? 0,
                                 waitedFor: PlaybackWait(rawValue: array[i + 3].string ?? "") ?? .data)
        }
    }

    private func call(_ name: String, _ arguments: [any ConvertibleToJSValue] = []) {
        run { player in _ = player[name].function?(this: player, arguments: arguments) }
    }

    private static func array(_ strings: [String]) -> JSValue { strings.jsValue }

    public func open(_ media: WebMedia) {
        let names = media.headers.keys.sorted()
        call("open", [media.url, Self.array(names), Self.array(names.map { media.headers[$0]! }), media.isHls, Double(media.startMs)])
    }
    public func switchTo(_ media: WebMedia) {
        let names = media.headers.keys.sorted()
        call("switchTo", [media.url, Self.array(names), Self.array(names.map { media.headers[$0]! }), media.isHls])
    }
    public func play() { call("play") }
    public func pause() { call("pause") }
    public func seek(toMs: Int64) { call("seek", [Double(toMs)]) }
    public func setSpeed(_ speed: Float) { call("setSpeed", [Double(speed)]) }
    public func setMuted(_ muted: Bool) { call("setMuted", [muted]) }
    public func setVolume(_ volume: Float) { call("setVolume", [Double(volume)]) }
    public func setStatsWatched(_ on: Bool) { call("setStats", [on]) }
    public func selectAudio(_ index: Int) { call("selectAudio", [index]) }
    public func selectSubtitle(_ index: Int?) { call("selectSubtitle", [index ?? -1]) }

    public func fetchText(_ url: String, headers: [String: String], done: @escaping (String?) -> Void) {
        lastText += 1
        let asked = lastText
        let answer = JSClosure { [weak self] arguments in
            guard let self, textAnswers.removeValue(forKey: asked) != nil else { return .undefined }
            done(arguments.first?.string)
            return .undefined
        }
        textAnswers[asked] = answer
        let names = headers.keys.sorted()
        call("fetchText", [url, Self.array(names), Self.array(names.map { headers[$0]! }), answer])
    }

    public func showPictures(_ url: String?, headers: [String: String]) {
        let names = headers.keys.sorted()
        call("showPictures", [url.map { JSValue.string($0) } ?? .null, Self.array(names), Self.array(names.map { headers[$0]! })])
    }

    public func setSession(title: String?, goesBack: Bool) { call("setSession", [title.map { JSValue.string($0) } ?? .null, goesBack]) }
    public func setContentMode(_ mode: VideoContentMode) { call("setContentMode", [mode == .fit ? "contain" : mode == .fill ? "cover" : "fill"]) }
    public func setFullScreen(_ on: Bool) { call("setFullScreen", [on]) }
    public func attach(_ host: String) { call("attach", [host]) }
    public func detach(_ host: String) { call("detach", [host]) }

    public func release() {
        guard !released else { return }
        released = true
        onEvent = nil
        queued = []
        if let player { _ = player.release!() }
        player = nil
        textAnswers = [:]
        emit = nil
    }
}

/// A player that lives as long as the place in the composition that asks for it.
public func rememberVideoPlayer(options: PlayerOptions = PlayerOptions(), file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> any VideoPlayerEngine {
    let engine = remember(AnyHashable(options), file: file, line: line, column: column) { WebVideoPlayer(driver: BrowserMediaDriver(), options: options) }
    DisposableEffect(ObjectIdentifier(engine), file: file, line: line, column: column &+ 1) { return { engine.release() } }
    return engine
}

/// The browser, screen and speakers the page runs on, asked directly.
public struct BrowserMediaAbilities: WebMediaAbilities {
    public init() {}

    public func playsType(_ type: String) -> Bool {
        // An iPhone has only the managed kind.
        guard let source = JSObject.global.MediaSource.object ?? JSObject.global.ManagedMediaSource.object,
              source.isTypeSupported.function != nil else { return false }
        return source.isTypeSupported!(type).boolean == true
    }

    public func playsSmoothly(_ question: WebVideoQuestion) async -> Bool {
        guard let capabilities = JSObject.global.navigator.mediaCapabilities.object,
              capabilities.decodingInfo.function != nil else { return true }
        let video = JSObject.global.Object.function!.new()
        video.contentType = question.type.jsValue
        video.width = question.width.jsValue
        video.height = question.height.jsValue
        video.bitrate = question.bitrate.jsValue
        video.framerate = 30
        if let transfer = question.transfer {
            video.transferFunction = transfer.jsValue
            video.colorGamut = "rec2020"
        }
        let asked = JSObject.global.Object.function!.new()
        asked.type = "media-source"
        asked.video = video.jsValue
        guard let promise = capabilities.decodingInfo!(asked).object.flatMap(JSPromise.init) else { return true }
        return await withCheckedContinuation { continuation in
            _ = promise.then(success: { info in
                continuation.resume(returning: info.object?.supported.boolean == true && info.object?.smooth.boolean == true)
                return .undefined
            }, failure: { _ in
                // A question it doesn't understand says nothing against the video.
                continuation.resume(returning: true)
                return .undefined
            })
        }
    }

    public var screenShowsHdr: Bool {
        guard JSObject.global.matchMedia.function != nil else { return false }
        return JSObject.global.matchMedia!("(dynamic-range: high)").object?.matches.boolean == true
    }

    public var audioChannels: Int {
        // Never started: it is only asked what the output has.
        guard let audio = JSObject.global.AudioContext.function?.new() else { return 2 }
        let channels = audio.destination.maxChannelCount.number.map { Int($0) } ?? 2
        _ = audio.close!()
        return channels
    }
}
#endif
