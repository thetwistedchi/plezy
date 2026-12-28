package com.edde746.plezy

import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import java.io.File

/**
 * Fork: one line about what this app costs right now, for the log while a
 * YouTube video plays (the Shield's fan ran at full speed): the app's CPU
 * use since the last sample, its busiest threads (Flutter's ui/raster, the
 * WebView's GPU and compositor threads, the video decoder…), memory, CPU
 * clocks and the thermal state. The WebView's renderer runs in its own
 * process, which an app can't read; its share shows only as total heat.
 */
internal object ResourceProbe {
  private const val TICKS_PER_SECOND = 100.0 // USER_HZ on Android

  private var lastAt = 0L
  private var lastProcess = 0L
  private val lastThreads = HashMap<String, Long>()

  /** utime + stime (fields 14 and 15) of a stat line. */
  private fun ticks(stat: String): Pair<String, Long>? {
    val open = stat.indexOf('(')
    val close = stat.lastIndexOf(')')
    if (open < 0 || close < open) return null
    val name = stat.substring(open + 1, close)
    val fields = stat.substring(close + 2).split(' ')
    // After the name: state is field 3, so utime (14) is index 11 here.
    val utime = fields.getOrNull(11)?.toLongOrNull() ?: return null
    val stime = fields.getOrNull(12)?.toLongOrNull() ?: return null
    return name to utime + stime
  }

  @Synchronized
  fun sample(context: Context): String {
    val now = SystemClock.elapsedRealtime()
    val seconds = if (lastAt == 0L) 0.0 else (now - lastAt) / 1000.0
    val out = StringBuilder()

    val process = runCatching { ticks(File("/proc/self/stat").readText())?.second }.getOrNull() ?: 0L
    if (seconds > 0) {
      val cpu = (process - lastProcess) / TICKS_PER_SECOND / seconds * 100
      out.append("app cpu ${"%.0f".format(cpu)}% (100% = one core)")
    } else {
      out.append("app cpu: first sample")
    }

    // Threads, summed by name (several "Thread-n" become one entry).
    val byName = HashMap<String, Long>()
    val now2 = HashMap<String, Long>()
    File("/proc/self/task").listFiles()?.forEach { task ->
      val (name, t) = runCatching { ticks(File(task, "stat").readText()) }.getOrNull() ?: return@forEach
      now2[task.name] = t
      val delta = t - (lastThreads[task.name] ?: t)
      byName[name] = (byName[name] ?: 0L) + delta
    }
    if (seconds > 0) {
      val top = byName.entries.filter { it.value > 0 }.sortedByDescending { it.value }.take(8)
      if (top.isNotEmpty()) {
        out.append(" | threads ")
        out.append(top.joinToString(", ") { "${it.key} ${"%.0f".format(it.value / TICKS_PER_SECOND / seconds * 100)}%" })
      }
    }
    lastThreads.clear()
    lastThreads.putAll(now2)
    lastProcess = process
    lastAt = now

    runCatching {
      val rss = File("/proc/self/status").readLines().firstOrNull { it.startsWith("VmRSS:") }
      if (rss != null) out.append(" | rss ${rss.substringAfter(':').trim()}")
    }

    val clocks = (0 until Runtime.getRuntime().availableProcessors()).mapNotNull { cpu ->
      runCatching {
        File("/sys/devices/system/cpu/cpu$cpu/cpufreq/scaling_cur_freq").readText().trim().toLong() / 1000
      }.getOrNull()
    }
    if (clocks.isNotEmpty()) out.append(" | cpu MHz ${clocks.joinToString("/")}")

    val power = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
    if (power != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
      out.append(" | thermal ${power.currentThermalStatus}")
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
        val headroom = power.getThermalHeadroom(10)
        if (!headroom.isNaN()) out.append(" headroom ${"%.2f".format(headroom)}")
      }
    }
    return out.toString()
  }
}
