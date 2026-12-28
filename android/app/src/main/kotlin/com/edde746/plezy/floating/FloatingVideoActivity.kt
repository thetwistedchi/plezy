package com.edde746.plezy.floating

import android.app.Activity
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Rect
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.util.Rational
import android.view.MotionEvent
import android.view.ViewTreeObserver
import android.widget.FrameLayout
import androidx.annotation.RequiresApi
import com.edde746.plezy.R

/**
 * Fork: the screen that floats ([FloatingVideo]). It opens over the player
 * looking just like it (the video on black), then shrinks into Android's
 * picture-in-picture window. Moving, resizing and closing that window is
 * Android's; the buttons in it are the player's.
 */
@RequiresApi(Build.VERSION_CODES.O)
class FloatingVideoActivity : Activity() {
  private companion object {
    const val TAG = "FloatingVideo"
    const val ACTION = "com.edde746.plezy.FLOATING_VIDEO"
    const val EXTRA_COMMAND = "command"

    /** Shrinks by itself when the page beneath takes longer than this. */
    const val SHRINK_AFTER_MS = 700L

    /** Frames until the video has surely been drawn in this window. */
    const val FRAMES_TO_SHOW = 3

    /** Between leaving picture-in-picture and knowing whether it was closed. */
    const val SETTLE_MS = 150L

    /** Android's limits for the window's shape. */
    const val WIDEST = 2.39f
  }

  private val main = Handler(Looper.getMainLooper())
  private var container: FrameLayout? = null
  private var receiver: BroadcastReceiver? = null
  private var started = false
  private var resumed = false
  private var shown = false

  /** What Plezy showed, until the video is here. */
  private var cover: StillCover? = null
  private var wantsShrink = false
  private var shrunk = false

