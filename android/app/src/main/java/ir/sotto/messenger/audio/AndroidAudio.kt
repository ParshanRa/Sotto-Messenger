package ir.sotto.messenger.audio

import android.annotation.SuppressLint
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaPlayer
import android.media.MediaRecorder
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Native Android 16 kHz 16-bit mono PCM audio engine matching Windows WinAudio.cs.
 * Supports voice notes (.wav), live PC3 encrypted voice calls (non-blocking teardown),
 * and Acoustic Crystal Chime live mic listening + speaker playback.
 */
class AndroidAudio {
    companion object {
        const val SAMPLE_RATE = 16000
        private const val FRAME_BYTES = 1280 // 40 ms @ 16 kHz 16-bit mono

        fun wrapWav(pcm: ByteArray): ByteArray {
            val baos = ByteArrayOutputStream(44 + pcm.size)
            val dos = DataOutputStream(baos)
            fun leInt(v: Int) {
                dos.write(v and 255)
                dos.write((v shr 8) and 255)
                dos.write((v shr 16) and 255)
                dos.write((v shr 24) and 255)
            }
            fun leShort(v: Int) {
                dos.write(v and 255)
                dos.write((v shr 8) and 255)
            }
            dos.writeBytes("RIFF"); leInt(36 + pcm.size); dos.writeBytes("WAVE")
            dos.writeBytes("fmt "); leInt(16); leShort(1); leShort(1); leInt(SAMPLE_RATE); leInt(SAMPLE_RATE * 2); leShort(2); leShort(16)
            dos.writeBytes("data"); leInt(pcm.size); dos.write(pcm)
            return baos.toByteArray()
        }

        fun wrapCompactVoiceWav(pcm16k16: ByteArray): ByteArray {
            // Downsample 16kHz 16-bit mono -> 8kHz 8-bit unsigned PCM WAV (4x smaller = 8 KB/sec!)
            val numSamples8k = pcm16k16.size / 4
            val pcm8 = ByteArray(numSamples8k)
            for (i in 0 until numSamples8k) {
                val off = i * 4
                val s1 = (pcm16k16[off].toInt() and 0xFF) or (pcm16k16[off + 1].toInt() shl 8)
                val s2 = (pcm16k16[off + 2].toInt() and 0xFF) or (pcm16k16[off + 3].toInt() shl 8)
                val avg = (s1 + s2) / 2
                pcm8[i] = (((avg + 32768) ushr 8) and 0xFF).toByte()
            }
            val sr = 8000
            val baos = ByteArrayOutputStream(44 + pcm8.size)
            val dos = DataOutputStream(baos)
            fun leInt(v: Int) { dos.write(v and 0xFF); dos.write((v ushr 8) and 0xFF); dos.write((v ushr 16) and 0xFF); dos.write((v ushr 24) and 0xFF) }
            fun leShort(v: Int) { dos.write(v and 0xFF); dos.write((v ushr 8) and 0xFF) }
            dos.writeBytes("RIFF"); leInt(36 + pcm8.size); dos.writeBytes("WAVE")
            dos.writeBytes("fmt "); leInt(16); leShort(1); leShort(1); leInt(sr); leInt(sr); leShort(1); leShort(8)
            dos.writeBytes("data"); leInt(pcm8.size); dos.write(pcm8)
            return baos.toByteArray()
        }

        fun extractPcmFromWav(wav: ByteArray): ByteArray {
            if (wav.size < 44) return ByteArray(0)
            var pos = 12
            while (pos + 8 <= wav.size) {
                val id = String(wav, pos, 4, Charsets.US_ASCII)
                val len = ByteBuffer.wrap(wav, pos + 4, 4).order(ByteOrder.LITTLE_ENDIAN).int
                pos += 8
                if (id == "data" && len > 0 && pos + len <= wav.size) {
                    return wav.copyOfRange(pos, pos + len)
                }
                pos += maxOf(0, len)
            }
            return ByteArray(0)
        }
    }

    private val recording = AtomicBoolean(false)
    @Volatile var isMuted = false
    private val voiceBufLock = Any()
    private var recorder: AudioRecord? = null
    private var recThread: Thread? = null
    private var track: AudioTrack? = null
    private var player: MediaPlayer? = null
    private var voiceOut: ByteArrayOutputStream? = null

    val isRecording: Boolean get() = recording.get()

