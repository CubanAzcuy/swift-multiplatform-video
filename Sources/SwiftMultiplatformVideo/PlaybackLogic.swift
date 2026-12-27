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
// Modified for SwiftMultiplatform: what the engines and the controls decide, with no platform in it, so that it is tested everywhere.

public enum PlaybackTime {
    /// 1:05 or 1:02:05.
    public static func text(_ ms: Int64) -> String {
        let s = max(ms, 0) / 1000, h = s / 3600, m = s / 60 % 60, sec = s % 60
        func two(_ v: Int64) -> String { v < 10 ? "0\(v)" : "\(v)" }
        return h > 0 ? "\(h):\(two(m)):\(two(sec))" : "\(m):\(two(sec))"
    }
    /// Said by a screen reader: "1 minute 5 seconds".
    public static func spoken(_ ms: Int64) -> String {
        let s = max(ms, 0) / 1000
        func part(_ v: Int64, _ unit: String) -> String? { v == 0 ? nil : "\(v) \(unit)\(v == 1 ? "" : "s")" }
        let all = [part(s / 3600, "hour"), part(s / 60 % 60, "minute"), part(s % 60, "second")].compactMap { $0 }
        return all.isEmpty ? "0 seconds" : all.joined(separator: " ")
    }
    public static func clamped(_ ms: Int64, _ duration: Int64) -> Int64 { max(0, duration > 0 ? min(ms, duration) : ms) }
    public static func fraction(_ ms: Int64, _ duration: Int64) -> Float { duration > 0 ? Float(clamped(ms, duration)) / Float(duration) : 0 }
    public static func position(_ fraction: Float, _ duration: Int64) -> Int64 { clamped(Int64(Double(fraction) * Double(duration)), duration) }
}

/// Where subtitle pictures go. Rectangles are (x, y, width, height).
public enum SubtitleLayout {
    /// The video picture inside a box of `width` by `height`, as `mode` puts it there.
    public static func picture(videoWidth: Int, videoHeight: Int, width: Double, height: Double, mode: VideoContentMode) -> (x: Double, y: Double, width: Double, height: Double) {
        guard videoWidth > 0, videoHeight > 0, mode != .stretch else { return (0, 0, width, height) }
        let sx = width / Double(videoWidth), sy = height / Double(videoHeight), scale = mode == .fit ? min(sx, sy) : max(sx, sy)
        let w = Double(videoWidth) * scale, h = Double(videoHeight) * scale
        return ((width - w) / 2, (height - h) / 2, w, h)
    }
    /// A rectangle given as parts of a subtitle canvas, as parts of the video. The canvas is laid on the video's width and
    /// centred, so one made for 16:9 reaches into the bars of a wider film cut to size.
    public static func onVideo(x: Double, y: Double, width: Double, height: Double, canvasWidth: Double, canvasHeight: Double,
                               videoWidth: Int, videoHeight: Int) -> (x: Double, y: Double, width: Double, height: Double) {
        guard canvasWidth > 0, canvasHeight > 0, videoWidth > 0, videoHeight > 0 else { return (x, y, width, height) }
        let tall = (Double(videoWidth) * canvasHeight / canvasWidth) / Double(videoHeight)
        return (x, (1 - tall) / 2 + y * tall, width, height * tall)
    }
    /// SwiftPlayer.kt's line for a picture: x, y, width, height, the canvas's width and height.
    static func media3(_ place: String, videoWidth: Int, videoHeight: Int) -> (x: Double, y: Double, width: Double, height: Double)? {
        let p = place.split(separator: "\t").compactMap { Double($0) }
        guard p.count == 6, p.allSatisfy(\.isFinite) else { return nil }
        return onVideo(x: p[0], y: p[1], width: p[2], height: p[3], canvasWidth: p[4], canvasHeight: p[5], videoWidth: videoWidth, videoHeight: videoHeight)
    }
}

