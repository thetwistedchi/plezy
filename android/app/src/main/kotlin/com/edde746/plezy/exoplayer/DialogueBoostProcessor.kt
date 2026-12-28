package com.edde746.plezy.exoplayer

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor.AudioFormat
import androidx.media3.common.audio.AudioProcessor.StreamMetadata
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import java.nio.ByteBuffer
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Fork: the dialogue boost on ExoPlayer, as an audio processor in the sink's
 * decoded-PCM path (see [DialogueBoostDsp] for the sound). It runs before the
 * stereo downmix, which would fold the center channel away.
 *
 * Being active is latched when the sink is configured, so turning the boost on
 * or off needs an audio renderer bounce; a changed level is picked up live.
 *
 * The processing looks ahead by up to 27 ms. The first output frame is still
 * the first input frame: the delay is taken off the start and made up at the
 * end, so sound and picture stay in sync.
 */
@OptIn(UnstableApi::class)
class DialogueBoostProcessor : BaseAudioProcessor() {

  /** Boost in dB; 0 is off. Written on the main thread, read on the playback thread. */
  @Volatile var gainDb: Float = 0f

  private var dsp: DialogueBoostDsp? = null
  private var samplesIn = FloatArray(0)
  private var samplesOut = FloatArray(0)
  private var tailPending = false

  override fun onConfigure(inputAudioFormat: AudioFormat): AudioFormat {
    val supported = inputAudioFormat.encoding == C.ENCODING_PCM_16BIT || inputAudioFormat.encoding == C.ENCODING_PCM_FLOAT
    return if (gainDb > 0f && supported) inputAudioFormat else AudioFormat.NOT_SET
  }

  override fun onFlush(streamMetadata: StreamMetadata) {
    tailPending = false
    if (!isActive) return
    val format = inputAudioFormat
    val current = dsp
    if (current != null && current.sampleRate == format.sampleRate && current.channels == format.channelCount) {
      current.reset()
    } else {
      dsp = DialogueBoostDsp(format.sampleRate, format.channelCount)
    }
  }

  override fun onReset() {
    dsp = null
    samplesIn = FloatArray(0)
    samplesOut = FloatArray(0)
    tailPending = false
  }

  override fun queueInput(inputBuffer: ByteBuffer) {
    val dsp = dsp ?: return
    val frames = inputBuffer.remaining() / inputAudioFormat.bytesPerFrame
    val samples = frames * dsp.channels
    if (samplesIn.size < samples) samplesIn = FloatArray(samples)
    if (inputAudioFormat.encoding == C.ENCODING_PCM_FLOAT) {
      for (i in 0 until samples) samplesIn[i] = inputBuffer.getFloat()
    } else {
      for (i in 0 until samples) samplesIn[i] = inputBuffer.getShort() / 32768f
    }
    dsp.gainDb = gainDb
    val capacity = dsp.maxOutputFrames(frames) * dsp.channels
    if (samplesOut.size < capacity) samplesOut = FloatArray(capacity)
    emit(dsp.process(samplesIn, frames, samplesOut))
  }

  override fun onQueueEndOfStream() {
    tailPending = dsp != null
  }

  // The tail waits until the last regular output is taken: writing it earlier
  // would overwrite the buffer that output still lives in.
  override fun getOutput(): ByteBuffer {
    val dsp = dsp
    if (tailPending && dsp != null && super.isEnded()) {
      tailPending = false
      val capacity = dsp.maxOutputFrames(dsp.tailInputFrames) * dsp.channels
      if (samplesOut.size < capacity) samplesOut = FloatArray(capacity)
      emit(dsp.drain(samplesOut))
    }
    return super.getOutput()
  }

  override fun isEnded(): Boolean = !tailPending && super.isEnded()

  private fun emit(frames: Int) {
    if (frames == 0) return
    val samples = frames * inputAudioFormat.channelCount
    val buffer = replaceOutputBuffer(frames * inputAudioFormat.bytesPerFrame)
    if (inputAudioFormat.encoding == C.ENCODING_PCM_FLOAT) {
      for (i in 0 until samples) buffer.putFloat(samplesOut[i])
    } else {
      for (i in 0 until samples) {
        buffer.putShort((samplesOut[i] * 32768f).roundToInt().coerceIn(-32768, 32767).toShort())
      }
    }
    buffer.flip()
  }
}