  /** The app took the video back, or the window was closed. */
  private var done = false

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    val video = VideoFrame(this)
    FloatingVideo.hostLook?.let { applyLook(it) }
    val root = FrameLayout(this)
    root.addView(video, FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT)
    val still = StillCover(this)
    root.addView(still, FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT)
    setContentView(root)
    container = video
    // Restored by the system without its player: nothing to show.
    if (savedInstanceState != null || !FloatingVideo.isExpected) {
      dismiss()
      return
    }
    // Once this window is on screen, the video moves in.
    video.viewTreeObserver.addOnPreDrawListener(object : ViewTreeObserver.OnPreDrawListener {
      override fun onPreDraw(): Boolean {
        // Until then the screen shows Plezy: better than a black window.
        if (!done && FloatingVideo.isExpected && !FloatingVideo.pictureTaken) return false
        video.viewTreeObserver.removeOnPreDrawListener(this)
        FloatingVideo.picture?.let {
          still.picture = it
          cover = still
        }
        main.postDelayed({ takeVideo(video) }, FloatingVideo.ON_SCREEN_MS)
        return true
      }
    })
  }

  private fun takeVideo(video: FrameLayout) {
    if (done) return
    if (!FloatingVideo.onReady(this, video, onDrawn = ::uncover)) {
      dismiss()
      return
    }
    listenToButtons()
    // It shrinks from what it shows, so the video is drawn here first.
    afterFrames(video, FRAMES_TO_SHOW) {
      if (done) return@afterFrames
      shown = true
      FloatingVideo.onShown(this)
      if (wantsShrink) shrink()
      main.postDelayed({ shrink() }, SHRINK_AFTER_MS)
    }
  }

  /** The video shows: the still picture over it goes. */
  private fun uncover() {
    cover?.lift {
      cover = null
      if (wantsShrink) shrink()
    }
  }

  private fun afterFrames(view: FrameLayout, frames: Int, then: () -> Unit) {
    if (frames <= 0) then() else view.postOnAnimation { afterFrames(view, frames - 1, then) }
  }

  /** The bars and the orientation as in the player it opens over. */
  @Suppress("DEPRECATION")
  private fun applyLook(look: FloatingVideo.HostLook) {
    requestedOrientation = look.orientation
    window.decorView.systemUiVisibility = look.systemUi
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
      window.attributes = window.attributes.apply { layoutInDisplayCutoutMode = look.cutoutMode }
    }
  }

  override fun onStart() {
    super.onStart()
    started = true
  }

  override fun onResume() {
    super.onResume()
    resumed = true
    if (wantsShrink) shrink()
  }

  override fun onPause() {
    resumed = false
    super.onPause()
  }

  override fun onStop() {
    started = false
    super.onStop()
  }

  override fun onDestroy() {
    receiver?.let { unregisterReceiver(it) }
    receiver = null
    main.removeCallbacksAndMessages(null)
    if (!done) {
      done = true
      FloatingVideo.onClosed(this)
    }
    super.onDestroy()
  }

  /** Into the small window. */
  fun shrink() {
    if (done || shrunk) return
    // Android only shrinks a screen that is in front.
    if (!resumed || !shown || cover != null) {
      wantsShrink = true
      return
    }
    wantsShrink = false
    val ok = try {
      enterPictureInPictureMode(params())
    } catch (e: Exception) {
      Log.w(TAG, "Not shrunk", e)
      false
    }
    if (ok) shrunk = true else FloatingVideo.onExpand(this, failed = true)
  }

  /** New video, or play and pause changed. */
  fun refresh() {
    if (done) return
    try {
      setPictureInPictureParams(params())
    } catch (e: Exception) {
      Log.w(TAG, "Buttons not updated: ${e.message}")
    }
  }

  /** Goes away without telling the app, which knows. */
  @Suppress("DEPRECATION")
  fun dismiss() {
    done = true
    finish()
    overridePendingTransition(0, 0)
  }

  override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
    super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
    Log.i(TAG, "Small: $isInPictureInPictureMode (${newConfig.screenWidthDp}x${newConfig.screenHeightDp} dp)")
    if (done) return
    if (isInPictureInPictureMode) {
      // Back at full size this window would hide Plezy completely: Android
      // then stops Plezy and shows its last picture of it while it starts
      // again (its page flashed over the video). Behind a window that counts
      // as see-through, Plezy goes on.
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) setTranslucent(true)
      return
    }
    // The cross stops the screen, the full-size button doesn't. Some systems
    // stop it only after this call.
    main.postDelayed({
      if (done || this.isInPictureInPictureMode) return@postDelayed
      if (started) {
        FloatingVideo.onExpand(this)
      } else {
        done = true
        FloatingVideo.onClosed(this)
        finish()
      }
    }, if (started) SETTLE_MS else 0)
  }

  private fun params(): PictureInPictureParams {
    val state = FloatingVideo.state
    val ratio = state.ratio
    val builder = PictureInPictureParams.Builder()
      .setAspectRatio(
        when {
          ratio > WIDEST -> Rational(239, 100)
          ratio < 1 / WIDEST -> Rational(100, 239)
          else -> Rational((ratio * 1000).toInt(), 1000)
        }
      )
      .setActions(buttons(state))
    // Where the picture is on the full screen: it shrinks from there.
    videoRect(ratio)?.let { builder.setSourceRectHint(it) }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) builder.setTitle(state.title)
    return builder.build()
  }

  private fun videoRect(ratio: Float): Rect? {
    val view = container ?: return null
    if (isInPictureInPictureMode || view.width <= 0 || view.height <= 0) return null
    val at = IntArray(2)
    view.getLocationOnScreen(at)
    var width = view.width
    var height = (width / ratio).toInt()
    if (height > view.height) {
      height = view.height
      width = (height * ratio).toInt()
    }
    val left = at[0] + (view.width - width) / 2
    val top = at[1] + (view.height - height) / 2
    return Rect(left, top, left + width, top + height)
  }

  /** Play or pause in the middle; next and previous once there is a queue. */
  private fun buttons(state: FloatingVideo.State): List<RemoteAction> {
    val play = if (state.playing) {
      button("pause", R.drawable.ic_floating_pause, 1, state)
    } else {
      button("play", R.drawable.ic_floating_play, 2, state)
    }
    if (!state.hasPrevious && !state.hasNext || maxNumPictureInPictureActions < 3) return listOf(play)
    return listOf(
      button("previous", R.drawable.ic_floating_previous, 3, state).apply { isEnabled = state.hasPrevious },
      play,
      button("next", R.drawable.ic_floating_next, 4, state).apply { isEnabled = state.hasNext },
    )
  }

  private fun button(command: String, icon: Int, code: Int, state: FloatingVideo.State): RemoteAction {
    val label = state.labels[command] ?: command
    val intent = Intent(ACTION).setPackage(packageName).putExtra(EXTRA_COMMAND, command)
    val tapped = PendingIntent.getBroadcast(this, code, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    return RemoteAction(Icon.createWithResource(this, icon), label, label, tapped)
  }

  private fun listenToButtons() {
    val created = object : BroadcastReceiver() {
      override fun onReceive(context: Context, intent: Intent) {
        intent.getStringExtra(EXTRA_COMMAND)?.let { FloatingVideo.listener?.invoke(it) }
      }
    }
    receiver = created
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
      registerReceiver(created, IntentFilter(ACTION), RECEIVER_NOT_EXPORTED)
    } else {
      @Suppress("UnspecifiedRegisterReceiverFlag")
      registerReceiver(created, IntentFilter(ACTION))
    }
  }

  /** Holds the video; touches never reach it (YouTube's own player). */
  private class VideoFrame(context: Context) : FrameLayout(context) {
    init {
      setBackgroundColor(Color.BLACK)
      descendantFocusability = FOCUS_BLOCK_DESCENDANTS
    }

    override fun onInterceptTouchEvent(event: MotionEvent) = true
  }
}
