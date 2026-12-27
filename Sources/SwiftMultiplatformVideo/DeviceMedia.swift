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
// Modified for SwiftMultiplatform: what the device plays, for an app that asks a server for the right form of a video.
#if os(Android)
import SwiftMultiplatform
#endif

/// What this device decodes, passes on over HDMI and shows. The names and numbers are Android's: MIME types as in `MediaFormat`,
/// profiles and levels as in `MediaCodecInfo.CodecProfileLevel`.
public struct DeviceMedia: Hashable, Sendable {
    public struct Decoder: Hashable, Sendable {
        public struct Profile: Hashable, Sendable { public var profile: Int, maxLevel: Int }
        public var name: String, mimeType: String
        /// Software decoders stutter with large videos on a TV box.
        public var isHardware: Bool
        /// The largest it takes in each direction; 0 for sound.
        public var maxWidth: Int, maxHeight: Int
        /// 0 for video.
        public var maxChannels: Int
        /// What of the format it knows, 10 bit and HDR among them.
        public var profiles: [Profile]
        public var isVideo: Bool { mimeType.hasPrefix("video/") }
    }
    public enum Hdr: String, Hashable, Sendable { case dolbyVision, hdr10, hlg, hdr10Plus }

    public var decoders: [Decoder] = []
    /// Sound the TV or receiver decodes itself, as MIME types. Empty while headphones or Bluetooth have the sound.
    public var audioPassThrough: Set<String> = []
    /// What the screen shows now; empty for one without HDR.
    public var hdr: Set<Hdr> = []
    /// The memory Android means for the whole app; 0 when it isn't known.
    public var appMemoryMB = 0

    /// The best video decoder for a MIME type: hardware first, then the larger one.
    public func videoDecoder(for mimeType: String) -> Decoder? {
        decoders.filter { $0.isVideo && $0.mimeType == mimeType }.max { ($0.isHardware ? 1 : 0, $0.maxHeight) < ($1.isHardware ? 1 : 0, $1.maxHeight) }
    }

    /// Reads DeviceMedia.kt's lines.
    init(lines: String) {
        for line in lines.split(separator: "\n") {
            let p = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            switch p[0] {
            case "decoder" where p.count == 8:
                decoders.append(Decoder(name: p[1], mimeType: p[2], isHardware: p[3] == "1", maxWidth: Int(p[4]) ?? 0, maxHeight: Int(p[5]) ?? 0,
                                        maxChannels: Int(p[6]) ?? 0, profiles: p[7].split(separator: ",").compactMap(Self.profile)))
            case "pass" where p.count == 2: audioPassThrough.insert(p[1])
            case "hdr" where p.count == 2: if let kind = Hdr(rawValue: p[1]) { hdr.insert(kind) }
            case "memory" where p.count == 2: appMemoryMB = Int(p[1]) ?? 0
            default: break
            }
        }
    }
    private static func profile(_ text: Substring) -> Decoder.Profile? {
        let p = text.split(separator: ":").compactMap { Int($0) }
        return p.count == 2 ? Decoder.Profile(profile: p[0], maxLevel: p[1]) : nil
    }

    #if os(Android)
    /// Asks Android. The decoders are read once; the screen and the sound outputs each time, for they change with a cable or headphones.
    public init(context: JavaObject) {
        self.init(lines: JavaObject.call("dev.swiftmultiplatform.player.DeviceMedia", "describe", .object(context)).string ?? "")
    }
    #endif
}
