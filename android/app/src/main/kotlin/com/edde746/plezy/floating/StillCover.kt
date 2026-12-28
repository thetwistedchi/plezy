package com.edde746.plezy.floating

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.PixelCopy
import android.view.View
import android.view.ViewGroup

/**
 * Fork: a still picture of one window, laid over the one the video moves
 * into. A WebView that changes windows is black until it has drawn there
 * once, which showed as a flicker.
 */
@SuppressLint("ViewConstructor")
class StillCover(context: Context, private val picture: Bitmap) : View(context) {
  private val at = IntArray(2)
  private var lifted = false

  init {
    importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
  }

  override fun onDraw(canvas: Canvas) {
    // Turned meanwhile: the picture doesn't fit any more.
    if (rootView.width != picture.width || rootView.height != picture.height) return
    getLocationInWindow(at)
    canvas.drawBitmap(picture, -at[0].toFloat(), -at[1].toFloat(), null)
  }

  /** Fades out and goes; [then] runs afterwards. */
  fun lift(then: () -> Unit = {}) {
    if (lifted) return
    lifted = true
    animate().alpha(0f).setDuration(FADE_MS).start()
    // Not the animation's own end, which waits while the window is hidden.
    main.postDelayed({
      (parent as? ViewGroup)?.removeView(this)
      then()
    }, FADE_MS)
  }

  companion object {
    private const val TAG = "FloatingVideo"
    private const val FADE_MS = 80L
    private const val TAKE_TIMEOUT_MS = 150L

    /** Points looked at in each direction, see [isBlack]. */
    private const val SAMPLES = 16

    private val main = Handler(Looper.getMainLooper())

    /** The window of [activity] as it looks now; null when there is nothing worth showing. */
    fun take(activity: Activity, done: (Bitmap?) -> Unit) {
      val decor = activity.window.decorView
      if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || decor.width <= 0 || decor.height <= 0) return done(null)
      var waiting = true
      fun answer(picture: Bitmap?, why: String) {
        if (!waiting) return
        waiting = false
        Log.i(TAG, "Still picture: $why")
        done(picture)
      }
      try {
        val picture = Bitmap.createBitmap(decor.width, decor.height, Bitmap.Config.ARGB_8888)
        PixelCopy.request(activity.window, picture, { result ->
          when {
            result != PixelCopy.SUCCESS -> answer(null, "none ($result)")
            isBlack(picture) -> answer(null, "none (black)")
            else -> answer(picture, "${picture.width}x${picture.height}")
          }
        }, main)
        main.postDelayed({ answer(null, "none (too slow)") }, TAKE_TIMEOUT_MS)
      } catch (e: IllegalArgumentException) {
        answer(null, "none (${e.message})")
      } catch (_: OutOfMemoryError) {
        answer(null, "none (memory)")
      }
    }

    /**
     * Some devices show videos in a layer of their own, which is missing in
     * the picture. And a dark scene needs no cover.
     */
    private fun isBlack(picture: Bitmap): Boolean {
      var colored = 0
      for (x in 1..SAMPLES) {
        for (y in 1..SAMPLES) {
          val pixel = picture.getPixel(picture.width * x / (SAMPLES + 1), picture.height * y / (SAMPLES + 1))
          if (pixel and 0xFFFFFF != 0) colored++
        }
      }
      // The player's controls alone don't make a picture.
      return colored * 8 < SAMPLES * SAMPLES
    }
  }
}
