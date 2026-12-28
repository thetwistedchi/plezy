package com.edde746.plezy.floating

import android.app.Activity
import android.app.ActivityManager
import android.app.ActivityOptions
import android.app.AppOpsManager
import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.ViewGroup
import android.widget.FrameLayout
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/** Fork: a player whose video can move into the floating window. */
interface FloatingVideoSource {
  /**
   * Puts the video into [container]. Its window is on screen already, so the
   * view changes windows in one step: a WebView that is without a visible
   * window even for a moment pauses its video.
   */
  fun attachFloating(container: FrameLayout)

  /** Takes it back into the player's page. */
  fun detachFloating()

  /** Calls [done] once the video is ready to be drawn where it is now. */
  fun whenDrawn(done: () -> Unit) = done()

  /** Another video, or its shape became known ([FloatingVideo.state]). */
  fun floatingChanged() {}
}

/**
 * Fork: the floating video on phones and tablets (Dart: FloatingVideo).
 *
 * Android's picture-in-picture shrinks a whole screen, so with the player in
 * Plezy's own screen the app couldn't be used meanwhile. The video therefore
 * moves into a screen of its own ([FloatingVideoActivity]), and only that one
 * floats: over Plezy's pages, and over other apps once Plezy is left.
 */
object FloatingVideo {
  private const val TAG = "FloatingVideo"
  private const val OPEN_TIMEOUT_MS = 4000L

  /** From "ready to be drawn" to surely on screen, and the most it may take. */
  private const val DRAWN_MS = 100L
  private const val DRAWN_TIMEOUT_MS = 500L

  /**
   * From a window's first drawing to its being on screen. The video leaves
   * the other window only then: that one is black without it.
   */
  const val ON_SCREEN_MS = 50L
  private const val HOST_TIMEOUT_MS = 1000L
  private const val COVER_DRAWN_MS = 100L

  /** However long the way back takes, the page is not covered for longer. */
  private const val HOST_COVER_TIMEOUT_MS = 2500L

  /** What the window shows and offers. */
  data class State(
    val title: String = "",
    val width: Int = 16,
    val height: Int = 9,
    val playing: Boolean = false,
    val hasPrevious: Boolean = false,
    val hasNext: Boolean = false,
    /** Names of the buttons, for screen readers. */
    val labels: Map<String, String> = emptyMap(),
  ) {
    val ratio: Float get() = if (width > 0 && height > 0) width.toFloat() / height else 16f / 9f
  }

  private val main = Handler(Looper.getMainLooper())
  private val sources = mutableMapOf<String, FloatingVideoSource>()
  private var source: FloatingVideoSource? = null
  private var window: FloatingVideoActivity? = null
  private var hostTask = -1

  /** Between the button for full size and Plezy taking the video back. */
  private var expanding = false
  private var host = WeakReference<Activity>(null)

  /** What Plezy showed when the window was opened, for the window to begin with. */
  var picture: Bitmap? = null
    private set

  /** Whether [picture] is there, or known not to come. */
  var pictureTaken = false
    private set

  /** The window's last picture over the player's page, until the video is back. */
  private var hostCover: StillCover? = null

  /** Answers Dart's `open` once the video is in the window. */
  private var opening: ((Boolean) -> Unit)? = null

  var state = State()
    private set

  /** `expand`, `failed`, `closed` and the buttons, to Dart. */
  var listener: ((String) -> Unit)? = null

  /** The host's bars and orientation, so the window opens looking like it. */
  var hostLook: HostLook? = null
    private set

  data class HostLook(val systemUi: Int, val cutoutMode: Int, val orientation: Int)

  val isOpen: Boolean get() = window != null

  fun register(kind: String, source: FloatingVideoSource) {
    sources[kind] = source
  }

  fun unregister(kind: String, source: FloatingVideoSource) {
    if (sources[kind] !== source) return
    if (this.source === source) close()
    sources.remove(kind)
  }

  /** Whether the system has picture-in-picture and allows it for the app. */
  fun isAvailable(context: Context): Boolean {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
    val ui = context.getSystemService(Context.UI_MODE_SERVICE) as UiModeManager
    if (ui.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION) return false
    if (!context.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) return false
    val ops = context.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
    return try {
      @Suppress("DEPRECATION")
      ops.checkOpNoThrow(AppOpsManager.OPSTR_PICTURE_IN_PICTURE, context.applicationInfo.uid, context.packageName) ==
        AppOpsManager.MODE_ALLOWED
    } catch (_: Exception) {
      false
    }
  }

