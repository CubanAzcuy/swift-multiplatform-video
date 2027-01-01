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
// Modified for SwiftMultiplatform: what mpv's raw readings mean as `PlaybackStats`.
import SwiftMultiplatformVideo

/// mpv's properties that are only asked for while someone watches.
struct MpvStatsReading: Equatable {
    static let properties = ["demuxer-cache-duration", "cache-speed", "frame-drop-count", "decoder-frame-drop-count", "video-format", "audio-codec-name",
                             "hwdec-current", "estimated-vf-fps"]
    var cacheSeconds: Double?, bytesPerSecond: Double?, droppedFrames: Int?, decoderDroppedFrames: Int?
    var videoCodec: String?, audioCodec: String?, hardwareDecoder: String?, framesPerSecond: Double?

    /// mpv says "no" when it decodes in software.
    static func decoder(_ hardwareDecoder: String?) -> String? {
        guard let name = StatsNumber.name(hardwareDecoder) else { return nil }
        return name == "no" ? "software" : StatsNumber.decoder(name, hardware: true)
    }
    func stats(base: PlaybackStats) -> PlaybackStats {
        var stats = base
        if let cacheSeconds, cacheSeconds >= 0 { stats.loadedSeconds = cacheSeconds }
        stats.arrivalBitrate = StatsNumber.positive(bytesPerSecond.map { $0 * 8 })
        if droppedFrames != nil || decoderDroppedFrames != nil { stats.droppedFrames = (droppedFrames ?? 0) + (decoderDroppedFrames ?? 0) }
        stats.videoCodec = StatsNumber.name(videoCodec)
        stats.audioCodec = StatsNumber.name(audioCodec)
        stats.decoder = Self.decoder(hardwareDecoder)
        stats.framesPerSecond = framesPerSecond.flatMap { $0 > 0 ? $0 : nil }
        return stats
    }
}