/**
 * Raises voices in interleaved PCM.
 *
 * Three channels and more: a wide bell over the speech range on the center
 * channel (the third in every layout Android's decoders emit that has one).
 * Mono gets the same bell.
 *
 * Stereo: voices are mixed equally to both sides. A short-time spectrum shows
 * per frequency how alike left and right are, and only what they share within
 * the speech range is added on top; what is off to one side or spread out
 * stays as it was.
 *
 * A look-ahead limiter over all channels together catches the peaks the gain
 * creates, so the balance between the channels holds.
 */
class DialogueBoostDsp(val sampleRate: Int, val channels: Int) {

  /** Takes effect with the next [process] call. */
  var gainDb: Float = 0f

  private val center: CenterExtractor? = if (channels == 2) CenterExtractor(sampleRate) else null
  private val bell: SpeechBell? = if (channels == 2) null else SpeechBell(sampleRate)
  private val bellChannel = if (channels >= 3) 2 else 0
  private val limiter = Limiter(sampleRate, channels)
  private val latency = (center?.hop ?: 0) + limiter.delay

  private var framesIn = 0L
  private var framesOut = 0L
  private var skip = latency

  /** Silence that pushes everything still inside out; see [drain]. */
  val tailInputFrames: Int = latency + (center?.hop ?: 0)

  fun maxOutputFrames(inputFrames: Int): Int = inputFrames + (center?.hop ?: 0)

  fun reset() {
    center?.reset()
    bell?.reset()
    limiter.reset()
    framesIn = 0
    framesOut = 0
    skip = latency
  }

  /** Returns how many frames were written to [output]; fewer than went in at first. */
  fun process(input: FloatArray, frames: Int, output: FloatArray): Int {
    framesIn += frames
    val written = run(input, frames, output)
    framesOut += written
    return written
  }

  /** The end of the stream, so that as many frames came out as went in. */
  fun drain(output: FloatArray): Int {
    val written = min(run(FloatArray(tailInputFrames * channels), tailInputFrames, output).toLong(), framesIn - framesOut).toInt()
    framesOut += written
    return written
  }

  private fun run(input: FloatArray, frames: Int, output: FloatArray): Int {
    val ready = when {
      center != null -> center.process(input, frames, output, gainDb)

      else -> {
        System.arraycopy(input, 0, output, 0, frames * channels)
        bell!!.process(output, frames, channels, bellChannel, gainDb)
        frames
      }
    }
    limiter.process(output, ready)
    val dropped = min(skip, ready)
    if (dropped > 0) {
      skip -= dropped
      System.arraycopy(output, dropped * channels, output, 0, (ready - dropped) * channels)
    }
    return ready - dropped
  }
}

/** A wide peaking filter around 1.2 kHz, the same as the mpv chain's. */
private class SpeechBell(private val sampleRate: Int) {
  private var gainDb = Float.NaN
  private var b0 = 1.0
  private var b1 = 0.0
  private var b2 = 0.0
  private var a1 = 0.0
  private var a2 = 0.0
  private var s1 = 0.0
  private var s2 = 0.0

  fun reset() {
    s1 = 0.0
    s2 = 0.0
  }

  fun process(samples: FloatArray, frames: Int, channels: Int, channel: Int, gain: Float) {
    if (gain != gainDb) design(gain)
    var i = channel
    repeat(frames) {
      val x = samples[i].toDouble()
      val y = b0 * x + s1
      s1 = b1 * x - a1 * y + s2
      s2 = b2 * x - a2 * y
      samples[i] = y.toFloat()
      i += channels
    }
    // Silence would leave ever smaller numbers behind, which are slow to compute.
    if (abs(s1) < 1e-15) s1 = 0.0
    if (abs(s2) < 1e-15) s2 = 0.0
  }

  private fun design(gain: Float) {
    gainDb = gain
    val a = 10.0.pow(gain / 40.0)
    val w = 2 * PI * FREQUENCY_HZ / sampleRate
    val alpha = sin(w) / (2 * Q)
    val a0 = 1 + alpha / a
    b0 = (1 + alpha * a) / a0
    b1 = -2 * cos(w) / a0
    b2 = (1 - alpha * a) / a0
    a1 = b1
    a2 = (1 - alpha / a) / a0
  }

