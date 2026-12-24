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
// Modified for SwiftMultiplatform: the view behind VideoSurface.
package dev.swiftmultiplatform.player

import android.content.Context
import android.content.res.Configuration
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import androidx.media3.common.VideoSize

/**
 * A SurfaceView, which lies below the app's window and shows through the hole it punches where it is drawn. It is as large as
 * the picture is to be: inside this view (fit), over all of it with the rest cut off (fill), or just its size (stretch).
 */
class PlayerSurface(context: Context) : ViewGroup(context) {
    internal val view = SurfaceView(context)
    internal var player: SwiftPlayer? = null
    private var mode = 0
    private var aspect = 0f

    init { addView(view); importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS }

    fun attach(p: SwiftPlayer?) {
        if (player !== p) player?.detach(this)
        player = p
        p?.attach(this)
    }
    /** 0 fit, 1 fill, 2 stretch. */
    fun setContentMode(mode: Int) { if (this.mode != mode) { this.mode = mode; relayout() } }
    internal fun videoSize(s: VideoSize) {
        if (s.width == 0 || s.height == 0) return
        // The surface has the video's own size and Android scales it to the view. Sized to the view instead, it only takes a
        // new size with the next frame: a paused or ended video would stay small after the phone is turned.
        view.holder.setFixedSize(s.width, s.height)
        val a = s.width * s.pixelWidthHeightRatio / s.height
        if (a != aspect) { aspect = a; relayout() }
    }
    internal fun playing(on: Boolean) { keepScreenOn = on }
    private fun relayout() { place(); requestLayout(); invalidate() }

    override fun onMeasure(w: Int, h: Int) = setMeasuredDimension(MeasureSpec.getSize(w), MeasureSpec.getSize(h))
    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) = place()
    private fun place() {
        val w = width; val h = height
        if (w == 0 || h == 0) return
        var cw = w; var ch = h
        if (aspect > 0 && mode != 2) {
            val wider = aspect > w.toFloat() / h
            if (wider == (mode == 0)) ch = Math.round(w / aspect) else cw = Math.round(h * aspect)
        }
        view.measure(MeasureSpec.makeMeasureSpec(cw, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(ch, MeasureSpec.EXACTLY))
        view.layout((w - cw) / 2, (h - ch) / 2, (w - cw) / 2 + cw, (h - ch) / 2 + ch)
    }
    override fun onConfigurationChanged(c: Configuration) {
        super.onConfigurationChanged(c)
        context.activity()?.let { player?.pictureInPicture(it.isInPictureInPictureMode) }
    }
}