  @Suppress("DEPRECATION")
  fun open(host: Activity, kind: String, state: State, done: (Boolean) -> Unit) {
    val from = sources[kind]
    if (from == null || window != null || opening != null || !isAvailable(host)) return done(false)
    this.state = state
    source = from
    hostTask = host.taskId
    this.host = WeakReference(host)
    hostLook = HostLook(
      systemUi = host.window.decorView.systemUiVisibility,
      cutoutMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) host.window.attributes.layoutInDisplayCutoutMode else 0,
      orientation = host.requestedOrientation,
    )
    opening = done
    main.postDelayed(openTimeout, OPEN_TIMEOUT_MS)
    // Meanwhile the window opens; it only shows once the picture is there.
    pictureTaken = false
    StillCover.take(host) { taken ->
      // Not wanted any more.
      if (opening !== done) return@take
      picture = taken
      pictureTaken = true
    }
    openWindow(host)
  }

  private fun openWindow(host: Activity) {
    val intent = Intent(host, FloatingVideoActivity::class.java).addFlags(
      // No user action: opening it is not "leaving the app", which would send
      // Plezy itself into picture-in-picture.
      Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_USER_ACTION or Intent.FLAG_ACTIVITY_NO_ANIMATION
    )
    try {
      host.startActivity(intent, ActivityOptions.makeCustomAnimation(host, 0, 0).toBundle())
    } catch (e: Exception) {
      Log.w(TAG, "Not opened", e)
      answerOpen(false)
    }
  }

  private val openTimeout = Runnable {
    Log.w(TAG, "The window did not open")
    close()
  }

  private fun answerOpen(ok: Boolean) {
    main.removeCallbacks(openTimeout)
    val done = opening
    opening = null
    picture = null
    if (!ok) source = null
    done?.invoke(ok)
  }

  fun update(state: State) {
    if (this.state == state) return
    this.state = state
    if (window == null) return
    source?.floatingChanged()
    window?.refresh()
  }

  /** The page beneath is ready: the window may leave the full screen. */
  fun shrink() {
    window?.shrink()
  }

  /**
   * The player takes the video back. On the way to full size it stays in the
   * window until Plezy is on screen again.
   */
  fun giveBack(done: () -> Unit) {
    val page = host.get()
    if (!expanding || page == null) {
      close()
      return done()
    }
    val until = SystemClock.uptimeMillis() + HOST_TIMEOUT_MS
    fun look() {
      when {
        window == null -> done()
        page.hasWindowFocus() || SystemClock.uptimeMillis() > until -> main.postDelayed({
          close()
          done()
        }, ON_SCREEN_MS)
        else -> main.postDelayed({ look() }, 16)
      }
    }
    look()
  }

  /** The app takes the video back: the player shows it again, or is closed. */
  fun close() {
    val open = window
    window = null
    expanding = false
    if (open != null) {
      release()
      open.dismiss()
    }
    // A window still opening finds nobody waiting and goes away by itself.
    if (opening != null) answerOpen(false)
  }

  private fun release() {
    val from = source
    source = null
    from?.detachFloating()
    val cover = hostCover ?: return
    hostCover = null
    whenDrawn(from) { cover.lift() }
  }

  /** [then] runs once the video shows where it just moved to, or after a moment. */
  private fun whenDrawn(from: FloatingVideoSource?, then: () -> Unit) {
    var waiting = true
    fun ready() {
      if (!waiting) return
      waiting = false
      main.postDelayed({ then() }, DRAWN_MS)
    }
    main.postDelayed({ ready() }, DRAWN_TIMEOUT_MS)
    from?.whenDrawn { ready() } ?: ready()
  }

  // ---- From the window ----

  /** False when nobody waits for a window (opened too late, or by the system). */
  val isExpected: Boolean get() = opening != null && source != null && window == null

  /** The window is on screen: the video moves in. [onDrawn]: it shows there. */
  fun onReady(activity: FloatingVideoActivity, container: FrameLayout, onDrawn: () -> Unit): Boolean {
    if (!isExpected) return false
    window = activity
    source?.attachFloating(container)
    whenDrawn(source, onDrawn)
    Log.i(TAG, "Video moved into the window (${container.width}x${container.height})")
    return true
  }

  /** The video shows in it. */
  fun onShown(activity: FloatingVideoActivity) {
    if (window === activity && opening != null) answerOpen(true)
  }

  /**
   * Back to full size: Plezy comes to the front and takes the video back.
   * [failed]: it never got small.
   */
  fun onExpand(activity: FloatingVideoActivity, failed: Boolean = false) {
    if (window !== activity) return
    Log.i(TAG, if (failed) "The system did not make it small" else "Back to full size")
    StillCover.take(activity) { taken ->
      // Closed, or taken back already.
      if (window !== activity) return@take
      expanding = true
      val goOn = {
        if (window === activity) {
          bringHostToFront(activity)
          listener?.invoke(if (failed) "failed" else "expand")
        }
      }
      // Plezy comes to the front with the picture on it, not with its page.
      val cover = taken?.let { coverHost(it) }
      if (cover != null) cover.onceDrawn(COVER_DRAWN_MS, goOn) else goOn()
    }
  }

  private fun coverHost(taken: Bitmap): StillCover? {
    val content = host.get()?.takeUnless { it.isDestroyed }?.findViewById<ViewGroup>(android.R.id.content) ?: return null
    hostCover?.lift()
    val cover = StillCover(content.context).apply { picture = taken }
    hostCover = cover
    content.addView(cover, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    main.postDelayed({
      if (hostCover === cover) hostCover = null
      cover.lift()
    }, HOST_COVER_TIMEOUT_MS)
    return cover
  }

  /** Closed with its cross, or by the system. */
  fun onClosed(activity: FloatingVideoActivity) {
    if (window !== activity) return
    Log.i(TAG, "Closed")
    window = null
    expanding = false
    release()
    // Closed before the video showed: nobody is told it opened.
    if (opening != null) answerOpen(false) else listener?.invoke("closed")
  }

  private fun bringHostToFront(context: Context) {
    val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
    try {
      // Without the system's animation between two apps.
      val still = ActivityOptions.makeCustomAnimation(context, 0, 0).toBundle()
      manager.moveTaskToFront(hostTask, ActivityManager.MOVE_TASK_NO_USER_ACTION, still)
      return
    } catch (e: Exception) {
      Log.w(TAG, "Task not moved: ${e.message}")
    }
    for (task in manager.appTasks) {
      try {
        val info = task.taskInfo ?: continue
        @Suppress("DEPRECATION")
        val id = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) info.taskId else info.id
        if (id != hostTask) continue
        task.moveToFront()
        return
      } catch (e: Exception) {
        // The task is gone.
        Log.w(TAG, "Task lookup: ${e.message}")
      }
    }
  }
}

