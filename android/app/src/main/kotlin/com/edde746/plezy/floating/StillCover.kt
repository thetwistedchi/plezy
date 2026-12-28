package com.edde746.plezy.floating

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.PixelCopy
import android.view.View
import android.view.ViewGroup
import androidx.annotation.RequiresApi

/**
 * Fork: a still picture of one window, laid over the one the video moves
 * into. A WebView that changes windows is black until it has drawn there
 * once, which showed as a flicker.
 */
@SuppressLint("ViewConstructor")
class StillCover(context: Context) : View(context) {
  private val at = IntArray(2)
  private var lifted = false

  /** Nothing is drawn without one. */
  var picture: Bitmap? = null
    set(value) {
      field = value
      invalidate()
    }

  init {
    importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
  }

  override fun onDraw(canvas: Canvas) {
    val picture = picture ?: return
    // Turned meanwhile: the picture doesn't fit any more.
    if (rootView.width != picture.width || rootView.height != picture.height) return
    getLocationInWindow(at)
    canvas.drawBitmap(picture, -at[0].toFloat(), -at[1].toFloat(), null)
    drawnOnce?.let { main.post(it) }
    drawnOnce = null
  }

  private var drawnOnce: Runnable? = null

  /** Runs [then] once this was drawn, or after [atMost] ms: a hidden window doesn't draw. */
  fun onceDrawn(atMost: Long, then: () -> Unit) {
    var waiting = true
    val once = Runnable {
      if (waiting) {
        waiting = false
        then()
      }
    }
    drawnOnce = once
    main.postDelayed(once, atMost)
    invalidate()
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
    private const val TAKE_TIMEOUT_MS = 250L

    /** Points looked at in each direction, see [isBlack]. */
    private const val SAMPLES = 16

    private val main = Handler(Looper.getMainLooper())

    /** Copying a window takes a moment, which the app mustn't stand still for. */
    private val worker by lazy { Handler(HandlerThread("plezy-still").apply { start() }.looper) }

    /** The window of [activity] as it looks now; null when there is nothing worth showing. */
    fun take(activity: Activity, done: (Bitmap?) -> Unit) {
      val decor = activity.window.decorView
      val width = decor.width
      val height = decor.height
      if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || width <= 0 || height <= 0) return done(null)
      val window = activity.window
      val began = SystemClock.elapsedRealtime()
      var waiting = true
      fun answer(picture: Bitmap?, what: String) {
        if (!waiting) return
        waiting = false
        Log.i(TAG, "Still picture: $what after ${SystemClock.elapsedRealtime() - began} ms")
        done(picture)
      }
      main.postDelayed({ answer(null, "none (too slow)") }, TAKE_TIMEOUT_MS)
      worker.post {
        fun tell(picture: Bitmap?, what: String) = main.post { answer(picture, what) }
        try {
          val copy = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
          PixelCopy.request(window, copy, { result ->
            when {
              result != PixelCopy.SUCCESS -> tell(null, "none ($result)")
              isBlack(copy) -> tell(null, "none (black)")
              else -> tell(forDrawing(copy), "${width}x$height")
            }
          }, worker)
        } catch (e: IllegalArgumentException) {
          tell(null, "none (${e.message})")
        } catch (_: OutOfMemoryError) {
          tell(null, "none (memory)")
        }
      }
    }

    /** On the graphics card already, so that drawing it doesn't take time either. */
    @RequiresApi(Build.VERSION_CODES.O)
    private fun forDrawing(copy: Bitmap): Bitmap = try {
      copy.copy(Bitmap.Config.HARDWARE, false) ?: copy
    } catch (_: OutOfMemoryError) {
      copy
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
