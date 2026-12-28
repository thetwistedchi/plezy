package com.edde746.plezy.exoplayer

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.AudioProcessor.AudioFormat
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.sin
import kotlin.math.sqrt
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DialogueBoostProcessorTest {

  private val rate = 48_000

  private fun tone(hz: Double, amplitude: Double): (Int) -> Double = { amplitude * sin(2 * PI * hz * it / rate) }

  /** Interleaved PCM 16-bit, one source per channel. */
  private fun pcm(frames: Int, vararg channels: (Int) -> Double): ShortArray = ShortArray(frames * channels.size) {
    (channels[it % channels.size](it / channels.size) * 32767).toInt().toShort()
  }

  private fun processor(gainDb: Float, channels: Int): DialogueBoostProcessor = DialogueBoostProcessor().apply {
    this.gainDb = gainDb
    configure(AudioFormat(rate, channels, C.ENCODING_PCM_16BIT))
    flush(AudioProcessor.StreamMetadata.DEFAULT)
  }

  /** Feeds [input] in uneven pieces, as a decoder does, and collects everything up to the end. */
  private fun DialogueBoostProcessor.run(input: ShortArray, channels: Int): ShortArray {
    val output = ArrayList<Short>()
    fun collect() {
      val buffer = getOutput()
      while (buffer.hasRemaining()) output.add(buffer.getShort())
    }
    var at = 0
    var size = 700
    while (at < input.size) {
      val count = minOf(size * channels, input.size - at)
      val buffer = ByteBuffer.allocateDirect(count * 2).order(ByteOrder.nativeOrder())
      for (i in 0 until count) buffer.putShort(input[at + i])
      buffer.flip()
      queueInput(buffer)
      assertFalse(buffer.hasRemaining())
      collect()
      at += count
      size = if (size == 700) 1536 else 700
    }
    queueEndOfStream()
    while (!isEnded) collect()
    return output.toShortArray()
  }

  /** Level in dB of the part of [channel] that oscillates at [hz], away from both ends. */
  private fun level(samples: ShortArray, channels: Int, channel: Int, hz: Double): Double {
    val frames = samples.size / channels
    var a = 0.0
    var b = 0.0
    val from = rate / 4
    val to = from + rate / 2
    check(to < frames)
    for (i in from until to) {
      val value = samples[i * channels + channel] / 32768.0
      a += value * sin(2 * PI * hz * i / rate)
      b += value * sin(2 * PI * hz * i / rate + PI / 2)
    }
    return 20 * log10(2 * sqrt(a * a + b * b) / (to - from) + 1e-9)
  }

  @Test
  fun inactiveWhileOff() {
    val processor = DialogueBoostProcessor()
    processor.configure(AudioFormat(rate, 6, C.ENCODING_PCM_16BIT))
    assertFalse(processor.isActive)
    processor.gainDb = 7f
    processor.configure(AudioFormat(rate, 6, C.ENCODING_PCM_16BIT))
    assertTrue(processor.isActive)
  }

  @Test
  fun surroundRaisesOnlyTheCenter() {
    val input = pcm(rate, tone(500.0, 0.1), tone(700.0, 0.1), tone(1_200.0, 0.1), tone(50.0, 0.1), tone(900.0, 0.1), tone(1_100.0, 0.1))
    val output = processor(7f, 6).run(input, 6)
    assertEquals(input.size, output.size)
    val expected = listOf(500.0 to 0.0, 700.0 to 0.0, 1_200.0 to 7.0, 50.0 to 0.0, 900.0 to 0.0, 1_100.0 to 0.0)
    expected.forEachIndexed { channel, (hz, gain) ->
      assertEquals("channel $channel", gain, level(output, 6, channel, hz) - level(input, 6, channel, hz), 0.1)
    }
  }

  @Test
  fun stereoRaisesWhatBothSidesShare() {
    val voice = tone(1_000.0, 0.1)
    val guitar = tone(2_500.0, 0.1)
    val input = pcm(rate, { voice(it) + guitar(it) }, voice)
    val output = processor(7f, 2).run(input, 2)
    assertEquals(input.size, output.size)
    for (channel in 0..1) {
      assertEquals(7.0, level(output, 2, channel, 1_000.0) - level(input, 2, channel, 1_000.0), 0.3)
    }
    assertEquals(0.0, level(output, 2, 0, 2_500.0) - level(input, 2, 0, 2_500.0), 0.3)
    assertTrue("the guitar stays on its side", level(output, 2, 1, 2_500.0) < -60)
  }

  @Test
  fun stereoWithNothingInCommonStaysAsItWas() {
    val input = pcm(rate, tone(600.0, 0.2), tone(1_700.0, 0.2))
    val output = processor(10.5f, 2).run(input, 2)
    // Away from the ends, where the tones start and stop abruptly.
    for (i in rate / 2 until rate) assertEquals(input[i].toFloat(), output[i].toFloat(), 40f)
  }

  @Test
  fun soundKeepsItsPlaceInTime() {
    for (channels in intArrayOf(1, 2, 6)) {
      val click = 20_000
      val source = { i: Int -> if (i in click until click + 24) 0.3 else 0.0 }
      val input = pcm(rate, *Array(channels) { source })
      val output = processor(3.5f, channels).run(input, channels)
      assertEquals(input.size, output.size)
      val loudest = output.indices.maxByOrNull { abs(output[it].toInt()) }!! / channels
      assertTrue("$channels channels: $loudest", loudest in click until click + 24)
    }
  }

  @Test
  fun peaksStayBelowTheCeiling() {
    val loud = tone(1_000.0, 0.9)
    for (channels in intArrayOf(1, 2, 6)) {
      val output = processor(10.5f, channels).run(pcm(rate, *Array(channels) { loud }), channels)
      val peak = output.maxOf { abs(it.toInt()) } / 32768.0
      assertTrue("$channels channels: $peak", peak <= 0.892 && peak > 0.85)
    }
  }

  @Test
  fun seekStartsClean() {
    val processor = processor(7f, 2)
    val input = pcm(rate, tone(1_000.0, 0.2), tone(1_000.0, 0.2))
    val first = processor.run(input, 2)
    processor.flush(AudioProcessor.StreamMetadata.DEFAULT)
    assertArrayEquals(first, processor.run(input, 2))
  }
}
