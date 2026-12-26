package com.edde746.plezy.browser

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.util.Log
import java.io.File
import java.nio.ByteBuffer

/**
 * Fork: joins downloaded picture and sound (MPEG-TS, MP4 or WebM pieces)
 * into one file with the system's muxer, copying the samples as they are
 * (no re-encoding). MP4 for H.264/HEVC/AV1 with AAC and the like; WebM for
 * VP8/VP9 with Opus/Vorbis.
 */
object VideoMux {
  private const val TAG = "VideoMux"

  private class Source(val extractor: MediaExtractor, val track: Int, var outTrack: Int = -1)

  /** [output] has no extension; returns the written file, or null. */
  fun mux(inputs: List<String>, output: String): String? {
    val sources = mutableListOf<Source>()
    var haveVideo = false
    var haveAudio = false
    try {
      for (path in inputs) {
        val extractor = MediaExtractor()
        extractor.setDataSource(path)
        var used = false
        for (i in 0 until extractor.trackCount) {
          val mime = extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
          // First picture and first sound; the sound file wins over sound
          // inside the picture file (it was chosen on purpose).
          val take = when {
            mime.startsWith("video/") && !haveVideo -> { haveVideo = true; true }
            mime.startsWith("audio/") && !haveAudio && (inputs.size == 1 || path != inputs.first()) -> { haveAudio = true; true }
            else -> false
          }
          if (!take) continue
          extractor.selectTrack(i)
          sources.add(Source(extractor, i))
          used = true
        }
        if (!used) extractor.release()
      }
      if (sources.isEmpty() || !haveVideo) return null

      val mimes = sources.map { it.extractor.getTrackFormat(it.track).getString(MediaFormat.KEY_MIME) ?: "" }
      val webm = mimes.all {
        it == MediaFormat.MIMETYPE_VIDEO_VP8 || it == MediaFormat.MIMETYPE_VIDEO_VP9 ||
          it == MediaFormat.MIMETYPE_AUDIO_OPUS || it == MediaFormat.MIMETYPE_AUDIO_VORBIS
      }
      val target = File(if (webm) "$output.webm" else "$output.mp4")
      val muxer = MediaMuxer(
        target.path,
        if (webm) MediaMuxer.OutputFormat.MUXER_OUTPUT_WEBM else MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4,
      )
      var ok = false
      try {
        var maxSize = 1 shl 20
        for (s in sources) {
          val format = s.extractor.getTrackFormat(s.track)
          if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
            maxSize = maxOf(maxSize, format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE))
          }
          s.outTrack = muxer.addTrack(format)
        }
        muxer.start()
        val buffer = ByteBuffer.allocate(maxOf(maxSize, 4 shl 20))
        val info = MediaCodec.BufferInfo()
        // Each file's samples come in its own order; files are interleaved
        // by time (always the one that is furthest behind).
        val outFor = sources.groupBy { it.extractor }.mapValues { (_, list) -> list.associate { it.track to it.outTrack } }
        val active = outFor.keys.toMutableSet()
        while (active.isNotEmpty()) {
          val ex = active.minBy { val t = it.sampleTime; if (t < 0) Long.MAX_VALUE else t }
          val out = outFor[ex]?.get(ex.sampleTrackIndex)
          if (ex.sampleTrackIndex < 0) {
            active.remove(ex)
            continue
          }
          if (out != null) {
            val size = ex.readSampleData(buffer, 0)
            if (size < 0) {
              active.remove(ex)
              continue
            }
            info.set(0, size, maxOf(0L, ex.sampleTime), toCodecFlags(ex.sampleFlags))
            muxer.writeSampleData(out, buffer, info)
          }
          if (!ex.advance()) active.remove(ex)
        }
        muxer.stop()
        ok = true
      } finally {
        try {
          muxer.release()
        } catch (_: Throwable) {}
        if (!ok) target.delete()
      }
      return target.path
    } catch (e: Throwable) {
      Log.w(TAG, "mux failed", e)
      return null
    } finally {
      sources.map { it.extractor }.distinct().forEach { it.release() }
    }
  }

  private fun toCodecFlags(sampleFlags: Int): Int {
    var flags = 0
    if (sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) flags = flags or MediaCodec.BUFFER_FLAG_KEY_FRAME
    return flags
  }
}
