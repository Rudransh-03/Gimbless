package com.rudransh.gimbless.record

import android.annotation.SuppressLint
import android.content.ContentValues
import android.content.Context
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaMuxer
import android.media.MediaRecorder
import android.os.Environment
import android.os.SystemClock
import android.provider.MediaStore
import android.util.Log
import android.view.Surface
import java.io.File
import kotlin.concurrent.thread

/**
 * 1080x1920 video from a GL input surface plus optional mic AAC, muxed to MP4.
 * SDR: HEVC (H.264 fallback), ~20 Mbps at 30 fps. HDR: HEVC Main10 tagged BT.2020 / HLG
 * (+25% bitrate), from the 10-bit HLG surface the GL pipeline renders. Presentation times are camera timestamps (ns); everything is
 * rebased so the file starts at `startNs` (video frame 0 / song 0:00 in Beat Sync).
 */
class Recorder(
    private val file: File,
    fps: Int,
    private val withAudio: Boolean,
    private val cameraClockIsBoottime: Boolean,
    val hdr: Boolean = false,
) {
    val width = 1080
    val height = 1920
    val mime: String
    private val video: MediaCodec
    val inputSurface: Surface
    private var audio: MediaCodec? = null
    private var audioRecord: AudioRecord? = null
    private val muxer = MediaMuxer(file.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
    private val lock = Object()
    private var videoTrack = -1
    private var audioTrack = -1
    private var muxerStarted = false
    @Volatile private var stopping = false
    @Volatile var startNs: Long = Long.MIN_VALUE
    private var lastVideoUs = -1L
    private var lastAudioUs = -1L
    var framesWritten = 0; private set
    private var videoThread: Thread? = null
    private var audioThread: Thread? = null

    init {
        val hdrCodec = if (hdr) com.rudransh.gimbless.HdrSupport.encoder(width, height) else null
        mime = if (hdrCodec != null) MediaFormat.MIMETYPE_VIDEO_HEVC else pickMime()
        val fmt = MediaFormat.createVideoFormat(mime, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, 20_000_000 * maxOf(fps, 30) / 30 * (if (hdrCodec != null) 5 else 4) / 4)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            if (hdrCodec != null) {
                setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10)
                setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT2020)
                setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_HLG)
            } else {
                setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
                setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
            }
            setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
        }
        video = if (hdrCodec != null) MediaCodec.createByCodecName(hdrCodec) else MediaCodec.createEncoderByType(mime)
        video.configure(fmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        inputSurface = video.createInputSurface()
    }

    private fun pickMime(): String {
        val list = MediaCodecList(MediaCodecList.REGULAR_CODECS)
        fun ok(m: String) = list.codecInfos.any { info ->
            info.isEncoder && info.supportedTypes.any { it.equals(m, true) } &&
                info.getCapabilitiesForType(m).videoCapabilities?.isSizeSupported(width, height) == true
        }
        return if (ok(MediaFormat.MIMETYPE_VIDEO_HEVC)) MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC
    }

    @SuppressLint("MissingPermission")
    fun start() {
        video.start()
        videoThread = thread(name = "video-enc") { drain(video, isVideo = true) }
        if (withAudio) {
            val rate = 48_000
            val minBuf = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val rec = try {
                AudioRecord(MediaRecorder.AudioSource.CAMCORDER, rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(minBuf, 8192) * 2)
            } catch (e: Exception) { null }
            if (rec != null && rec.state == AudioRecord.STATE_INITIALIZED) {
                val afmt = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, rate, 1).apply {
                    setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                    setInteger(MediaFormat.KEY_BIT_RATE, 128_000)
                    setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
                }
                val enc = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
                enc.configure(afmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                enc.start()
                audio = enc
                audioRecord = rec
                rec.startRecording()
                audioThread = thread(name = "audio-enc") { feedAudio(rec, enc, rate) }
                thread(name = "audio-drain") { drain(enc, isVideo = false) }
            }
        }
    }

    /** Mic PCM -> AAC, stamped on the camera clock so audio lines up with video. */
    private fun feedAudio(rec: AudioRecord, enc: MediaCodec, rate: Int) {
        val buf = ByteArray(4096)
        var framesRead = 0L
        val ts = AudioTimestamp()
        val base = if (cameraClockIsBoottime) AudioTimestamp.TIMEBASE_BOOTTIME else AudioTimestamp.TIMEBASE_MONOTONIC
        while (!stopping) {
            val n = rec.read(buf, 0, buf.size)
            if (n <= 0) continue
            val frames = n / 2
            // Time of the first sample in this chunk.
            val ns = if (rec.getTimestamp(ts, base) == AudioRecord.SUCCESS) {
                ts.nanoTime + (framesRead - ts.framePosition) * 1_000_000_000L / rate
            } else {
                (if (cameraClockIsBoottime) SystemClock.elapsedRealtimeNanos() else System.nanoTime()) - frames * 1_000_000_000L / rate
            }
            framesRead += frames
            val idx = enc.dequeueInputBuffer(10_000)
            if (idx >= 0) {
                val ib = enc.getInputBuffer(idx)!!
                ib.clear()
                ib.put(buf, 0, minOf(n, ib.remaining()))
                enc.queueInputBuffer(idx, 0, minOf(n, ib.capacity()), ns / 1000, 0)
            }
        }
        val idx = enc.dequeueInputBuffer(10_000)
        if (idx >= 0) enc.queueInputBuffer(idx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
    }

    private fun drain(codec: MediaCodec, isVideo: Boolean) {
        val info = MediaCodec.BufferInfo()
        while (true) {
            val idx = codec.dequeueOutputBuffer(info, 10_000)
            if (idx == MediaCodec.INFO_TRY_AGAIN_LATER) {
                if (stopping && isVideo && videoEosSent && System.nanoTime() - eosAt > 2_000_000_000L) break
                continue
            }
            if (idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                synchronized(lock) {
                    if (isVideo) videoTrack = muxer.addTrack(codec.outputFormat) else audioTrack = muxer.addTrack(codec.outputFormat)
                    maybeStartMuxer()
                }
                continue
            }
            if (idx < 0) continue
            val out = codec.getOutputBuffer(idx)!!
            val eos = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
            if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) info.size = 0
            if (info.size > 0) write(isVideo, out, info)
            codec.releaseOutputBuffer(idx, false)
            if (eos) break
        }
    }

    private fun maybeStartMuxer() {
        val needAudio = audio != null
        if (!muxerStarted && videoTrack >= 0 && (!needAudio || audioTrack >= 0)) {
            muxer.start()
            muxerStarted = true
            lock.notifyAll()
        }
    }

    private fun write(isVideo: Boolean, data: java.nio.ByteBuffer, info: MediaCodec.BufferInfo) {
        synchronized(lock) {
            while (!muxerStarted && !stopping) lock.wait(50)
            if (!muxerStarted) return
            val start = startNs
            if (start == Long.MIN_VALUE) return
            val us = info.presentationTimeUs - start / 1000
            if (us < 0) return
            if (isVideo) {
                if (us <= lastVideoUs) return
                lastVideoUs = us
                framesWritten++
            } else {
                if (us <= lastAudioUs) return
                lastAudioUs = us
            }
            val copy = MediaCodec.BufferInfo().apply { set(info.offset, info.size, us, info.flags) }
            muxer.writeSampleData(if (isVideo) videoTrack else audioTrack, data, copy)
        }
    }

    @Volatile private var videoEosSent = false
    private var eosAt = 0L

    /** Stops everything and returns the finished file (or null if nothing was written). */
    fun finish(): File? {
        stopping = true
        try { video.signalEndOfInputStream() } catch (_: Exception) {}
        videoEosSent = true
        eosAt = System.nanoTime()
        videoThread?.join(3000)
        audioThread?.join(1000)
        try { audioRecord?.stop() } catch (_: Exception) {}
        audioRecord?.release()
        Thread.sleep(100)
        try { audio?.stop() } catch (_: Exception) {}
        audio?.release()
        try { video.stop() } catch (_: Exception) {}
        video.release()
        inputSurface.release()
        val ok = synchronized(lock) { muxerStarted && framesWritten > 0 }
        try { if (muxerStarted) muxer.stop() } catch (e: Exception) { Log.w("Gimbless.Rec", "muxer stop: $e") }
        muxer.release()
        return if (ok) file else { file.delete(); null }
    }

    companion object {
        /** Copies the finished file into the gallery (Movies/Gimbless). No permission needed on Android 10+. */
        fun saveToGallery(context: Context, file: File, displayName: String, description: String): Boolean {
            val resolver = context.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, displayName)
                put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                put(MediaStore.Video.Media.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/Gimbless")
                put(MediaStore.Video.Media.DESCRIPTION, description)
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values) ?: return false
            return try {
                resolver.openOutputStream(uri)!!.use { out -> file.inputStream().use { it.copyTo(out) } }
                values.clear()
                values.put(MediaStore.Video.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                file.delete()
                true
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                false
            }
        }
    }
}
