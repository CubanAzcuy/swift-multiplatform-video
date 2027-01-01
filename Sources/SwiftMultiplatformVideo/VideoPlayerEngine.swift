/*
 * Copyright 2026 The Android Open Source Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
// Modified for SwiftMultiplatform: the shared contract of video playback (platform-bridge spec 8.2). Feature code knows only this.
import SwiftMultiplatformRuntime

/// What to play. `url`: http(s), `content:`, a path, or `asset:` and a name in the app's assets. HLS and DASH are told by the
/// address; give `mimeType` when it doesn't end in .m3u8 or .mpd.
public struct MediaSource: Hashable, Sendable {
    public var url: String
    public var headers: [String: String]
    public var startPositionMs: Int64
    public var title: String
    public var mimeType: String
    public var subtitles: [SubtitleFile]
    public var preferredBackend: PlayerBackendPreference
    public init(_ url: String, headers: [String: String] = [:], startPositionMs: Int64 = 0, title: String = "", mimeType: String = "", subtitles: [SubtitleFile] = [],
                preferredBackend: PlayerBackendPreference = .auto) {
        self.url = url; self.headers = headers; self.startPositionMs = startPositionMs; self.title = title; self.mimeType = mimeType; self.subtitles = subtitles
        self.preferredBackend = preferredBackend
    }
}
/// Which player is to play it. `.native` is the platform's own backend (AetherEngine on iPhone, iPad and Apple TV, AVPlayer on
/// Mac Catalyst, Media3 on Android), which is also what `.auto` takes today. `.mpv` is libmpv: on Linux the only
/// player (`SwiftMultiplatformVideoMpv`), elsewhere not here yet.
public enum PlayerBackendPreference: Int, Hashable, Sendable {
    case auto, native, mpv
    public static let mpvUnavailable = "libmpv is not available yet."
}
/// Subtitles in a file of their own (WebVTT, SubRip, ASS, TTML, by `mimeType`).
public struct SubtitleFile: Hashable, Sendable {
    public var url: String, mimeType: String, language: String, label: String
    public init(_ url: String, mimeType: String = "text/vtt", language: String = "", label: String = "") {
        self.url = url; self.mimeType = mimeType; self.language = language; self.label = label
    }
}

public enum TrackKind: Int, Equatable, Sendable { case video, audio, subtitle }
public struct MediaTrack: Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: TrackKind
    public var label: String
    public var language: String
    public var isSelected: Bool
    /// FFmpeg's name for the format, as media servers use it: `eac3`, `dts`, `subrip`, `hdmv_pgs_subtitle`. Empty when it isn't known;
    /// one without a name here is given as the player has it.
    public var codec = ""
    /// 0 when it isn't known.
    public var channels = 0
    /// What the file says of the track. On Android only Matroska files (.mkv, .webm) are asked: in an MP4 both are false.
    public var isDefault = false, isForced = false
    /// The track in its file. iPhone, iPad and Apple TV: FFmpeg's stream index, which counts from 0. Android: the number the file gives it
    /// (Matroska's track number, MP4's track id), which mostly counts from 1. Empty when it isn't known, as with AVPlayer.
    public var fileID = ""
    /// From a subtitle file of its own (`MediaSource.subtitles`).
    public var isExternal = false
    public init(id: String, kind: TrackKind, label: String, language: String = "", isSelected: Bool = false) {
        self.id = id; self.kind = kind; self.label = label; self.language = language; self.isSelected = isSelected
    }
}

/// Something of the subtitles to show now: a line of text, or a picture (PGS, VobSub, DVB, and what libass or Media3 draws).
public struct SubtitleCue: Equatable, Sendable {
    /// Empty for a picture.
    public var text: String
    public var bitmap: SubtitleBitmap?
    public init(_ text: String) { self.text = text }
    public init(bitmap: SubtitleBitmap) { text = ""; self.bitmap = bitmap }
}
/// A subtitle picture, in pixels that any backend can hand over.
public struct SubtitleBitmap: Equatable, Sendable {
    /// Tells one picture from the next, so that each is made into an image once.
    public var id: Int
    public var width: Int, height: Int
    /// `width * height * 4` bytes, red green blue alpha, premultiplied. Empty on Android, where `SubtitlePictures` draws Android's own picture.
    public var rgba: [UInt8]
    /// Where it goes, as parts of the video picture (0 to 1 from its top left corner). It can reach past it, into the black bars.
    public var x: Double, y: Double, displayWidth: Double, displayHeight: Double
    public init(id: Int, width: Int, height: Int, rgba: [UInt8], x: Double, y: Double, displayWidth: Double, displayHeight: Double) {
        self.id = id; self.width = width; self.height = height; self.rgba = rgba
        self.x = x; self.y = y; self.displayWidth = displayWidth; self.displayHeight = displayHeight
    }
}

public enum PlaybackState: Equatable, Sendable { case idle, buffering, playing, paused, ended, failed(String) }

public struct PlaybackSnapshot: Equatable, Sendable {
    public var state: PlaybackState = .idle
    public var positionMs: Int64 = 0
    /// 0 while unknown, and for live streams.
    public var durationMs: Int64 = 0
    public var bufferedMs: Int64 = 0
    public var speed: Float = 1
    public var tracks: [MediaTrack] = []
    public var videoWidth = 0, videoHeight = 0
    public var cues: [SubtitleCue] = []
    public var isMuted = false
    /// The player's own, 0 to 1, beside the device's. It stays while the player is muted.
    public var volume: Float = 1
    public var isPictureInPicture = false
    public var isFullScreen = false
    /// A web page only: the browser wants a click or a key press. Paused: before it plays at all. Playing: before it may sound
    /// (it was started muted).
    public var needsTap = false
    /// A web page only: what has gone wrong with how the stream plays, said once for each source.
    public var trouble: PlaybackTrouble?
    /// A web page only: the network has carried this many bits a second lately with nothing stalling: room to ask for more.
    /// Nil: not said.
    public var roomBps: Int?
    /// While `setStatsWatched` is on, about once a second.
    public var stats: PlaybackStats?
    /// A web page only: what a mouse is doing over it.
    public var pointer = PointerUse.none
    public init() {}
    /// True while it plays or waits for data to go on playing: what a play/pause button shows.
    public var isPlayingOrBuffering: Bool { state == .playing || state == .buffering }
    public func tracks(_ kind: TrackKind) -> [MediaTrack] { tracks.filter { $0.kind == kind } }
}

/// It stalls or runs low for want of the network or of the server, or the computer drops frames.
public enum PlaybackTrouble: String, Sendable { case network, server, frames }

/// What a stream is doing: no address, nothing that names it.
public struct PlaybackStats: Equatable, Sendable {
    public var width = 0, height = 0
    /// Bits a second; 0 while unknown.
    public var bitrate = 0
    /// How fast it arrives against how fast it plays; 0 while unknown.
    public var speed = 0.0
    /// Everything from here on is nil where the player doesn't tell it.
    public var frames, droppedFrames: Int?
    /// Loaded ahead of the picture.
    public var loadedSeconds: Double?
    /// "hardware", "software", a decoder's name, or the name and which of the two.
    public var decoder: String?
    public var framesPerSecond: Double?
    /// Loads that failed.
    public var loadErrors: Int?
    /// AVPlayer's own guess that it will go on without stopping.
    public var keepsUp: Bool?
    public var videoCodec, audioCodec: String?
    /// The last segment: how long for its first byte, and then for the rest.
    public var waitMs, loadMs: Int?
    /// Bits a second while segments were arriving.
    public var arrivalBitrate: Int?
    /// The stream's playlists and segments being asked for.
    public var openRequests: Int?
    /// From the source being opened to knowing what it is, and from then to the first picture.
    public var loadingMs, firstPictureMs: Int?
    /// Screen pixels to a point.
    public var pixelRatio: Double?
    /// The pauses for want of data, in order.
    public var pauses: [PlaybackPause]?
    public init() {}
}

/// Playback stopped by itself: where in the video, for how long (nil: it still is), how much was loaded ahead a few seconds
/// before, and what it waited for.
public struct PlaybackPause: Equatable, Sendable {
    public var atSeconds: Double
    public var lengthMs: Int?
    public var aheadBeforeSeconds: Double
    public var waitedFor: PlaybackWait
    public init(atSeconds: Double, lengthMs: Int?, aheadBeforeSeconds: Double, waitedFor: PlaybackWait) {
        self.atSeconds = atSeconds; self.lengthMs = lengthMs; self.aheadBeforeSeconds = aheadBeforeSeconds; self.waitedFor = waitedFor
    }
}

/// `data`: the next part hadn't arrived, and the player can't tell whether the server or the network was slow.
public enum PlaybackWait: String, Sendable { case server, network, decoder, data }

/// A mouse over a web page's player: `moving` shows the controls and keeps them; `still` (it rested a few seconds, away from them,
/// while playing) hides them; `none`: no mouse, or a key was used since.
public enum PointerUse: String, Sendable { case none, moving, still }

public enum VideoContentMode: Int, Sendable { case fit, fill, stretch }

/// One player. Android has Media3's ExoPlayer, iPhone, iPad and Apple TV AetherEngine, Mac Catalyst AVPlayer, Linux libmpv
/// (`SwiftMultiplatformVideoMpv`); Windows is to come.
/// All calls are for the main thread.
public protocol VideoPlayerEngine: AnyObject {
    /// Observable: a composable that reads it is composed again when it changes.
    var snapshot: MutableState<PlaybackSnapshot> { get }
    /// Stops what is playing and starts `source`.
    func open(_ source: MediaSource)
    /// Goes over to `source` where the video is now, without a pause where the player can: the web page loads it out of sight
    /// first. `source.startPositionMs` is not used.
    func switchTo(_ source: MediaSource)
    func play()
    func pause()
    func seek(toMs: Int64)
    /// `exact` false: to a place nearby that shows sooner (a keyframe), for winding through a video. Where a player can only seek
    /// exactly it does that.
    func seek(toMs: Int64, exact: Bool)
    func setSpeed(_ speed: Float)
    /// Without sound a player doesn't interrupt what else is heard.
    func setMuted(_ muted: Bool)
    /// 0 to 1. A muted player stays muted.
    func setVolume(_ volume: Float)
    /// `PlayerOptions.sessionGoesBack`, changed while it plays.
    func setSessionGoesBack(_ on: Bool)
    /// Whether anyone reads `snapshot.stats`. Off (as it starts) nothing is polled and `stats` stays nil; the pauses are still noted
    /// from what the player reports anyway.
    func setStatsWatched(_ on: Bool)
    /// `id` nil: no subtitles, or the player's own choice for audio and video.
    func selectTrack(_ kind: TrackKind, id: String?)
    var supportsPictureInPicture: Bool { get }
    func enterPictureInPicture()
    /// Hides the system bars and turns a phone to the video's way up.
    func setFullScreen(_ on: Bool)
    /// Lets go of decoders and the media session. The engine can't be used after it.
    func release()
}
public extension VideoPlayerEngine {
    func switchTo(_ source: MediaSource) {
        var next = source
        next.startPositionMs = snapshot.value.positionMs
        open(next)
    }
    var supportsPictureInPicture: Bool { false }
    func enterPictureInPicture() {}
    func seek(toMs: Int64, exact: Bool) { seek(toMs: toMs) }
    func setVolume(_ volume: Float) {}
    func setSessionGoesBack(_ on: Bool) {}
    func setStatsWatched(_ on: Bool) {}
    func setFullScreen(_ on: Bool) { var s = snapshot.value; s.isFullScreen = on; snapshot.value = s }
    func togglePlayPause() { if snapshot.value.isPlayingOrBuffering { pause() } else { play() } }
    /// Forwards or back, kept inside the video.
    func skip(byMs ms: Int64) { seek(toMs: PlaybackTime.clamped(snapshot.value.positionMs + ms, snapshot.value.durationMs)) }
}
