package com.voiceflow.mobile

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Process
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import kotlin.math.abs

sealed class RecordingResult {
    data object TooShort : RecordingResult()
    data class Silent(val file: File, val durationMs: Long) : RecordingResult()
    data class Speech(val file: File, val durationMs: Long) : RecordingResult()
}

object WavFormat {
    const val SAMPLE_RATE = 16_000
    const val CHANNELS = 1
    const val BITS_PER_SAMPLE = 16
    const val HEADER_BYTES = 44
    const val SILENCE_PEAK_THRESHOLD = 16
    const val MIN_DURATION_MS = 200L

    fun header(pcmByteCount: Long, sampleRate: Int = SAMPLE_RATE): ByteArray {
        val byteRate = sampleRate * CHANNELS * (BITS_PER_SAMPLE / 8)
        val blockAlign = CHANNELS * (BITS_PER_SAMPLE / 8)
        val clampedPcm = pcmByteCount.coerceAtMost(Int.MAX_VALUE.toLong() - 36).toInt()
        val riffChunkSize = 36 + clampedPcm
        return ByteArray(HEADER_BYTES).also { h ->
            h[0] = 'R'.code.toByte(); h[1] = 'I'.code.toByte(); h[2] = 'F'.code.toByte(); h[3] = 'F'.code.toByte()
            putLeInt(h, 4, riffChunkSize)
            h[8] = 'W'.code.toByte(); h[9] = 'A'.code.toByte(); h[10] = 'V'.code.toByte(); h[11] = 'E'.code.toByte()
            h[12] = 'f'.code.toByte(); h[13] = 'm'.code.toByte(); h[14] = 't'.code.toByte(); h[15] = ' '.code.toByte()
            putLeInt(h, 16, 16)
            putLeShort(h, 20, 1)
            putLeShort(h, 22, CHANNELS)
            putLeInt(h, 24, sampleRate)
            putLeInt(h, 28, byteRate)
            putLeShort(h, 32, blockAlign)
            putLeShort(h, 34, BITS_PER_SAMPLE)
            h[36] = 'd'.code.toByte(); h[37] = 'a'.code.toByte(); h[38] = 't'.code.toByte(); h[39] = 'a'.code.toByte()
            putLeInt(h, 40, clampedPcm)
        }
    }

    fun peakOfPcm16Le(bytes: ByteArray, length: Int = bytes.size): Int {
        var peak = 0
        var i = 0
        val limit = length - (length % 2)
        while (i < limit) {
            val sample = (bytes[i].toInt() and 0xFF) or (bytes[i + 1].toInt() shl 8)
            val magnitude = abs(sample.toShort().toInt())
            if (magnitude > peak) peak = magnitude
            i += 2
        }
        return peak
    }

    fun durationMs(pcmByteCount: Long, sampleRate: Int = SAMPLE_RATE): Long =
        (pcmByteCount * 1000L) / (sampleRate.toLong() * CHANNELS * (BITS_PER_SAMPLE / 8))

    fun isFlatSilence(maxPeak: Int): Boolean = maxPeak <= SILENCE_PEAK_THRESHOLD

    private fun putLeInt(buf: ByteArray, offset: Int, value: Int) {
        buf[offset] = (value and 0xFF).toByte()
        buf[offset + 1] = ((value shr 8) and 0xFF).toByte()
        buf[offset + 2] = ((value shr 16) and 0xFF).toByte()
        buf[offset + 3] = ((value shr 24) and 0xFF).toByte()
    }

    private fun putLeShort(buf: ByteArray, offset: Int, value: Int) {
        buf[offset] = (value and 0xFF).toByte()
        buf[offset + 1] = ((value shr 8) and 0xFF).toByte()
    }
}

class Recorder {
    @Volatile private var recording = false
    @Volatile private var latestLevel = 0f
    @Volatile private var maxPeak = 0
    @Volatile private var pcmBytes = 0L

    private var audioRecord: AudioRecord? = null
    private var readerThread: Thread? = null

    var currentFile: File? = null
        private set

    val isRecording: Boolean get() = recording

    fun level(): Float = if (recording) latestLevel else 0f

    fun start(outputDir: File): File {
        stopQuietly()
        outputDir.mkdirs()
        val file = File(outputDir, "rec-${System.currentTimeMillis()}.wav")
        val minBuf = AudioRecord.getMinBufferSize(
            WavFormat.SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuf <= 0) throw IllegalStateException("Microphone configuration unsupported")
        val recordBufBytes = maxOf(minBuf * 2, 6_400)
        val ar = AudioRecord(
            MediaRecorder.AudioSource.MIC,
            WavFormat.SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            recordBufBytes,
        )
        if (ar.state != AudioRecord.STATE_INITIALIZED) {
            ar.release()
            throw IllegalStateException("Microphone failed to initialize")
        }
        val out = BufferedOutputStream(FileOutputStream(file))
        try {
            out.write(ByteArray(WavFormat.HEADER_BYTES))
            ar.startRecording()
        } catch (e: Exception) {
            runCatching { out.close() }
            runCatching { ar.release() }
            file.delete()
            throw e
        }

        latestLevel = 0f
        maxPeak = 0
        pcmBytes = 0L
        audioRecord = ar
        currentFile = file
        recording = true

        val thread = Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
            val chunk = ByteArray(1_280)
            try {
                while (recording) {
                    val read = ar.read(chunk, 0, chunk.size)
                    if (read > 0) {
                        val even = read - (read % 2)
                        if (even > 0) {
                            out.write(chunk, 0, even)
                            pcmBytes += even
                            val peak = WavFormat.peakOfPcm16Le(chunk, even)
                            if (peak > maxPeak) maxPeak = peak
                            latestLevel = minOf(1f, peak / 32767f)
                        }
                    } else if (read < 0) {
                        break
                    }
                }
            } catch (_: Exception) {
            } finally {
                runCatching { out.flush() }
                runCatching { out.close() }
            }
        }, "vf-audio-record")
        readerThread = thread
        thread.start()
        return file
    }

    fun stop(): RecordingResult {
        val ar = audioRecord ?: return RecordingResult.TooShort
        val file = currentFile
        val thread = readerThread
        recording = false
        audioRecord = null
        currentFile = null
        readerThread = null
        latestLevel = 0f

        runCatching { ar.stop() }
        runCatching { thread?.join(1_500) }
        runCatching { ar.release() }

        if (file == null || !file.exists()) return RecordingResult.TooShort
        val writtenPcm = pcmBytes
        val durationMs = WavFormat.durationMs(writtenPcm)
        if (durationMs < WavFormat.MIN_DURATION_MS || writtenPcm < 6_400L) {
            file.delete()
            return RecordingResult.TooShort
        }
        return try {
            RandomAccessFile(file, "rw").use { raf ->
                raf.seek(0)
                raf.write(WavFormat.header(writtenPcm))
            }
            if (WavFormat.isFlatSilence(maxPeak)) {
                RecordingResult.Silent(file, durationMs)
            } else {
                RecordingResult.Speech(file, durationMs)
            }
        } catch (_: Exception) {
            file.delete()
            RecordingResult.TooShort
        }
    }

    fun stopQuietly() {
        val ar = audioRecord
        val thread = readerThread
        val file = currentFile
        recording = false
        audioRecord = null
        readerThread = null
        currentFile = null
        latestLevel = 0f
        runCatching { ar?.stop() }
        runCatching { thread?.join(1_000) }
        runCatching { ar?.release() }
        file?.delete()
    }
}
