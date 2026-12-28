package com.edde746.plezy.youtube

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.Icon
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import com.edde746.plezy.R
import com.edde746.plezy.floating.FloatingVideoActivity
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

/**
 * Fork: keeps a YouTube video playing as sound with the screen off or the
 * app in the background (phones and tablets): a media playback foreground
 * service with its own media session, so the notification and the lock
 * screen show the video with play, pause, next, previous and seeking.
 *
 * Runs while the YouTube player is open (Dart: YouTubeBackgroundAudio);
 * the WebView itself keeps playing because the plugin tells it the window
 * stays visible.
 */
class YouTubeAudioService : Service() {
  data class State(
    val title: String,
    val artist: String,
    val artUrl: String?,
    val playing: Boolean,
    val positionMs: Long,
    val durationMs: Long,
    val speed: Float,
    val hasNext: Boolean,
    val hasPrevious: Boolean,
  )

  companion object {
    private const val TAG = "YouTubeAudio"
    private const val CHANNEL_ID = "youtube_playback"
    private const val NOTIFICATION_ID = 7421
    private const val ACTION_PLAY = "com.plezy.youtube.PLAY"
    private const val ACTION_PAUSE = "com.plezy.youtube.PAUSE"
    private const val ACTION_NEXT = "com.plezy.youtube.NEXT"
    private const val ACTION_PREVIOUS = "com.plezy.youtube.PREVIOUS"
    private const val LOCK_TIMEOUT_MS = 3 * 60 * 60 * 1000L

    /** Commands from the notification and the lock screen, to Dart. */
    var commandListener: ((String, Long) -> Unit)? = null

    @Volatile private var instance: YouTubeAudioService? = null
    @Volatile private var latest: State? = null

    fun start(context: Context, state: State): Boolean {
      latest = state
      instance?.let {
        it.applyState(state)
        return true
      }
      return try {
        val intent = Intent(context, YouTubeAudioService::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) context.startForegroundService(intent) else context.startService(intent)
        true
      } catch (e: Exception) {
        // Not allowed from the background (Android 12+): tried again later.
        Log.w(TAG, "Not started: ${e.message}")
        false
      }
    }

    fun update(state: State) {
      latest = state
      instance?.applyState(state)
    }

    /** Ends it; one still starting ends right after its start (stopping it
     *  before it is in the foreground would crash the app). */
    fun stop() {
      latest = null
      instance?.shutdown()
    }

    val isRunning: Boolean get() = instance != null
  }

  private lateinit var session: MediaSession
  private val main = Handler(Looper.getMainLooper())
  private val loader = Executors.newSingleThreadExecutor()
  private var wakeLock: PowerManager.WakeLock? = null
  private var wifiLock: WifiManager.WifiLock? = null
  private var art: Bitmap? = null
  private var artFor: String? = null
  private var current: State? = null

  override fun onBind(intent: Intent?): IBinder? = null

