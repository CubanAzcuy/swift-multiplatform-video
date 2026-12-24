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
// Modified for SwiftMultiplatform: the Kotlin half of ExoPlayerEngine.android.swift.
@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)

package dev.swiftmultiplatform.player

import android.app.Activity
import android.app.Application
import android.app.PictureInPictureParams
import android.app.UiModeManager
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Rational
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.common.VideoSize
import androidx.media3.common.text.CueGroup
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.MediaSession
import java.io.File
import java.util.Locale
import java.util.UUID

internal tailrec fun Context.activity(): Activity? = this as? Activity ?: (this as? ContextWrapper)?.baseContext?.activity()

/**
 * One Swift player engine. As Media3's guide says, the ExoPlayer is made when the activity starts and released when it stops
 * (unless it plays in the background), and goes on from where it was. Main thread only.
 */
class SwiftPlayer(private val context: Context, private val withSession: Boolean, private val background: Boolean, private val pip: Boolean,
                  private val loops: Boolean, private var muted: Boolean) {
    interface Listener {
        fun onState(state: Int, playWhenReady: Boolean, position: Long, duration: Long, buffered: Long, speed: Float, width: Int, height: Int, fullScreen: Boolean, error: String)
        fun onTracks(tracks: String)
        fun onCue(text: String)
        fun onPictureInPicture(on: Boolean)
    }

    private val activity = context.activity()
    private val main = Handler(Looper.getMainLooper())
    private var listener: Listener? = null
    private var player: ExoPlayer? = null
    private var session: MediaSession? = null
    private var surface: PlayerSurface? = null
    // What a new ExoPlayer starts from.
    private var item: MediaItem? = null
    private var headers = mapOf<String, String>()
    private var builtWith = mapOf<String, String>()
    private var position = 0L
    private var playWhenReady = true
    private var speed = 1f
    private var selection: TrackSelectionParameters? = null
    private var fullScreen = false
    private var orientationBefore = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
    private var released = false

    private val tick = object : Runnable {
        override fun run() { report(); if (player?.isPlaying == true || player?.playbackState == Player.STATE_BUFFERING) main.postDelayed(this, 250) }
    }
    private val events = object : Player.Listener {
        override fun onEvents(p: Player, events: Player.Events) {
            main.removeCallbacks(tick); tick.run()
            if (events.containsAny(Player.EVENT_IS_PLAYING_CHANGED, Player.EVENT_VIDEO_SIZE_CHANGED)) { surface?.playing(p.isPlaying); updatePip() }
        }
        override fun onTracksChanged(tracks: androidx.media3.common.Tracks) { listener?.onTracks(describe(tracks)) }
        override fun onCues(cues: CueGroup) { listener?.onCue(cues.cues.mapNotNull { it.text?.toString() }.joinToString("\n")) }
        override fun onVideoSizeChanged(size: VideoSize) { surface?.videoSize(size) }
    }
    private val lifecycle = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityStarted(a: Activity) { if (a === activity && player == null && item != null) build() }
        override fun onActivityStopped(a: Activity) { if (a === activity && !background) stop() }
        override fun onActivityDestroyed(a: Activity) { if (a === activity) release() }
        override fun onActivityCreated(a: Activity, state: Bundle?) {}
        override fun onActivityResumed(a: Activity) {}
        override fun onActivityPaused(a: Activity) {}
        override fun onActivitySaveInstanceState(a: Activity, state: Bundle) {}
    }

    init { activity?.application?.registerActivityLifecycleCallbacks(lifecycle) }

    fun setListener(l: Listener) { listener = l }

    /** [headers] and [subtitles]: a line each, parts with tabs between. */
    fun open(url: String, headers: String, startMs: Long, title: String, mimeType: String, subtitles: String) {
        if (released) return
        this.headers = headers.split('\n').filter { '\t' in it }.associate { it.substringBefore('\t') to it.substringAfter('\t') }
        val extra = subtitles.split('\n').map { it.split('\t') }.filter { it.size == 4 }.map { (u, mime, language, label) ->
            MediaItem.SubtitleConfiguration.Builder(uri(u)).setMimeType(mime)
                .setLanguage(language.ifEmpty { null }).setLabel(label.ifEmpty { null }).build()
        }
        item = MediaItem.Builder().setUri(uri(url)).setMimeType(mimeType.ifEmpty { null }).setSubtitleConfigurations(extra)
            .setMediaMetadata(MediaMetadata.Builder().setTitle(title.ifEmpty { null }).build()).build()
        position = startMs; playWhenReady = true; selection = null
        listener?.onTracks(""); listener?.onCue("")
        // The headers belong to the data source: with others it takes another player, and so does a session, which shows the title.
        val p = player
        if (p != null && !withSession && this.headers == builtWith) {
            p.trackSelectionParameters = TrackSelectionParameters.DEFAULT
            p.setMediaItem(item!!, position); p.playWhenReady = true; p.prepare()
        } else { dispose(); build() }
    }
    private fun uri(s: String): Uri = when {
        s.startsWith("asset:") && !s.startsWith("asset://") -> Uri.parse("asset:///" + s.removePrefix("asset:"))
        s.startsWith("/") -> Uri.fromFile(File(s))
        else -> Uri.parse(s)
    }

    private fun build() {
        val item = item ?: return
        // With headers (a login token, perhaps) no redirect leads from https to http: they would go along.
        val http = DefaultHttpDataSource.Factory().setAllowCrossProtocolRedirects(headers.isEmpty()).setDefaultRequestProperties(headers)
        val p = ExoPlayer.Builder(context).setMediaSourceFactory(DefaultMediaSourceFactory(DefaultDataSource.Factory(context, http))).build()
        // Audio focus, and a pause when the headphones are pulled out.
        sound(p)
        if (loops) p.repeatMode = Player.REPEAT_MODE_ONE
        builtWith = headers
        p.setHandleAudioBecomingNoisy(true)
        if (background) p.setWakeMode(C.WAKE_MODE_NETWORK)
        p.addListener(events)
        selection?.let { p.trackSelectionParameters = it }
        p.setMediaItem(item, position); p.setPlaybackSpeed(speed); p.playWhenReady = playWhenReady; p.prepare()
        player = p
        surface?.let { p.setVideoSurfaceView(it.view) }
        if (withSession) {
            val s = MediaSession.Builder(context, p).setId("compose-${UUID.randomUUID()}").build()
            session = s
            if (background) { PlaybackService.current = s; context.startService(Intent(context, PlaybackService::class.java)) }
        }
        tick.run()
    }
    private fun stop() {
        player?.let { position = it.currentPosition; playWhenReady = it.playWhenReady; selection = it.trackSelectionParameters }
        dispose()
    }
    private fun dispose() {
        main.removeCallbacks(tick)
        session?.let {
            if (PlaybackService.current === it) { PlaybackService.current = null; context.stopService(Intent(context, PlaybackService::class.java)) }
            it.release()
        }
        session = null
        player?.release(); player = null
        surface?.playing(false)
    }
    fun release() {
        if (released) return
        if (fullScreen) setFullScreen(false)
        released = true; item = null
        dispose(); updatePip()
        surface?.player = null; surface = null
        listener = null
        activity?.application?.unregisterActivityLifecycleCallbacks(lifecycle)
    }

    fun play() {
        playWhenReady = true
        player?.let { if (it.playbackState == Player.STATE_ENDED) it.seekTo(0); if (it.playbackState == Player.STATE_IDLE) it.prepare(); it.play() }
    }
    fun pause() { playWhenReady = false; player?.pause() }
    fun seekTo(ms: Long) { position = ms; player?.seekTo(ms); report() }
    fun setMuted(muted: Boolean) { this.muted = muted; player?.let { sound(it) } }
    /** Without sound it doesn't ask for the audio focus: another app's music, and other players here, go on. */
    private fun sound(p: ExoPlayer) {
        p.setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(), !muted)
        p.volume = if (muted) 0f else 1f
    }
    fun setSpeed(speed: Float) { this.speed = speed; player?.setPlaybackSpeed(speed); report() }

    private fun report() {
        val p = player ?: return
        val size = p.videoSize
        val error: PlaybackException? = p.playerError
        listener?.onState(p.playbackState, p.playWhenReady, p.currentPosition, p.duration.let { if (it == C.TIME_UNSET) 0 else it }, p.bufferedPosition,
            p.playbackParameters.speed, size.width, size.height, fullScreen, error?.let { it.cause?.message?.let { m -> "${it.errorCodeName}: $m" } ?: it.errorCodeName } ?: "")
    }

    // Tracks: "group:track" is a track's id.
    private fun type(kind: Int) = when (kind) { 0 -> C.TRACK_TYPE_VIDEO; 1 -> C.TRACK_TYPE_AUDIO; else -> C.TRACK_TYPE_TEXT }
    private fun describe(tracks: androidx.media3.common.Tracks): String {
        val lines = ArrayList<String>()
        tracks.groups.forEachIndexed { g, group ->
            val kind = when (group.type) { C.TRACK_TYPE_VIDEO -> 0; C.TRACK_TYPE_AUDIO -> 1; C.TRACK_TYPE_TEXT -> 2; else -> return@forEachIndexed }
            for (t in 0 until group.length) {
                if (!group.isTrackSupported(t)) continue
                val f = group.getTrackFormat(t)
                val language = f.language?.takeIf { it != "und" } ?: ""
                val label = f.label ?: if (kind == 0 && f.height > 0) "${f.height}p" else if (language.isNotEmpty()) Locale.forLanguageTag(language).displayLanguage else "Track ${lines.size + 1}"
                lines += "$kind\t$g:$t\t$language\t${if (group.isTrackSelected(t)) 1 else 0}\t${label.replace('\t', ' ').replace('\n', ' ')}"
            }
        }
        return lines.joinToString("\n")
    }
    /** [id] null: subtitles off; for audio and video the player chooses again. */
    fun selectTrack(kind: Int, id: String?) {
        val p = player ?: return
        val type = type(kind)
        val b = p.trackSelectionParameters.buildUpon().clearOverridesOfType(type).setTrackTypeDisabled(type, id == null && type == C.TRACK_TYPE_TEXT)
        if (id != null) {
            val group = p.currentTracks.groups.getOrNull(id.substringBefore(':').toInt()) ?: return
            b.addOverride(TrackSelectionOverride(group.mediaTrackGroup, id.substringAfter(':').toInt()))
        }
        p.trackSelectionParameters = b.build()
    }

    // The surface the picture goes to.
    internal fun attach(s: PlayerSurface) {
        if (surface === s) return
        surface?.player = null
        surface = s
        player?.let { it.setVideoSurfaceView(s.view); s.videoSize(it.videoSize); s.playing(it.isPlaying) }
        updatePip()
    }
    internal fun detach(s: PlayerSurface) {
        if (surface !== s) return
        player?.clearVideoSurfaceView(s.view)
        surface = null
        updatePip()
    }

    // Picture in picture.
    fun supportsPictureInPicture() = pip && activity?.packageManager?.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE) == true
    private fun pipParams(): PictureInPictureParams {
        val b = PictureInPictureParams.Builder()
        val size = player?.videoSize
        // Android takes nothing narrower or wider than 1:2.39 and 2.39:1.
        if (size != null && size.width > 0 && size.height > 0) b.setAspectRatio(Rational((size.width.toFloat() / size.height).coerceIn(0.42f, 2.38f).times(1000).toInt(), 1000))
        if (Build.VERSION.SDK_INT >= 31) b.setAutoEnterEnabled(player?.isPlaying == true && surface != null)
        return b.build()
    }
    private fun updatePip() { if (supportsPictureInPicture()) runCatching { activity?.setPictureInPictureParams(pipParams()) } }
    fun enterPictureInPicture() { if (supportsPictureInPicture()) runCatching { activity?.enterPictureInPictureMode(pipParams()) }.onFailure { android.util.Log.w("Compose", "No picture in picture", it) } }
    internal fun pictureInPicture(on: Boolean) { listener?.onPictureInPicture(on) }

    fun setFullScreen(on: Boolean) {
        val a = activity ?: return
        if (on == fullScreen) return
        fullScreen = on
        val tv = a.getSystemService(UiModeManager::class.java).currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
        if (Build.VERSION.SDK_INT >= 30) a.window.insetsController?.let {
            it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            if (on) it.hide(WindowInsets.Type.systemBars()) else it.show(WindowInsets.Type.systemBars())
        } else @Suppress("DEPRECATION") {
            val flags = View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            a.window.decorView.let { it.systemUiVisibility = if (on) it.systemUiVisibility or flags else it.systemUiVisibility and flags.inv() }
        }
        val size = player?.videoSize
        if (!tv) {
            if (on && size != null && size.width > size.height) { orientationBefore = a.requestedOrientation; a.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE }
            else if (!on) a.requestedOrientation = orientationBefore
        }
        if (player == null) listener?.onState(Player.STATE_IDLE, false, position, 0, 0, speed, 0, 0, on, "") else report()
    }
}
