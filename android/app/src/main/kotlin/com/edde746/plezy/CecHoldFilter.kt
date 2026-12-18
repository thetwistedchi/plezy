package com.edde746.plezy

import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.KeyEvent

/**
 * Fork: some TVs pass their remote to the Shield over HDMI-CEC as a quick
 * row of separate presses while a button is held (the LG Magic Remote's OK
 * does this), so a held OK never looks held. With this on, a press that
 * follows the previous release within [gapMs] counts as the same button
 * still held: the app sees one press, repeats, and one release at the end.
 *
 * The release is held back for [gapMs] to see whether another press
 * follows, so a short press is let go that much later.
 */
internal object CecHoldFilter {
  private const val TAG = "CecHoldFilter"

  @Volatile var enabled = false

  /**
   * Longest pause between two presses that still counts as one hold. The
   * TV waits longer before its first repeat (LG: about 430 ms after the
   * first release, then about 180 ms between repeats), like a keyboard's
   * repeat delay, so the first gap is longer than the later ones.
   */
  var firstGapMs = 520L
  var gapMs = 280L

  private val keys = setOf(
    KeyEvent.KEYCODE_DPAD_CENTER,
    KeyEvent.KEYCODE_ENTER,
    KeyEvent.KEYCODE_NUMPAD_ENTER,
    KeyEvent.KEYCODE_BUTTON_A,
    KeyEvent.KEYCODE_BACK,
  )

  private val main = Handler(Looper.getMainLooper())
  private var down: KeyEvent? = null
  private var repeat = 0
  private var pendingUp: KeyEvent? = null
  private var release: Runnable? = null
  private var lastUpAt = 0L

  /**
   * True when the event was taken here (swallowed or sent on later through
   * [send]); false lets the caller dispatch it as usual.
   */
  fun filter(event: KeyEvent, send: (KeyEvent) -> Unit): Boolean {
    if (!enabled || event.keyCode !in keys) return false
    Log.i(TAG, "${if (event.action == KeyEvent.ACTION_DOWN) "down" else "up"} ${KeyEvent.keyCodeToString(event.keyCode)} repeat=${event.repeatCount} t=${event.eventTime}")
    // A remote that already repeats the way Android expects: nothing to do.
    if (event.repeatCount > 0) return false
    when (event.action) {
      KeyEvent.ACTION_DOWN -> {
        val held = down
        if (pendingUp != null && held != null && held.keyCode == event.keyCode) {
          release?.let { main.removeCallbacks(it) }
          release = null
          pendingUp = null
          repeat++
          Log.i(TAG, "press ${event.eventTime - lastUpAt} ms after release: held (repeat $repeat)")
          send(KeyEvent.changeTimeRepeat(held, event.eventTime, repeat))
          return true
        }
        // Another button: the one waiting lets go first.
        flush(send)
        down = event
        repeat = 0
        return false
      }
      KeyEvent.ACTION_UP -> {
        if (down?.keyCode != event.keyCode) return false
        pendingUp = event
        lastUpAt = event.eventTime
        val run = Runnable {
          release = null
          val up = pendingUp ?: return@Runnable
          pendingUp = null
          down = null
          send(up)
        }
        release = run
        main.postDelayed(run, if (repeat == 0) firstGapMs else gapMs)
        return true
      }
    }
    return false
  }

  private fun flush(send: (KeyEvent) -> Unit) {
    release?.let { main.removeCallbacks(it) }
    release = null
    val up = pendingUp ?: return
    pendingUp = null
    down = null
    send(up)
  }
}
