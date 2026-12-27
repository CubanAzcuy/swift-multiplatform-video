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
// Modified for SwiftMultiplatform: what an app asks of a player when it makes one.

public struct PlayerOptions: Hashable, Sendable {
    /// A media session: media keys, Assistant and the TV's "now playing" reach the player. On Apple the lock screen, Control Center,
    /// headphones and the Apple TV remote.
    public var mediaSession: Bool
    /// Goes on playing with a notification after the app is left (a foreground service). Turns `mediaSession` on.
    /// On Apple the app's Info.plist needs `UIBackgroundModes: [audio]`; the sound goes on, the picture comes back with the app.
    public var backgroundPlayback: Bool
    /// Leaving the app while it plays shrinks it to a corner. The activity needs `android:supportsPictureInPicture="true"` and
    /// `android:configChanges="orientation|screenSize|smallestScreenSize|screenLayout"`, or it is made anew and the player with it.
    public var pictureInPicture: Bool
    /// Starts again at the end.
    public var loops: Bool
    /// Starts without sound, and leaves another app's music alone until `setMuted(false)`.
    public var muted: Bool
    /// Android: how many bytes of a video are held at most, the part already played among them; nil is Media3's own limit, 144 MB for
    /// most videos. A TV box may give a whole app less than 200 MB (`DeviceMedia.appMemoryMB`). On other platforms it does nothing yet.
    public var bufferBytes: Int?
    /// Android: how much of what was played is kept, so that going back over it fetches nothing. nil: nothing is kept.
    public var backBufferMs: Int?
    /// false: nothing outside the app goes back in the video, not media keys, Assistant, headphones or picture in picture. Going forward,
    /// play and pause still work (in picture in picture on Apple only play and pause), except where AetherEngine plays (iPhone, iPad, Apple TV): it takes all of the system's commands or
    /// none, so there it takes none. The app's own controls and `seek` aren't affected.
    public var sessionGoesBack: Bool
    public init(mediaSession: Bool = false, backgroundPlayback: Bool = false, pictureInPicture: Bool = false, loops: Bool = false, muted: Bool = false,
                bufferBytes: Int? = nil, backBufferMs: Int? = nil, sessionGoesBack: Bool = true) {
        self.mediaSession = mediaSession || backgroundPlayback; self.backgroundPlayback = backgroundPlayback; self.pictureInPicture = pictureInPicture
        self.loops = loops; self.muted = muted
        self.bufferBytes = bufferBytes; self.backBufferMs = backBufferMs; self.sessionGoesBack = sessionGoesBack
    }
}
