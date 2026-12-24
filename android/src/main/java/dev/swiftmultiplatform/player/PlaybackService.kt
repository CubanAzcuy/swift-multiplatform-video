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
// Modified for SwiftMultiplatform: the foreground service of a player that goes on in the background (Media3's MediaSessionService).
@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)

package dev.swiftmultiplatform.player

import android.content.Intent
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService

class PlaybackService : MediaSessionService() {
    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = current
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Started by the player itself, with no controller connected: the session has to be handed over.
        current?.let { if (!isSessionAdded(it)) addSession(it) }
        return super.onStartCommand(intent, flags, startId)
    }
    /** Swiped away from the recents: nothing goes on playing unnoticed. */
    override fun onTaskRemoved(rootIntent: Intent?) = pauseAllPlayersAndStopSelf()

    internal companion object { var current: MediaSession? = null }
}
