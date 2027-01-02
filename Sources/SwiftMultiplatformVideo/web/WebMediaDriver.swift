// What the web player needs from a browser. `SwiftMultiplatformVideoBrowser` is the one that has a page; tests use a made-up one.

/// What to load. `headers` carry the login: a driver sends them only to `url`'s own server, and never puts them in an address.
public struct WebMedia: Equatable, Sendable {
    public var url: String
    public var headers: [String: String]
    public var isHls: Bool
    public var startMs: Int64
    public var title: String
    public init(url: String, headers: [String: String], isHls: Bool, startMs: Int64, title: String) {
        self.url = url; self.headers = headers; self.isHls = isHls; self.startMs = startMs; self.title = title
    }
}

/// Where the media element stands.
public struct WebMediaState: Equatable, Sendable {
    public var positionMs: Int64 = 0
    /// 0 while unknown, and for live streams.
    public var durationMs: Int64 = 0
    public var bufferedMs: Int64 = 0
    public var paused = false
    /// Enough is loaded to show the current picture.
    public var ready = false
    /// Playing, but waiting for data.
    public var waiting = false
    public var ended = false
    public var width = 0, height = 0
    public init() {}
}

/// A track the stream itself offers.
public struct WebMediaTrack: Equatable, Sendable {
    public var label: String
    public var language: String
    public var isSelected: Bool
    public init(label: String, language: String, isSelected: Bool) {
        self.label = label; self.language = language; self.isSelected = isSelected
    }
}

/// What the system's media keys and "now playing" ask.
public enum WebMediaCommand: Equatable, Sendable {
    case play, pause
    case seekBy(ms: Int64)
    case seekTo(ms: Int64)
}

public enum WebMediaEvent: Equatable, Sendable {
    case state(WebMediaState)
    /// The browser wants a click or a key press before it plays with sound.
    case blocked
    /// It may only play muted until a click: the driver has muted it and plays.
    case soundRefused
    /// The stream comes slower than it plays, and playing has stopped for it.
    case trouble(PlaybackTrouble)
    /// Nothing has stalled for a while and much is loaded: the bits a second that were arriving.
    case room(Int)
    case stats(PlaybackStats)
    /// An error code, such as "ERROR_CODE_IO_BAD_HTTP_STATUS". Never an address: it may name the server or carry a login.
    case failed(String)
    case audioTracks([WebMediaTrack])
    case subtitleTracks([WebMediaTrack])
    /// The lines of the stream's own subtitle track to show now.
    case cues([String])
    case fullScreen(Bool)
    case pointer(PointerUse)
    case command(WebMediaCommand)
}

/// One media element. All calls and events are on the page's one thread.
public protocol WebMediaDriver: AnyObject {
    var onEvent: ((WebMediaEvent) -> Void)? { get set }
    func open(_ media: WebMedia)
    /// Goes over to `media` where the picture is when it takes over, loading it out of sight first; `startMs` is not used.
    /// One that can't be made ready that way is opened as `open` does, at the place the picture is.
    func switchTo(_ media: WebMedia)
    func play()
    func pause()
    func seek(toMs: Int64)
    func setSpeed(_ speed: Float)
    func setMuted(_ muted: Bool)
    func setVolume(_ volume: Float)
    /// Whether `stats` events are wanted.
    func setStatsWatched(_ on: Bool)
    /// The stream's own tracks, by their place in the last event.
    func selectAudio(_ index: Int)
    func selectSubtitle(_ index: Int?)
    /// A subtitle file, with the same rules for `headers` as the video. Nil: it couldn't be had.
    func fetchText(_ url: String, headers: [String: String], done: @escaping (String?) -> Void)
    /// The picture subtitles of a PGS file, drawn over the video by the media element's clock, with the same rules for
    /// `headers`. Nil: none. The same address again changes nothing.
    func showPictures(_ url: String?, headers: [String: String])
    /// The system's media keys and "now playing"; nil: not wanted.
    func setSession(title: String?, goesBack: Bool)
    func setContentMode(_ mode: VideoContentMode)
    func setFullScreen(_ on: Bool)
    /// Puts the picture into the element named `host`, which may not be on the page yet.
    func attach(_ host: String)
    func detach(_ host: String)
    /// Stops, lets go of everything it holds and takes itself off the page.
    func release()
}
