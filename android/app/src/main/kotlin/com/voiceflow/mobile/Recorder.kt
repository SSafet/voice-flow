package com.voiceflow.mobile

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Process
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs

sealed class RecordingResult {
    data object TooShort : RecordingResult()
    data class Silent(val file: File, val durationMs: Long) : RecordingResult()
    data class Speech(val file: File, val durationMs: Long, val spoken: SpokenPieces? = null) : RecordingResult()

    /** Null for a take that was too short to keep. */
    fun queueItem(mode: String, createdAt: Long = System.currentTimeMillis()): QueueItem? = when (this) {
        TooShort -> null
        is Silent -> QueueItem(
            file.name, file.absolutePath, mode, createdAt,
            QueueStatus.FAILED, "The microphone sent only silence", durationMs = durationMs,
        )
        is Speech -> QueueItem(file.name, file.absolutePath, mode, createdAt, durationMs = durationMs)
    }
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

    private fun pcmBytes(file: File): Long = maxOf(0L, file.length() - HEADER_BYTES) and 1L.inv()

    /** A recording is written with an empty header, which stays empty when the app dies before the end. */
    fun repairHeader(file: File) = RandomAccessFile(file, "rw").use { raf ->
        if (raf.length() > HEADER_BYTES && raf.read() == 0) {
            raf.seek(0)
            raf.write(header(pcmBytes(file)))
            raf.fd.sync()
        }
    }

    /** Closes a take from what is on disk. Only a take too short to hold a word is deleted. */
    fun finish(file: File, peak: Int = peakOf(file)): RecordingResult {
        val durationMs = durationMs(pcmBytes(file))
        if (durationMs < MIN_DURATION_MS) {
            file.delete()
            return RecordingResult.TooShort
        }
        runCatching { repairHeader(file) }
        return if (isFlatSilence(peak)) RecordingResult.Silent(file, durationMs) else RecordingResult.Speech(file, durationMs)
    }

    private fun peakOf(file: File): Int = file.inputStream().use { input ->
        input.skip(HEADER_BYTES.toLong())
        val block = ByteArray(64_000)
        var peak = 0
        while (true) {
            val read = input.read(block)
            if (read <= 0) break
            peak = maxOf(peak, peakOfPcm16Le(block, read))
        }
        peak
    }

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

interface Microphone {
    fun start()
    fun read(into: ByteArray): Int
    fun stop()
    fun release()
}

private class PhoneMicrophone : Microphone {
    private val record: AudioRecord

    init {
        val minBuf = AudioRecord.getMinBufferSize(
            WavFormat.SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuf <= 0) throw IllegalStateException("Microphone configuration unsupported")
        record = AudioRecord(
            MediaRecorder.AudioSource.MIC,
            WavFormat.SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            maxOf(minBuf * 2, 6_400),
        )
        if (record.state != AudioRecord.STATE_INITIALIZED) {
            record.release()
            throw IllegalStateException("Microphone failed to initialize")
        }
    }

    override fun start() = record.startRecording()
    override fun read(into: ByteArray): Int = record.read(into, 0, into.size)
    override fun stop() = record.stop()
    override fun release() = record.release()
}

class Recorder(private val openMicrophone: () -> Microphone = ::PhoneMicrophone) {
    private class Take(val file: File, val microphone: Microphone, val spoken: SpokenPieces) {
        @Volatile var running = true
        @Volatile var level = 0f
        @Volatile var peak = 0
        var reader: Thread? = null

        fun close(waitMs: Long) {
            running = false
            runCatching { microphone.stop() }
            runCatching { reader?.join(waitMs) }
            runCatching { microphone.release() }
        }
    }

    private var take: Take? = null

    /** Called off the main thread when a take can hear or save nothing more. It stays open until `stop`. */
    @Volatile var onBroken: (file: File, reason: String) -> Unit = { _, _ -> }

    val currentFile: File? get() = take?.file
    val isRecording: Boolean get() = take != null

    fun level(): Float = take?.level ?: 0f

    fun start(outputDir: File, spoken: SpokenPieces) {
        check(take == null) { "Already recording" }
        outputDir.mkdirs()
        val microphone = openMicrophone()
        val file = File(outputDir, "rec-${System.currentTimeMillis()}.wav")
        inHand.add(file.name)
        val out = try {
            FileOutputStream(file).also {
                it.write(ByteArray(WavFormat.HEADER_BYTES))
                microphone.start()
            }
        } catch (e: Exception) {
            runCatching { microphone.release() }
            file.delete()
            letGo(file)
            throw e
        }
        val take = Take(file, microphone, spoken)
        this.take = take
        take.reader = Thread({ read(take, out) }, "vf-audio-record").apply { start() }
    }

    private fun read(take: Take, out: FileOutputStream) {
        runCatching { Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO) }
        val chunk = ByteArray(1_280)
        var failure: String? = null
        try {
            while (take.running && failure == null) {
                val read = take.microphone.read(chunk)
                val even = read - (read % 2)
                if (read < 0) {
                    failure = "The microphone stopped"
                } else if (even > 0) {
                    out.write(chunk, 0, even)
                    take.spoken.append(chunk, even)
                    val peak = WavFormat.peakOfPcm16Le(chunk, even)
                    if (peak > take.peak) take.peak = peak
                    take.level = minOf(1f, peak / 32767f)
                }
            }
        } catch (_: Exception) {
            failure = "The phone could not save more audio"
        } finally {
            runCatching { out.fd.sync() }
            runCatching { out.close() }
        }
        if (take.running) failure?.let { onBroken(take.file, it) }
    }

    /** Ends the take and keeps it. The file belongs to the caller until `letGo`. */
    fun stop(): RecordingResult {
        val take = take ?: return RecordingResult.TooShort
        this.take = null
        take.close(waitMs = 1_500)
        val result = WavFormat.finish(take.file, take.peak)
        if (result is RecordingResult.Speech) return result.copy(spoken = take.spoken)
        take.spoken.stop()
        if (result == RecordingResult.TooShort) letGo(take.file)
        return result
    }

    /** The user's own cancel, and the only way to throw a take away. */
    fun cancel() {
        val take = take ?: return
        this.take = null
        take.spoken.stop()
        take.close(waitMs = 1_000)
        take.file.delete()
        letGo(take.file)
    }

    companion object {
        private val inHand: MutableSet<String> = ConcurrentHashMap.newKeySet()

        fun letGo(file: File) {
            inHand.remove(file.name)
        }

        fun recordedAt(file: File): Long =
            file.nameWithoutExtension.removePrefix("rec-").toLongOrNull() ?: file.lastModified()

        /**
         * Recordings on disk that neither the queue nor a recorder of this process knows: the app died while it
         * recorded, or the queue could not be read.
         */
        fun lost(dir: File, queue: List<QueueItem>): List<QueueItem> {
            val queued = queue.map { File(it.file).name }.toSet()
            val files = dir.listFiles { file -> file.name.startsWith("rec-") && file.extension == "wav" }.orEmpty()
            return files.filter { it.name !in queued && it.name !in inHand }.sortedBy { it.name }.mapNotNull { file ->
                runCatching { WavFormat.finish(file).queueItem(QueueItem.RECOVERED, recordedAt(file)) }.getOrNull()
            }
        }
    }
}
