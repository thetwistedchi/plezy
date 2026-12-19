package com.edde746.plezy.youtube

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayInputStream
import java.io.File

/**
 * Fork: the YouTube player on Android, the counterpart of
 * windows/runner/youtube/youtube_web_plugin.cpp on the same channel.
 *
 * One WebView is kept for every video. It shows inside the player's
 * platform view (Dart: _VideoSurface), which adopts it while open, so the
 * retrowave controls draw on top. The player page is served from the same
 * virtual https host as on Windows, and the page's WebView2 messaging
 * (chrome.webview) is provided by a small shim.
 */
class YouTubeWebPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
  companion object {
    private const val TAG = "YouTubeWeb"
    const val CHANNEL = "com.plezy.retrowave/youtube_web"
    const val VIEW_TYPE = "com.plezy.retrowave/youtube_player_view"

    /** WebView2's chrome.webview for the player page. */
    private const val SHIM = "(function(){if(window.__plezyYtDispatch)return;var ls=[];" +
      "window.chrome=window.chrome||{};window.chrome.webview={" +
      "postMessage:function(m){try{PlezyYtNative.post(JSON.stringify(m));}catch(e){}}," +
      "addEventListener:function(t,f){if(t==='message')ls.push(f);}};" +
      "window.__plezyYtDispatch=function(m){for(var i=0;i<ls.length;i++){try{ls[i]({data:m});}catch(e){}}};})();"
  }

  private lateinit var appContext: Context
  private var activity: Activity? = null
  private var channel: MethodChannel? = null
  private var events: EventChannel.EventSink? = null
  private val main = Handler(Looper.getMainLooper())

  private var web: WebView? = null
  private var hostName = ""
  private var hostFolder: File? = null
  private var slot: FrameLayout? = null
  private var visible = true

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    appContext = binding.applicationContext
    channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    EventChannel(binding.binaryMessenger, "$CHANNEL/events").setStreamHandler(object : EventChannel.StreamHandler {
      override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
        events = sink
      }

      override fun onCancel(arguments: Any?) {
        events = null
      }
    })
    binding.platformViewRegistry.registerViewFactory(VIEW_TYPE, object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
      override fun create(context: Context, viewId: Int, args: Any?): PlatformView = Slot(activity ?: context)
    })
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    channel?.setMethodCallHandler(null)
    channel = null
    dispose()
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    activity = binding.activity
  }

  override fun onDetachedFromActivityForConfigChanges() {
    activity = null
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    activity = binding.activity
  }

  override fun onDetachedFromActivity() {
    activity = null
  }

  private fun send(type: String, data: String) {
    main.post { events?.success(mapOf("type" to type, "data" to data)) }
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "initialize" -> {
        initialize(call)
        result.success(true)
      }
      "dispose" -> {
        dispose()
        result.success(null)
      }
      // The platform view places it; nothing to move by hand.
      "setRect" -> result.success(null)
      "setVisible" -> {
        visible = call.argument<Boolean>("visible") ?: true
        web?.visibility = if (visible) View.VISIBLE else View.INVISIBLE
        result.success(null)
      }
      "runtimeVersion" -> {
        val pkg = try {
          WebViewCompat.getCurrentWebViewPackage(appContext)
        } catch (_: Throwable) {
          null
        }
        result.success(pkg?.versionName ?: "android")
      }
      "loadUrl" -> {
        val view = web ?: return result.error("NOT_READY", "The YouTube WebView is not initialized", null)
        val url = call.argument<String>("url") ?: return result.error("INVALID_ARGS", "Missing url", null)
        view.loadUrl(url)
        result.success(null)
      }
      "postWebMessage" -> {
        val json = call.argument<String>("json")
        if (json != null) web?.evaluateJavascript("window.__plezyYtDispatch&&window.__plezyYtDispatch($json)", null)
        result.success(null)
      }
      "executeScript" -> {
        val view = web ?: return result.error("NOT_READY", "The YouTube WebView is not initialized", null)
        view.evaluateJavascript(call.argument<String>("script") ?: "") { value -> result.success(value ?: "null") }
      }
      "suspend" -> {
        web?.onPause()
        result.success(null)
      }
      "resume" -> {
        web?.onResume()
        result.success(null)
      }
      // The hidden youtube.com views (sign-in, history) are Windows only;
      // Android uses the sign-in with a code.
      else -> if (call.method.startsWith("auth")) {
        result.error("UNSUPPORTED", "Not available on Android", null)
      } else {
        result.notImplemented()
      }
    }
  }

  @SuppressLint("SetJavaScriptEnabled", "JavascriptInterface")
  private fun initialize(call: MethodCall) {
    hostName = call.argument<String>("hostName") ?: ""
    hostFolder = call.argument<String>("hostFolder")?.let { File(it) }
    if (web != null) return
    val view = WebView(activity ?: appContext)
    view.setBackgroundColor(Color.BLACK)
    // The remote and touches stay with Flutter's controls.
    view.isFocusable = false
    view.isFocusableInTouchMode = false
    with(view.settings) {
      javaScriptEnabled = true
      domStorageEnabled = true
      mediaPlaybackRequiresUserGesture = false
      setSupportMultipleWindows(false)
      javaScriptCanOpenWindowsAutomatically = false
      setSupportZoom(false)
    }
    CookieManager.getInstance().setAcceptThirdPartyCookies(view, true)
    view.addJavascriptInterface(object {
      @JavascriptInterface
      fun post(json: String) = send("message", json)
    }, "PlezyYtNative")
    val script = call.argument<String>("script") ?: ""
    if (script.isNotEmpty() && WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
      // Into every frame: the embed frame is where the real player lives.
      WebViewCompat.addDocumentStartJavaScript(view, script, setOf("*"))
    }
    view.webViewClient = object : WebViewClient() {
      override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? =
        if (request.url.host == hostName) serve(request.url) else null

      override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
        // Links out of the player (YouTube logo, end cards) don't navigate it.
        if (!request.isForMainFrame) return false
        val url = request.url
        if (url.host == hostName || url.toString() == "about:blank") return false
        // Fork: the fallback watch page and YouTube's consent step on the
        // way there (both carry the plezy=1 marker).
        val youtube = url.host == "www.youtube.com" || url.host == "m.youtube.com" || url.host == "consent.youtube.com"
        return !(youtube && url.toString().contains("plezy"))
      }

      override fun onPageFinished(view: WebView, url: String?) = send("navigated", "ok")

      override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
        if (request.isForMainFrame) send("navigated", "failed")
      }

      override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
        Log.w(TAG, "Renderer gone (crash: ${detail.didCrash()})")
        if (web === view) {
          (view.parent as? ViewGroup)?.removeView(view)
          view.destroy()
          web = null
        }
        send("processFailed", if (detail.didCrash()) "crash" else "killed")
        return true
      }
    }
    view.webChromeClient = object : WebChromeClient() {
      // No grey play icon while the video loads.
      override fun getDefaultVideoPoster(): Bitmap = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888)
    }
    view.visibility = if (visible) View.VISIBLE else View.INVISIBLE
    web = view
    slot?.let { adopt(it) } ?: park()
  }

  /**
   * Without a player view the WebView waits behind the Flutter view, 1 px
   * and covered, so the warm player page keeps running (a detached WebView
   * stalls YouTube's player).
   */
  private fun park() {
    val view = web ?: return
    val content = activity?.findViewById<ViewGroup>(android.R.id.content) ?: return
    if (view.parent === content) return
    (view.parent as? ViewGroup)?.removeView(view)
    content.addView(view, 0, FrameLayout.LayoutParams(1, 1))
  }

  /** A file of the player's folder, the page with the messaging shim. */
  private fun serve(url: Uri): WebResourceResponse? {
    val folder = hostFolder ?: return null
    val name = url.path?.trimStart('/')?.takeIf { it.isNotEmpty() && !it.contains("..") } ?: return null
    val file = File(folder, name)
    if (!file.isFile) return WebResourceResponse("text/plain", "utf-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(ByteArray(0)))
    return if (name.endsWith(".html")) {
      val html = file.readText().replaceFirst("<head>", "<head><script>$SHIM</script>")
      WebResourceResponse("text/html", "utf-8", ByteArrayInputStream(html.toByteArray()))
    } else {
      WebResourceResponse(null, null, file.inputStream())
    }
  }

  private fun adopt(container: FrameLayout) {
    val view = web ?: return
    if (view.parent === container) return
    (view.parent as? ViewGroup)?.removeView(view)
    container.addView(view, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
  }

  private fun dispose() {
    val view = web ?: return
    web = null
    (view.parent as? ViewGroup)?.removeView(view)
    view.stopLoading()
    view.destroy()
  }

  /** Where the video shows: the player screen's platform view. */
  private inner class Slot(context: Context) : PlatformView {
    private val container = FrameLayout(context).apply {
      setBackgroundColor(Color.BLACK)
      isFocusable = false
      descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
    }

    init {
      slot = container
      adopt(container)
    }

    override fun getView(): View = container

    override fun dispose() {
      if (slot === container) slot = null
      web?.let {
        if (it.parent === container) {
          container.removeView(it)
          park()
        }
      }
    }
  }
}