  override fun onCreate() {
    super.onCreate()
    instance = this
    createChannel()
    session = MediaSession(this, "PlezyYouTube").apply {
      setCallback(object : MediaSession.Callback() {
        override fun onPlay() = send("play")
        override fun onPause() = send("pause")
        override fun onSkipToNext() = send("next")
        override fun onSkipToPrevious() = send("previous")
        override fun onSeekTo(pos: Long) = send("seek", pos)
        override fun onStop() = send("stop")
      })
      isActive = true
    }
    val state = latest ?: State("YouTube", "", null, false, 0, 0, 1f, false, false)
    // The system wants the foreground notification within seconds.
    try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        startForeground(NOTIFICATION_ID, buildNotification(state), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
      } else {
        startForeground(NOTIFICATION_ID, buildNotification(state))
      }
    } catch (e: Exception) {
      Log.w(TAG, "Foreground start failed: ${e.message}")
      stopSelf()
      return
    }
    // Stopped while it was starting.
    if (latest == null) {
      shutdown()
      return
    }
    applyState(state)
  }

  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    when (intent?.action) {
      ACTION_PLAY -> send("play")
      ACTION_PAUSE -> send("pause")
      ACTION_NEXT -> send("next")
      ACTION_PREVIOUS -> send("previous")
    }
    return START_NOT_STICKY
  }

  // Swiped away from the recent apps: the player goes with the app.
  override fun onTaskRemoved(rootIntent: Intent?) {
    // The floating video's own screen going is not the app going.
    if (rootIntent?.component?.className == FloatingVideoActivity::class.java.name) return
    send("stop")
    shutdown()
    super.onTaskRemoved(rootIntent)
  }

  override fun onDestroy() {
    instance = null
    releaseLocks()
    if (::session.isInitialized) {
      session.isActive = false
      session.release()
    }
    loader.shutdownNow()
    super.onDestroy()
  }

  fun shutdown() {
    main.post {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
        stopForeground(STOP_FOREGROUND_REMOVE)
      } else {
        @Suppress("DEPRECATION")
        stopForeground(true)
      }
      stopSelf()
    }
  }

  private fun send(command: String, position: Long = 0) {
    main.post { commandListener?.invoke(command, position) }
  }

  fun applyState(state: State) {
    if (Looper.myLooper() != Looper.getMainLooper()) {
      main.post { applyState(state) }
      return
    }
    current = state
    if (state.artUrl != artFor) {
      artFor = state.artUrl
      art = null
      state.artUrl?.let { loadArt(it) }
    }
    val metadata = MediaMetadata.Builder()
      .putString(MediaMetadata.METADATA_KEY_TITLE, state.title)
      .putString(MediaMetadata.METADATA_KEY_ARTIST, state.artist)
      .putLong(MediaMetadata.METADATA_KEY_DURATION, state.durationMs)
    art?.let { metadata.putBitmap(MediaMetadata.METADATA_KEY_ART, it) }
    session.setMetadata(metadata.build())
    var actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or
      PlaybackState.ACTION_STOP
    if (state.durationMs > 0) actions = actions or PlaybackState.ACTION_SEEK_TO
    if (state.hasNext) actions = actions or PlaybackState.ACTION_SKIP_TO_NEXT
    if (state.hasPrevious) actions = actions or PlaybackState.ACTION_SKIP_TO_PREVIOUS
    session.setPlaybackState(
      PlaybackState.Builder()
        .setActions(actions)
        .setState(
          if (state.playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
          state.positionMs,
          if (state.playing) state.speed else 0f,
          SystemClock.elapsedRealtime(),
        )
        .build()
    )
    if (state.playing) holdLocks() else releaseLocks()
    getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, buildNotification(state))
  }

  private fun loadArt(url: String) {
    try {
      loader.execute {
        val bitmap = try {
          val connection = URL(url).openConnection() as HttpURLConnection
          connection.connectTimeout = 5000
          connection.readTimeout = 5000
          connection.inputStream.use { BitmapFactory.decodeStream(it) }
        } catch (_: Exception) {
          null
        } ?: return@execute
        val scaled = if (bitmap.width > 640) {
          Bitmap.createScaledBitmap(bitmap, 640, bitmap.height * 640 / bitmap.width, true)
        } else {
          bitmap
        }
        main.post {
          if (artFor != url) return@post
          art = scaled
          current?.let { applyState(it) }
        }
      }
    } catch (_: Exception) {
      // The loader is gone (service ending).
    }
  }

  // Sound and the stream go on with the screen off.
  private fun holdLocks() {
    try {
      if (wakeLock?.isHeld != true) {
        wakeLock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
          .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "plezy:youtube-audio")
          .apply {
            setReferenceCounted(false)
            acquire(LOCK_TIMEOUT_MS)
          }
      }
      if (wifiLock?.isHeld != true) {
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        @Suppress("DEPRECATION")
        wifiLock = wifi?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "plezy:youtube-audio")?.apply {
          setReferenceCounted(false)
          acquire()
        }
      }
    } catch (e: Exception) {
      Log.w(TAG, "Locks: ${e.message}")
    }
  }

  private fun releaseLocks() {
    try {
      wakeLock?.let { if (it.isHeld) it.release() }
      wifiLock?.let { if (it.isHeld) it.release() }
    } catch (_: Exception) {
    }
    wakeLock = null
    wifiLock = null
  }

  private fun createChannel() {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
    val manager = getSystemService(NotificationManager::class.java) ?: return
    if (manager.getNotificationChannel(CHANNEL_ID) != null) return
    val channel = NotificationChannel(CHANNEL_ID, "YouTube", NotificationManager.IMPORTANCE_LOW).apply {
      setShowBadge(false)
      setSound(null, null)
    }
    manager.createNotificationChannel(channel)
  }

  private fun action(icon: Int, title: String, action: String, code: Int): Notification.Action {
    val intent = Intent(this, YouTubeAudioService::class.java).setAction(action)
    val pending = PendingIntent.getService(this, code, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    return Notification.Action.Builder(Icon.createWithResource(this, icon), title, pending).build()
  }

  private fun buildNotification(state: State): Notification {
    val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
      Notification.Builder(this, CHANNEL_ID)
    } else {
      @Suppress("DEPRECATION")
      Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
    }
    val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
      it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
      PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }
    val actions = mutableListOf<Notification.Action>()
    if (state.hasPrevious) actions += action(android.R.drawable.ic_media_previous, "Previous", ACTION_PREVIOUS, 1)
    actions += if (state.playing) {
      action(android.R.drawable.ic_media_pause, "Pause", ACTION_PAUSE, 2)
    } else {
      action(android.R.drawable.ic_media_play, "Play", ACTION_PLAY, 3)
    }
    if (state.hasNext) actions += action(android.R.drawable.ic_media_next, "Next", ACTION_NEXT, 4)
    val compact = IntArray(actions.size) { it }
    builder
      .setSmallIcon(R.drawable.ic_stat_notification)
      .setContentTitle(state.title)
      .setContentText(state.artist)
      .setOngoing(state.playing)
      .setShowWhen(false)
      .setVisibility(Notification.VISIBILITY_PUBLIC)
      .setStyle(
        Notification.MediaStyle()
          .setMediaSession(session.sessionToken)
          .setShowActionsInCompactView(*compact)
      )
    art?.let { builder.setLargeIcon(it) }
    open?.let { builder.setContentIntent(it) }
    actions.forEach { builder.addAction(it) }
    return builder.build()
  }
}