  private companion object {
    const val FREQUENCY_HZ = 1_200.0
    const val Q = 0.25
  }
}

/** Finds what left and right share in the speech range and adds it on top. */
private class CenterExtractor(sampleRate: Int) {
  private val size = fftSize(sampleRate)

  /** Frames per step; the output lags the input by one of them. */
  val hop = size / 2
  private val fft = Fft(size)
  private val window = FloatArray(size) { sin(PI * (it + 0.5) / size).toFloat() }
  private val speech = FloatArray(hop + 1) { speechWeight(it.toDouble() * sampleRate / size) }

  private val left = FloatArray(size)
  private val right = FloatArray(size)
  private val shared = FloatArray(size)
  private val re = FloatArray(size)
  private val im = FloatArray(size)
  private val powerLeft = FloatArray(hop + 1)
  private val powerRight = FloatArray(hop + 1)
  private val cross = FloatArray(hop + 1)
  private var filled = 0
  private var started = false
  private var amount = Float.NaN

  fun reset() {
    left.fill(0f)
    right.fill(0f)
    shared.fill(0f)
    filled = 0
    started = false
    amount = Float.NaN
  }

  fun process(input: FloatArray, frames: Int, output: FloatArray, gainDb: Float): Int {
    var read = 0
    var written = 0
    while (read < frames) {
      val count = min(hop - filled, frames - read)
      for (i in 0 until count) {
        left[hop + filled + i] = input[(read + i) * 2]
        right[hop + filled + i] = input[(read + i) * 2 + 1]
      }
      read += count
      filled += count
      if (filled < hop) break
      filled = 0
      addSharedSpectrum()
      written += emit(output, written, 10f.pow(gainDb / 20f) - 1f)
    }
    return written
  }

  /** The first half of the buffers is complete now: out with it, then move on. */
  private fun emit(output: FloatArray, offset: Int, target: Float): Int {
    val from = if (amount.isNaN()) target else amount
    val step = (target - from) / hop
    for (i in 0 until hop) {
      val add = shared[i] * (from + step * i)
      output[(offset + i) * 2] = left[i] + add
      output[(offset + i) * 2 + 1] = right[i] + add
    }
    amount = target
    System.arraycopy(left, hop, left, 0, hop)
    System.arraycopy(right, hop, right, 0, hop)
    System.arraycopy(shared, hop, shared, 0, hop)
    shared.fill(0f, hop, size)
    return hop
  }

  private fun addSharedSpectrum() {
    // Both real signals go through one complex transform.
    for (i in 0 until size) {
      re[i] = left[i] * window[i]
      im[i] = right[i] * window[i]
    }
    fft.transform(re, im)
    for (k in 0..hop) {
      val m = (size - k) and (size - 1)
      val lr = 0.5f * (re[k] + re[m])
      val li = 0.5f * (im[k] - im[m])
      val rr = 0.5f * (im[k] + im[m])
      val ri = 0.5f * (re[m] - re[k])
      val pl = lr * lr + li * li
      val pr = rr * rr + ri * ri
      val c = lr * rr + li * ri
      if (started) {
        powerLeft[k] = settle(0.5f * (powerLeft[k] + pl))
        powerRight[k] = settle(0.5f * (powerRight[k] + pr))
        cross[k] = settle(0.5f * (cross[k] + c))
      } else {
        powerLeft[k] = pl
        powerRight[k] = pr
        cross[k] = c
      }
      val alike = (2f * cross[k] / (powerLeft[k] + powerRight[k] + 1e-12f)).coerceIn(0f, 1f)
      val weight = 0.5f * alike * alike * speech[k]
      val sr = (lr + rr) * weight
      val si = (li + ri) * weight
      // Conjugated, so the same transform goes back; k and m are a pair, and
      // the pair is only overwritten once it has been read.
      re[k] = sr
      im[k] = -si
      re[m] = sr
      im[m] = si
    }
    started = true
    fft.transform(re, im)
    val scale = 1f / size
    for (i in 0 until size) shared[i] += re[i] * window[i] * scale
  }

  private fun settle(value: Float) = if (abs(value) < 1e-20f) 0f else value

