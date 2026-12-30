/// A kind of video asked about.
public struct WebVideoQuestion: Equatable, Sendable {
    /// A MIME type with its codec, as `MediaSource.isTypeSupported` takes it.
    public var type: String
    public var width: Int
    public var height: Int
    /// Bits a second.
    public var bitrate: Int
    /// "pq" for HDR10, "hlg"; nil: standard range.
    public var transfer: String?

    public init(type: String, width: Int, height: Int, bitrate: Int, transfer: String? = nil) {
        self.type = type
        self.width = width
        self.height = height
        self.bitrate = bitrate
        self.transfer = transfer
    }
}

/// What a browser answers when asked about video and sound. It differs by the computer, the browser, the screen and the
/// speakers, so it is asked each time and never guessed from the browser's name.
public protocol WebMediaAbilities {
    /// Whether this kind of stream can be fed to a video element.
    func playsType(_ type: String) -> Bool
    /// Whether it says it can play it without dropping pictures. True where the browser can't be asked.
    func playsSmoothly(_ question: WebVideoQuestion) async -> Bool
    /// The screen the page is on shows more than standard range.
    var screenShowsHdr: Bool { get }
    /// How many channels the sound output has; 2 when unknown.
    var audioChannels: Int { get }
}

/// What the web player can be given in an HLS stream. Dolby Vision is never among it: a browser gets a file's HDR10, HLG or
/// plain picture instead. Names are FFmpeg's ("h264", "hevc", "av1", "vp9", "eac3").
public struct WebVideoSupport: Equatable, Sendable {
    /// Per video codec that plays smoothly in 4K (H.264 always), the most bits a sample.
    public var video: [String: Int]
    public var audio: [String]
    public var audioChannels: Int
    public var hdr10: Bool
    public var hlg: Bool

    public init(video: [String: Int] = ["h264": 8], audio: [String] = ["aac", "mp3"], audioChannels: Int = 2,
                hdr10: Bool = false, hlg: Bool = false) {
        self.video = video
        self.audio = audio
        self.audioChannels = audioChannels
        self.hdr10 = hdr10
        self.hlg = hlg
    }

    /// The codec strings ask for level 5.1 or so: a film in 4K. 8 bit, then 10.
    private static let videoTypes: [(codec: String, plain: String, tenBit: String)] = [
        ("h264", "avc1.640034", "avc1.6e0034"),
        ("hevc", "hvc1.1.6.L153.B0", "hvc1.2.4.L153.B0"),
        ("av1", "av01.0.13M.08", "av01.0.13M.10"),
        ("vp9", "vp09.00.51.08", "vp09.02.51.10"),
    ]
    private static let audioTypes: [(codec: String, type: String)] = [
        ("aac", "mp4a.40.2"), ("mp3", "mp4a.69"), ("ac3", "ac-3"), ("eac3", "ec-3"), ("flac", "flac"), ("opus", "opus"),
    ]

    public static func asking(_ abilities: any WebMediaAbilities) async -> WebVideoSupport {
        func plays(_ codec: String, transfer: String? = nil) async -> Bool {
            let type = "video/mp4; codecs=\"\(codec)\""
            guard abilities.playsType(type) else { return false }
            return await abilities.playsSmoothly(WebVideoQuestion(type: type, width: 3840, height: 2160, bitrate: 60_000_000,
                                                                  transfer: transfer))
        }
        var video: [String: Int] = [:]
        for kind in videoTypes {
            if await plays(kind.tenBit) { video[kind.codec] = 10 } else if await plays(kind.plain) { video[kind.codec] = 8 }
        }
        // Every browser plays H.264 up to 1080p, which is what the server is asked to make, whatever it says of 4K.
        if video["h264"] == nil { video["h264"] = 8 }
        var hdr10 = false, hlg = false
        if abilities.screenShowsHdr, video["hevc"] == 10 {
            hdr10 = await plays(videoTypes[1].tenBit, transfer: "pq")
            hlg = await plays(videoTypes[1].tenBit, transfer: "hlg")
        }
        var audio = audioTypes.filter { abilities.playsType("audio/mp4; codecs=\"\($0.type)\"") }.map(\.codec)
        if audio.isEmpty { audio = ["aac"] }
        return WebVideoSupport(video: video, audio: audio, audioChannels: abilities.audioChannels >= 6 ? 6 : 2,
                               hdr10: hdr10, hlg: hlg)
    }
}
