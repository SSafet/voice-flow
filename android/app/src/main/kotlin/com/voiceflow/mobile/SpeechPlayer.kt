package com.voiceflow.mobile

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaPlayer
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.util.concurrent.ExecutorService
import java.util.concurrent.atomic.AtomicInteger

object OpenRouterTts {
    const val DEFAULT_BASE_URL = "https://openrouter.ai/api/v1"
    const val DEFAULT_MODEL = "google/gemini-3.8-flash-tts"
    const val DEFAULT_VOICE = "Kore"
    const val SAMPLE_RATE = 24_000

    val models = listOf(
        "google/gemini-3.8-flash-tts",
        "google/gemini-3.8-flash-lite-tts",
    )

    val voices = listOf(
        "Kore", "Zephyr", "Puck", "Charon", "Fenrir", "Leda", "Orus", "Aoede",
        "Iapetus", "Algieba", "Despina", "Erinome", "Schedar", "Gacrux", "Sulafat",
    )

    fun requestBody(
        text: String,
        model: String = DEFAULT_MODEL,
        voice: String = DEFAULT_VOICE,
        instructions: String = "",
    ): JSONObject {
        val body = JSONObject()
            .put("model", model.ifBlank { DEFAULT_MODEL })
            .put("input", text)
            .put("voice", voice.ifBlank { DEFAULT_VOICE })
            .put("response_format", "pcm")
            .put("stream_format", "audio")
        if (instructions.isNotBlank()) body.put("instructions", instructions)
        return body
    }

    fun frameEvenPcm(carry: ByteArray, chunk: ByteArray, length: Int): Pair<ByteArray, ByteArray> {
        val total = carry.size + length
        val whole = total - (total % 2)
        if (whole == 0) {
            val nextCarry = ByteArray(total)
            System.arraycopy(carry, 0, nextCarry, 0, carry.size)
            System.arraycopy(chunk, 0, nextCarry, carry.size, length)
            return Pair(ByteArray(0), nextCarry)
        }
        val playable = ByteArray(whole)
        val fromCarry = minOf(carry.size, whole)
        if (fromCarry > 0) System.arraycopy(carry, 0, playable, 0, fromCarry)
        val fromChunk = whole - fromCarry
        if (fromChunk > 0) System.arraycopy(chunk, 0, playable, fromCarry, fromChunk)
        val remainder = total - whole
        val nextCarry = if (remainder > 0) {
            ByteArray(remainder).also { dst ->
                System.arraycopy(chunk, fromChunk, dst, 0, remainder)
            }
        } else {
            ByteArray(0)
        }
        return Pair(playable, nextCarry)
    }

    fun streamPcm(
        text: String,
        apiKey: String,
        model: String = DEFAULT_MODEL,
        voice: String = DEFAULT_VOICE,
        instructions: String = "",
        baseUrl: String = DEFAULT_BASE_URL,
        isCancelled: () -> Boolean = { false },
        onConnection: (HttpURLConnection) -> Unit = {},
        onPcm: (ByteArray) -> Unit,
    ) {
        val url = baseUrl.trimEnd('/') + "/audio/speech"
        val body = requestBody(text, model, voice, instructions)
        Net.postJsonForAudioStream(
            url = url,
            body = body,
            headers = mapOf("Authorization" to "Bearer ${apiKey.trim()}"),
            timeoutMs = 30_000,
            onConnection = onConnection,
        ) { stream ->
            val buf = ByteArray(4_096)
            var carry = ByteArray(0)
            while (!isCancelled()) {
                val read = stream.read(buf)
                if (read <= 0) break
                val (playable, nextCarry) = frameEvenPcm(carry, buf, read)
                carry = nextCarry
                if (playable.isNotEmpty() && !isCancelled()) {
                    onPcm(playable)
                }
            }
        }
    }
}

class SpeechPlayer(private val executor: ExecutorService) {
    private val generation = AtomicInteger(0)
    @Volatile private var activeTrack: AudioTrack? = null
    @Volatile private var activeConn: HttpURLConnection? = null
    @Volatile var activeId: String? = null
        private set