/** The Dart side of [FloatingVideo]. */
class FloatingVideoPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
  private var channel: MethodChannel? = null
  private var activity: Activity? = null

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    val created = MethodChannel(binding.binaryMessenger, "com.plezy.retrowave/floating_video")
    channel = created
    created.setMethodCallHandler(this)
    FloatingVideo.listener = { event -> created.invokeMethod("event", event) }
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    FloatingVideo.listener = null
    FloatingVideo.close()
    channel?.setMethodCallHandler(null)
    channel = null
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    activity = binding.activity
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    activity = binding.activity
  }

  override fun onDetachedFromActivityForConfigChanges() {
    activity = null
  }

  override fun onDetachedFromActivity() {
    activity = null
  }

  private fun stateOf(call: MethodCall) = FloatingVideo.State(
    title = call.argument<String>("title") ?: "",
    width = call.argument<Int>("width") ?: 16,
    height = call.argument<Int>("height") ?: 9,
    playing = call.argument<Boolean>("playing") ?: false,
    hasPrevious = call.argument<Boolean>("hasPrevious") ?: false,
    hasNext = call.argument<Boolean>("hasNext") ?: false,
    labels = call.argument<Map<String, String>>("labels") ?: emptyMap(),
  )

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "open" -> {
        val host = activity ?: return result.success(false)
        FloatingVideo.open(host, call.argument<String>("kind") ?: "", stateOf(call)) { result.success(it) }
      }
      "shrink" -> {
        FloatingVideo.shrink()
        result.success(null)
      }
      "update" -> {
        FloatingVideo.update(stateOf(call))
        result.success(null)
      }
      "close" -> {
        FloatingVideo.giveBack { result.success(null) }
      }
      else -> result.notImplemented()
    }
  }
}
