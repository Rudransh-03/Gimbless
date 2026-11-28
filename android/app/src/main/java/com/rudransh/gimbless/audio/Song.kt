package com.rudransh.gimbless.audio

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTimestamp
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.SystemClock
import com.rudransh.gimbless.core.Beat
import java.nio.ByteOrder
import kotlin.concurrent.thread
import kotlin.math.exp
import kotlin.math.sin

/** A decoded song: interleaved 16-bit PCM at its native rate. */
class DecodedSong(val pcm: ShortArray, val sampleRate: Int, val channels: Int, val title: String) {
    val frames get() = pcm.size / channels
    val duration get() = frames.toDouble() / sampleRate

    /** Mono float at `rate` (linear resample) for the beat detector. */
    fun monoAt(rate: Int): FloatArray {
        val outLen = (frames.toLong() * rate / sampleRate).toInt()
        val out = FloatArray(outLen)
        val step = sampleRate.toDouble() / rate
        for (i in 0 until outLen) {
            val pos = i * step
            val f0 = pos.toInt().coerceAtMost(frames - 1)
            val f1 = (f0 + 1).coerceAtMost(frames - 1)
            val k = (pos - f0).toFloat()
            var a = 0f; var b = 0f
            for (c in 0 until channels) { a += pcm[f0 * channels + c]; b += pcm[f1 * channels + c] }
            out[i] = ((a + (b - a) * k) / channels) / 32768f
        }
        return out
    }

    companion object {
        /** Decodes any audio file Android can play (mp3, m4a, wav, ...). */
        fun decode(context: Context, uri: Uri, title: String): DecodedSong {
            val ex = MediaExtractor()
            ex.setDataSource(context, uri, null)
            val track = (0 until ex.trackCount).first { ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)!!.startsWith("audio/") }
            ex.selectTrack(track)
            val fmt = ex.getTrackFormat(track)
            val codec = MediaCodec.createDecoderByType(fmt.getString(MediaFormat.KEY_MIME)!!)
            codec.configure(fmt, null, null, 0)
            codec.start()
            var rate = fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            val out = ArrayList<ShortArray>()
            var total = 0
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            while (true) {
                if (!inputDone) {
                    val i = codec.dequeueInputBuffer(5000)
                    if (i >= 0) {
                        val n = ex.readSampleData(codec.getInputBuffer(i)!!, 0)
                        if (n < 0) {
                            codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(i, 0, n, ex.sampleTime, 0)
                            ex.advance()
                        }
                    }
                }
                val o = codec.dequeueOutputBuffer(info, 5000)
                if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    rate = codec.outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = codec.outputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                } else if (o >= 0) {
                    val buf = codec.getOutputBuffer(o)!!.order(ByteOrder.nativeOrder())
                    buf.position(info.offset); buf.limit(info.offset + info.size)
                    val sb = buf.asShortBuffer()
                    val chunk = ShortArray(sb.remaining())
                    sb.get(chunk)
                    out.add(chunk); total += chunk.size
                    codec.releaseOutputBuffer(o, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                }
            }
            codec.stop(); codec.release(); ex.release()
            val pcm = ShortArray(total)
            var p = 0
            for (c in out) { c.copyInto(pcm, p); p += c.size }
            return DecodedSong(pcm, rate, channels, title)
        }
    }
}

/**
 * Plays the song for Beat Sync. Playback starts after a short lead-in of silence; the
 * AudioTrack timestamp then tells exactly when song sample 0 reaches the speaker, and that
 * instant becomes video frame 0 (same idea as the iOS host-time scheduling).
 */
class SongPlayer {
    private var track: AudioTrack? = null
    @Volatile private var stop = false

    /**
     * Starts playback and returns the time (ns, on the camera clock) when song sample 0 is heard.
     * Blocks up to ~1 s while the output pipeline reports its timestamp.
     */
    fun startSynced(song: DecodedSong, cameraClockIsBoottime: Boolean): Long {
        stopPlayback()
        val leadFrames = song.sampleRate * 3 / 10   // 300 ms of silence before the song
        val t = build(song.sampleRate, song.channels)
        track = t
        stop = false
        t.play()
        thread(name = "song") {
            val silence = ShortArray(leadFrames * song.channels)
            t.write(silence, 0, silence.size)
            var pos = 0
            val chunk = 4096 * song.channels
            while (!stop && pos < song.pcm.size) {
                val n = minOf(chunk, song.pcm.size - pos)
                val w = t.write(song.pcm, pos, n)
                if (w <= 0) break
                pos += w
            }
        }
        // Map frame `leadFrames` (song 0:00) to the system clock once the timestamp is valid.
        val ts = AudioTimestamp()
        val deadline = System.nanoTime() + 1_000_000_000L
        while (System.nanoTime() < deadline) {
            if (t.getTimestamp(ts) && ts.framePosition > 0) break
            Thread.sleep(5)
        }
        val monoNs = ts.nanoTime + (leadFrames - ts.framePosition) * 1_000_000_000L / song.sampleRate
        return if (cameraClockIsBoottime) monoNs + (SystemClock.elapsedRealtimeNanos() - System.nanoTime()) else monoNs
    }

    /** Plays ~4 s from a beat near the 20% mark with a click on each detected beat. */
    fun playPreview(song: DecodedSong, beats: List<Beat>) {
        stopPlayback()
        val start = beats.firstOrNull { it.time >= song.duration * 0.2 }?.time ?: 0.0
        val f0 = (start * song.sampleRate).toInt()
        val frames = minOf(4 * song.sampleRate, song.frames - f0)
        if (frames <= 0) return
        val seg = ShortArray(frames * song.channels)
        song.pcm.copyInto(seg, 0, f0 * song.channels, (f0 + frames) * song.channels)
        val clickLen = (0.03 * song.sampleRate).toInt()
        for (b in beats) {
            if (b.time < start || b.time >= start + 4) continue
            val at = ((b.time - start) * song.sampleRate).toInt()
            for (i in 0 until clickLen) {
                if (at + i >= frames) break
                val tt = i.toDouble() / song.sampleRate
                val v = (sin(2 * Math.PI * 2000 * tt) * exp(-tt / 0.006) * 0.8 * 32767).toInt()
                for (c in 0 until song.channels) {
                    val k = (at + i) * song.channels + c
                    seg[k] = (seg[k] + v).coerceIn(-32768, 32767).toShort()
                }
            }
        }
        val t = build(song.sampleRate, song.channels)
        track = t
        stop = false
        t.play()
        thread(name = "preview") { t.write(seg, 0, seg.size) }
    }

    private fun build(rate: Int, channels: Int): AudioTrack {
        val mask = if (channels >= 2) AudioFormat.CHANNEL_OUT_STEREO else AudioFormat.CHANNEL_OUT_MONO
        val min = AudioTrack.getMinBufferSize(rate, mask, AudioFormat.ENCODING_PCM_16BIT)
        return AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setAudioFormat(AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(rate).setChannelMask(mask).build())
            .setBufferSizeInBytes(min * 4)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
    }

    fun stopPlayback() {
        stop = true
        track?.let { try { it.pause(); it.flush(); it.stop() } catch (_: Exception) {}; it.release() }
        track = null
    }
}