    fun toggle(
        id: String,
        text: String,
        apiKey: String,
        model: String,
        voice: String,
        onStateChanged: () -> Unit,
        onError: (String) -> Unit,
    ) {
        if (activeId == id) {
            stop()
            onStateChanged()
            return
        }
        stop()
        val gen = generation.incrementAndGet()
        activeId = id
        onStateChanged()
        if (executor.isShutdown) {
            activeId = null
            onStateChanged()
            return
        }
        runCatching {
            executor.execute {
            var track: AudioTrack? = null
            try {
                val minBuf = AudioTrack.getMinBufferSize(
                    OpenRouterTts.SAMPLE_RATE,
                    AudioFormat.CHANNEL_OUT_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                )
                val bufBytes = maxOf(minBuf * 2, 9_600)
                track = AudioTrack.Builder()
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build(),
                    )
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setSampleRate(OpenRouterTts.SAMPLE_RATE)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                            .build(),
                    )
                    .setBufferSizeInBytes(bufBytes)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .build()
                if (generation.get() != gen) {
                    runCatching { track.release() }
                    return@execute
                }
                activeTrack = track
                track.play()
                var totalFramesWritten = 0L
                OpenRouterTts.streamPcm(
                    text = text,
                    apiKey = apiKey,
                    model = model,
                    voice = voice,
                    isCancelled = { generation.get() != gen },
                    onConnection = { conn ->
                        activeConn = conn
                        if (generation.get() != gen) runCatching { conn.disconnect() }
                    },
                    onPcm = { pcm ->
                        if (generation.get() == gen) {
                            val written = track.write(pcm, 0, pcm.size)
                            if (written > 0) totalFramesWritten += written / 2L
                        }
                    },
                )
                if (generation.get() == gen) {
                    runCatching { track.stop() }
                    val drainDeadline = System.currentTimeMillis() + 1_500L
                    while (generation.get() == gen && System.currentTimeMillis() < drainDeadline) {
                        val played = track.playbackHeadPosition.toLong() and 0xFFFFFFFFL
                        if (played >= totalFramesWritten) break
                        try {
                            Thread.sleep(25)
                        } catch (_: InterruptedException) {
                            break
                        }
                    }
                }
            } catch (e: Net.HttpError) {
                if (generation.get() == gen) {
                    val msg = when (e.code) {
                        401, 403 -> "OpenRouter rejected the API key"
                        402 -> "OpenRouter account is out of credits"
                        429 -> "OpenRouter rate limited read-aloud"
                        else -> "Read-aloud failed (HTTP ${e.code})"
                    }
                    onError(msg)
                }
            } catch (_: Exception) {
                if (generation.get() == gen) {
                    onError("Read-aloud could not connect")
                }
            } finally {
                activeConn = null
                val current = track
                if (activeTrack === current) activeTrack = null
                runCatching { current?.stop() }
                runCatching { current?.release() }
                if (generation.get() == gen) {
                    activeId = null
                    onStateChanged()
                }
            }
        }
        }.onFailure {
            if (generation.get() == gen) {
                activeId = null
                onStateChanged()
            }
        }
    }

    fun stop() {
        generation.incrementAndGet()
        activeId = null
        val conn = activeConn
        activeConn = null
        runCatching { conn?.disconnect() }
        val track = activeTrack
        activeTrack = null
        runCatching { track?.pause() }
        runCatching { track?.flush() }
        runCatching { track?.stop() }
    }
}

class LocalAudioPlayer {
    private var player: MediaPlayer? = null
    var activeId: String? = null
        private set

    fun toggle(id: String, file: File, onStateChanged: () -> Unit, onError: (String) -> Unit) {
        if (activeId == id) {
            stop()
            onStateChanged()
            return
        }
        stop()
        if (!file.exists()) {
            onError("Audio file missing")
            onStateChanged()
            return
        }
        try {
            val mp = MediaPlayer().apply {
                setDataSource(file.absolutePath)
                setOnCompletionListener {
                    stop()
                    onStateChanged()
                }
                setOnErrorListener { _, _, _ ->
                    stop()
                    onError("Could not play recording")
                    onStateChanged()
                    true
                }
                prepare()
                start()
            }
            player = mp
            activeId = id
            onStateChanged()
        } catch (_: Exception) {
            stop()
            onError("Could not play recording")
            onStateChanged()
        }
    }

    fun stop() {
        activeId = null
        val mp = player
        player = null
        runCatching { mp?.stop() }
        runCatching { mp?.release() }
    }
}