  private companion object {
    /** About 43 ms at every rate. */
    fun fftSize(sampleRate: Int): Int {
      var size = 512
      while (size * 25L < sampleRate) size *= 2
      return size
    }

    fun speechWeight(hz: Double): Float = when {
      hz < 66 -> 0.0
      hz < 150 -> (hz - 66) / 84
      hz <= 6_000 -> 1.0
      hz < 9_000 -> (9_000 - hz) / 3_000
      else -> 0.0
    }.toFloat()
  }
}

/** Radix-2 transform of [size] (a power of two) complex values, in place. */
private class Fft(private val size: Int) {
  private val cosTable = FloatArray(size / 2) { cos(2 * PI * it / size).toFloat() }
  private val sinTable = FloatArray(size / 2) { -sin(2 * PI * it / size).toFloat() }
  private val reversed = IntArray(size).also { table ->
    val bits = Integer.numberOfTrailingZeros(size)
    for (i in 0 until size) table[i] = Integer.reverse(i) ushr (32 - bits)
  }

  fun transform(re: FloatArray, im: FloatArray) {
    for (i in 0 until size) {
      val j = reversed[i]
      if (j <= i) continue
      val r = re[i]
      re[i] = re[j]
      re[j] = r
      val m = im[i]
      im[i] = im[j]
      im[j] = m
    }
    var half = 1
    while (half < size) {
      val stride = size / (2 * half)
      var start = 0
      while (start < size) {
        var t = 0
        for (a in start until start + half) {
          val b = a + half
          val wr = cosTable[t]
          val wi = sinTable[t]
          val br = re[b] * wr - im[b] * wi
          val bi = re[b] * wi + im[b] * wr
          re[b] = re[a] - br
          im[b] = im[a] - bi
          re[a] += br
          im[a] += bi
          t += stride
        }
        start += 2 * half
      }
      half *= 2
    }
  }
}

/**
 * Keeps every channel below -1 dB. The gain needed for a peak is reached
 * before it arrives: the lowest gain within [window] frames, averaged over as
 * many, which also makes the change smooth.
 */
private class Limiter(sampleRate: Int, private val channels: Int) {
  private val window = (sampleRate / 200).coerceAtLeast(1)

  /** Frames the output lags the input. */
  val delay = window - 1

  private val release = 1.0 / (0.08 * sampleRate)
  private val delayed = FloatArray(window * channels)
  private val lowest = DoubleArray(window)
  private var sum = window.toDouble()
  private var position = 0
  private var envelope = 1.0

  // Frames whose gain can still become the lowest, oldest first.
  private val queueGain = DoubleArray(window)
  private val queueFrame = LongArray(window)
  private var queueHead = 0
  private var queueSize = 0
  private var frame = 0L

  init {
    lowest.fill(1.0)
  }

  fun reset() {
    delayed.fill(0f)
    lowest.fill(1.0)
    sum = window.toDouble()
    position = 0
    envelope = 1.0
    queueHead = 0
    queueSize = 0
    frame = 0
  }

  fun process(samples: FloatArray, frames: Int) {
    var at = 0
    repeat(frames) {
      var peak = 0f
      for (c in 0 until channels) {
        val value = abs(samples[at + c])
        if (value > peak) peak = value
      }
      envelope += (1.0 - envelope) * release
      if (peak * envelope > CEILING) envelope = CEILING / peak

      while (queueSize > 0 && queueGain[(queueHead + queueSize - 1) % window] >= envelope) queueSize--
      if (queueSize > 0 && queueFrame[queueHead] <= frame - window) {
        queueHead = (queueHead + 1) % window
        queueSize--
      }
      val tail = (queueHead + queueSize) % window
      queueGain[tail] = envelope
      queueFrame[tail] = frame
      queueSize++
      frame++

      val low = queueGain[queueHead]
      sum += low - lowest[position]
      lowest[position] = low

      val gain = (sum / window).toFloat()
      val slot = position * channels
      position = (position + 1) % window
      val oldest = position * channels
      for (c in 0 until channels) {
        delayed[slot + c] = samples[at + c]
        samples[at + c] = delayed[oldest + c] * gain
      }
      at += channels
    }
  }

  private companion object {
    /** -1 dB. */
    const val CEILING = 0.8912509
  }
}