/// Media3's numbers as the shared state.
public enum Media3State {
    public static func state(_ playbackState: Int, playWhenReady: Bool, error: String) -> PlaybackState {
        if !error.isEmpty { return .failed(error) }
        switch playbackState {       // Player.STATE_*
        case 2: return playWhenReady ? .buffering : .paused     // paused while it loads: the button must play
        case 3: return playWhenReady ? .playing : .paused
        case 4: return .ended
        default: return .idle
        }
    }
    /// A line for each track: kind, id, language, 1 when it plays, label, with tabs between.
    public static func tracks(_ text: String) -> [MediaTrack] {
        text.split(separator: "\n").compactMap { line in
            let p = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard p.count == 5, let k = Int(p[0]), let kind = TrackKind(rawValue: k) else { return nil }
            return MediaTrack(id: String(p[1]), kind: kind, label: String(p[4]), language: String(p[2]), isSelected: p[3] == "1")
        }
    }
    /// Puts what SwiftPlayer.kt says in `onTrackDetails` into the tracks. An older Kotlin half says nothing.
    static func tracks(_ text: String, details: String) -> [MediaTrack] {
        var known: [Substring: [Substring]] = [:]
        for line in details.split(separator: "\n") {
            let p = line.split(separator: "\t", omittingEmptySubsequences: false)
            if p.count == 7 { known[p[0]] = p }
        }
        return tracks(text).map { track in
            guard let p = known[Substring(track.id)] else { return track }
            var t = track
            t.codec = codec(mimeType: String(p[1])); t.channels = Int(p[3]) ?? 0
            let flags = Int(p[4]) ?? 0
            t.isDefault = flags & 1 != 0; t.isForced = flags & 2 != 0; t.fileID = String(p[5]); t.isExternal = p[6] == "1"
            return t
        }
    }
    /// FFmpeg's names for Media3's MIME types.
    static func codec(mimeType: String) -> String { codecs[mimeType] ?? mimeType }
    private static let codecs = [
        "video/avc": "h264", "video/hevc": "hevc", "video/av01": "av1", "video/x-vnd.on2.vp9": "vp9", "video/x-vnd.on2.vp8": "vp8",
        "video/mpeg2": "mpeg2video", "video/mp4v-es": "mpeg4", "video/wvc1": "vc1",
        "audio/mp4a-latm": "aac", "audio/ac3": "ac3", "audio/eac3": "eac3", "audio/eac3-joc": "eac3", "audio/ac4": "ac4", "audio/true-hd": "truehd",
        "audio/vnd.dts": "dts", "audio/vnd.dts.hd": "dts", "audio/vnd.dts.hd;profile=lbr": "dts", "audio/vnd.dts.uhd;profile=p2": "dts",
        "audio/flac": "flac", "audio/opus": "opus", "audio/vorbis": "vorbis", "audio/mpeg": "mp3", "audio/mpeg-L2": "mp2", "audio/alac": "alac",
        "application/x-subrip": "subrip", "text/vtt": "webvtt", "text/x-ssa": "ass", "application/pgs": "hdmv_pgs_subtitle",
        "application/vobsub": "dvd_subtitle", "application/dvbsubs": "dvb_subtitle", "application/x-quicktime-tx3g": "mov_text", "application/ttml+xml": "ttml",
    ]
}

/// The keys a remote or keyboard has for a player.
public enum PlayerKey: Equatable { case center, left, right, up, down, playPause, play, pause, forward, rewind, other }
public enum PlayerKeyAction: Equatable {
    /// Not the player's: the focus moves, or the focused button takes it.
    case pass
    case show, togglePlayPause, play, pause, skip(Int64)
}

/// When the controls show and what keys do, for a given moment.
public enum ControlsRules {
    public static let skipMs: Int64 = 10_000
    public static let hideAfterMs = 3500
    /// Paused, ended or failed controls stay, as do those in use.
    public static func hides(state: PlaybackState, scrubbing: Bool, menuOpen: Bool, screenReader: Bool) -> Bool {
        state == .playing && !scrubbing && !menuOpen && !screenReader
    }
    public static func action(_ key: PlayerKey, controlsVisible: Bool) -> PlayerKeyAction {
        switch key {
        case .playPause: return .togglePlayPause
        case .play: return .play
        case .pause: return .pause
        case .forward: return .skip(skipMs)
        case .rewind: return .skip(-skipMs)
        case .center: return controlsVisible ? .pass : .togglePlayPause
        case .left: return controlsVisible ? .pass : .skip(-skipMs)
        case .right: return controlsVisible ? .pass : .skip(skipMs)
        case .up, .down: return controlsVisible ? .pass : .show
        case .other: return .pass
        }
    }
}