    @SuppressLint("MissingPermission")
    fun startVoiceRecording(): Boolean {
        stopCaptureSync()
        val minBuf = maxOf(AudioRecord.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), FRAME_BYTES * 2)
        val rec = AudioRecord(MediaRecorder.AudioSource.MIC, SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, minBuf)
        if (rec.state != AudioRecord.STATE_INITIALIZED) { rec.release(); return false }
        recorder = rec
        synchronized(voiceBufLock) { voiceOut = ByteArrayOutputStream() }
        recording.set(true)
        rec.startRecording()
        recThread = Thread({
            val buf = ByteArray(FRAME_BYTES)
            while (recording.get()) {
                val n = try { rec.read(buf, 0, buf.size) } catch (_: Exception) { -1 }
                if (n > 0) synchronized(voiceBufLock) { voiceOut?.write(buf, 0, n) }
                else if (n < 0) break
            }
        }, "obs-rec").apply { isDaemon = true; start() }
        return true
    }

    fun stopVoiceRecordingWav(): Pair<ByteArray, Int> {
        stopCaptureSync()
        val pcm = synchronized(voiceBufLock) {
            val b = voiceOut?.toByteArray() ?: ByteArray(0)
            voiceOut = null
            b
        }
        val dur = maxOf(1, ((pcm.size + SAMPLE_RATE) / (SAMPLE_RATE * 2)))
        return Pair(wrapCompactVoiceWav(pcm), dur)
    }

    /** Raw 16kHz 16-bit WAV capture (used for Acoustic Chime decoding). */
    fun stopVoiceRecordingRaw16kWav(): Pair<ByteArray, Int> {
        stopCaptureSync()
        val pcm = synchronized(voiceBufLock) {
            val b = voiceOut?.toByteArray() ?: ByteArray(0)
            voiceOut = null
            b
        }
        val dur = maxOf(1, pcm.size / (SAMPLE_RATE * 2))
        return Pair(wrapWav(pcm), dur)
    }

    /** Captures live 16 kHz 16-bit mono PCM for Acoustic Crystal Chime listening. */
    @SuppressLint("MissingPermission")
    fun startAcousticListen(onPcmChunk: (ByteArray) -> Unit): Boolean {
        stopCapture()
        val minBuf = maxOf(AudioRecord.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), FRAME_BYTES * 2)
        val rec = AudioRecord(MediaRecorder.AudioSource.MIC, SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, minBuf)
        if (rec.state != AudioRecord.STATE_INITIALIZED) { rec.release(); return false }
        recorder = rec
        recording.set(true)
        rec.startRecording()
        Thread({
            val buf = ByteArray(FRAME_BYTES)
            while (recording.get()) {
                val n = rec.read(buf, 0, buf.size)
                if (n > 0) onPcmChunk(buf.copyOf(n))
            }
        }, "obs-chime-rx").apply { isDaemon = true; start() }
        return true
    }

    fun stopAcousticListen() {
        stopCapture()
    }

    @Volatile private var activePlaybackTrack: AudioTrack? = null

    fun stopPlayback() {
        val t = activePlaybackTrack
        activePlaybackTrack = null
        try { t?.stop(); t?.release() } catch (_: Exception) {}
    }

    /** Plays any mono PCM WAV (8kHz 8-bit compact voice OR 16kHz 16-bit Acoustic Chime) with seek + progress callback! */
    fun playWavBytes(
        wavBytes: ByteArray,
        onProgress: ((Float) -> Unit)? = null,
        onDone: (() -> Unit)? = null,
        startFraction: Float = 0f
    ) {
        if (wavBytes.size < 44) { onDone?.invoke(); return }
        stopPlayback()
        var sr = SAMPLE_RATE
        var bits = 16
        try {
            sr = (wavBytes[24].toInt() and 0xFF) or ((wavBytes[25].toInt() and 0xFF) shl 8) or ((wavBytes[26].toInt() and 0xFF) shl 16) or ((wavBytes[27].toInt() and 0xFF) shl 24)
            bits = (wavBytes[34].toInt() and 0xFF) or ((wavBytes[35].toInt() and 0xFF) shl 8)
            if (sr < 4000 || sr > 48000) sr = SAMPLE_RATE
        } catch (_: Exception) {}
        val rawPcm = extractPcmFromWav(wavBytes)
        if (rawPcm.isEmpty()) { onDone?.invoke(); return }
        // Convert 8-bit unsigned PCM to 16-bit signed PCM for universal Android AudioTrack compatibility
        val fullPcm16 = if (bits == 8) {
            ByteArray(rawPcm.size * 2).also { out ->
                for (i in rawPcm.indices) {
                    val s = ((rawPcm[i].toInt() and 0xFF) - 128) shl 8
                    out[i * 2] = (s and 0xFF).toByte()
                    out[i * 2 + 1] = ((s ushr 8) and 0xFF).toByte()
                }
            }
        } else rawPcm

        val clampedStart = startFraction.coerceIn(0f, 0.96f)
        val startByte = ((fullPcm16.size * clampedStart).toInt() and -2).coerceIn(0, maxOf(0, fullPcm16.size - 2))
        val pcm16 = if (startByte > 0) fullPcm16.copyOfRange(startByte, fullPcm16.size) else fullPcm16

        Thread({
            var t: AudioTrack? = null
            try {
                val bufSz = maxOf(AudioTrack.getMinBufferSize(sr, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT), pcm16.size)
                t = AudioTrack.Builder()
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build()
                    )
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setSampleRate(sr)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                            .build()
                    )
                    .setBufferSizeInBytes(bufSz)
                    .setTransferMode(AudioTrack.MODE_STATIC)
                    .build()
                activePlaybackTrack = t
                t.write(pcm16, 0, pcm16.size)
                t.play()
                val remDurMs = maxOf(180L, (pcm16.size.toLong() * 1000L) / (sr * 2L))
                val t0 = System.currentTimeMillis()
                while (activePlaybackTrack === t) {
                    val el = System.currentTimeMillis() - t0
                    val localFrac = (el.toFloat() / remDurMs.toFloat()).coerceIn(0f, 1f)
                    val totalFrac = (clampedStart + (1f - clampedStart) * localFrac).coerceIn(0f, 1f)
                    onProgress?.invoke(totalFrac)
                    if (el >= remDurMs + 100L) break
                    Thread.sleep(45)
                }
            } catch (_: Exception) {
            } finally {
                val finishedNormally = activePlaybackTrack === t
                if (finishedNormally) activePlaybackTrack = null
                try { t?.stop(); t?.release() } catch (_: Exception) {}
                if (finishedNormally) onDone?.invoke()
            }
        }, "obs-wav-play").apply { isDaemon = true; start() }
    }

    @SuppressLint("MissingPermission")
    fun startCallAudio(onMicFrame: (ByteArray) -> Unit): Boolean {
        stopCallAudio()
        val minOut = maxOf(AudioTrack.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT), FRAME_BYTES * 2)
        track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build()
            )
            .setBufferSizeInBytes(minOut)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build().apply { play() }

        val minIn = maxOf(AudioRecord.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), FRAME_BYTES * 2)
        val rec = AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, minIn)
        if (rec.state != AudioRecord.STATE_INITIALIZED) { rec.release(); return false }
        recorder = rec
        isMuted = false
        recording.set(true)
        rec.startRecording()
        Thread({
            val buf = ByteArray(FRAME_BYTES)
            while (recording.get()) {
                val n = rec.read(buf, 0, buf.size)
                if (n > 0 && !isMuted) onMicFrame(buf.copyOf(n))
            }
        }, "obs-call-mic").apply { isDaemon = true; start() }
        return true
    }

    fun playCallFrame(pcm: ByteArray) {
        try { track?.write(pcm, 0, pcm.size) } catch (_: Exception) {}
    }

    fun stopCallAudio() {
        val oldRec = recorder
        val oldTrack = track
        recording.set(false)
        recorder = null
        track = null
        Thread({
            try { oldRec?.stop(); oldRec?.release() } catch (_: Exception) {}
            try { oldTrack?.stop(); oldTrack?.release() } catch (_: Exception) {}
        }, "obs-audio-close").apply { isDaemon = true; start() }
    }

    private fun stopCaptureSync() {
        val oldRec = recorder
        val oldThr = recThread
        recording.set(false)
        recorder = null
        recThread = null
        if (oldRec != null) {
            try { oldRec.stop() } catch (_: Exception) {}
            try { oldThr?.join(180) } catch (_: Exception) {}
            try { oldRec.release() } catch (_: Exception) {}
        }
    }

    private fun stopCapture() {
        val oldRec = recorder
        recording.set(false)
        recorder = null
        recThread = null
        if (oldRec != null) {
            Thread({
                try { oldRec.stop(); oldRec.release() } catch (_: Exception) {}
            }, "obs-rec-close").apply { isDaemon = true; start() }
        }
    }

    fun playWavFile(path: String) {
        try {
            player?.stop()
            player?.release()
            player = MediaPlayer().apply {
                setDataSource(path)
                prepare()
                start()
            }
        } catch (_: Exception) {}
    }

    fun release() {
        stopCallAudio()
        try { player?.stop(); player?.release() } catch (_: Exception) {}
        player = null
    }
}
