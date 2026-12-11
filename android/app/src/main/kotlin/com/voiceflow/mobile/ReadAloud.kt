package com.voiceflow.mobile

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.PlaybackParams
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.io.IOException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Where OpenRouter lives. Only the QA build can point it at a fixture on this machine. */
object OpenRouterEndpoint {
    const val QA_PREF = "qa_openrouter_url"

    fun base(context: Context): String {
        if (!context.packageName.endsWith(".syncqa")) return Transcriber.DEFAULT_OPENROUTER_BASE_URL
        return context.getSharedPreferences("app", Context.MODE_PRIVATE).getString(QA_PREF, null)
            ?: Transcriber.DEFAULT_OPENROUTER_BASE_URL
    }
}

/** The app's one reading. It outlives a screen, so rotating the phone does not cut it off. */
object ReadAloud {
    private val main = Handler(Looper.getMainLooper())
    private var baseUrl = Transcriber.DEFAULT_OPENROUTER_BASE_URL
    private var apiKey = ""
    private val player = ReadAloudPlayer(
        source = OpenRouterSpeechSource({ baseUrl }, { apiKey }),
        output = AudioTrackOutput(),
        post = { main.post(it) },
        onChange = { now ->
            reading = now
            listeners.toList().forEach { it.readingChanged(now) }
        },
        onFailure = { listeners.lastOrNull()?.readingFailed(it) },
    )

    var reading: Reading? = null
        private set

    interface Listener {
        fun readingChanged(reading: Reading?)
        fun readingFailed(message: String)
    }

    /** Every screen follows the reading. Only the newest one reports a failure. */
    val listeners = LinkedHashSet<Listener>()

    val level: Float get() = player.level

    /** Starts reading, or stops when this text is already being read. Returns why it could not start. */
    fun toggle(context: Context, id: String, title: String, text: String): String? {
        if (player.readingId == id) {
            stop()
            return null
        }
        val key = Keys(context).load(Keys.AGENT)
        if (key.isNullOrBlank()) return "Add your OpenRouter key in Settings or sync with Mac"
        apiKey = key
        baseUrl = OpenRouterEndpoint.base(context)
        val settings = SpeechSettings.load(preferences(context))
        return if (player.start(id, title, SpeechText.paragraphs(text), settings)) null else "Nothing to read here"
    }

    fun togglePause() = player.togglePause()
    fun skipTo(sentence: Int) = player.skipTo(sentence)
    fun stop() = player.stop()

    /** The chip is a real setting: the next reading keeps it. */
    fun stepSpeed(context: Context, steps: Int) {
        val prefs = preferences(context)
        val speed = SpeechSettings.step(reading?.speed ?: SpeechSettings.load(prefs).speed, steps)
        prefs.edit().putFloat(SpeechSettings.SPEED, speed).apply()
        player.setSpeed(speed)
    }

    private fun preferences(context: Context) = context.getSharedPreferences("app", Context.MODE_PRIVATE)
}

class OpenRouterSpeechSource(
    private val baseUrl: () -> String,
    private val apiKey: () -> String,
) : SpeechSource {
    private val pool = Executors.newCachedThreadPool { Thread(it, "speech-line").apply { isDaemon = true } }

    override fun speak(line: SpeechLine, onEvent: (SpeechEvent) -> Unit): () -> Unit {
        val cancelled = AtomicBoolean(false)
        val connection = AtomicReference<HttpURLConnection?>()
        val url = baseUrl()
        val key = apiKey()
        pool.execute {
            var heard = false
            fun stream() = OpenRouterTts.streamPcm(
                text = line.text,
                apiKey = key,
                model = line.settings.model,
                voice = line.settings.voice,
                instructions = line.settings.instructions,
                baseUrl = url,
                isCancelled = cancelled::get,
                onConnection = {
                    connection.set(it)
                    if (cancelled.get()) throw SendingStopped()
                },
                onPcm = { heard = true; onEvent(SpeechEvent.Audio(it)) },
            )
            try {
                try {
                    stream()
                } catch (e: IOException) {
                    // A pooled connection that the server already closed fails before it answers: ask once more.
                    if (heard || cancelled.get() || e is SocketTimeoutException) throw e
                    stream()
                }
                if (!cancelled.get()) onEvent(SpeechEvent.Finished)
            } catch (e: Exception) {
                if (!cancelled.get()) onEvent(SpeechEvent.Failed(message(e, heard)))
            }
        }
        return {
            cancelled.set(true)
            connection.get()?.let { open -> pool.execute { runCatching { open.disconnect() } } }
        }
    }

    companion object {
        fun message(error: Exception, heard: Boolean): String = when {
            error is Net.HttpError -> when (error.code) {
                401, 403 -> "OpenRouter key rejected: check Settings"
                402 -> "OpenRouter credits used up: can't read aloud"
                429 -> "OpenRouter limit reached: try again shortly"
                else -> "OpenRouter error: ${error.message.orEmpty().take(90)}"
            }
            error is SocketTimeoutException -> "OpenRouter isn't answering: try again"
            heard -> "Connection lost: reading stopped"
            else -> "No internet: can't read aloud"
        }
    }
}

/** Feeds one `AudioTrack` from the tape on its own thread. Speed changes the pace and keeps the pitch. */
class AudioTrackOutput : SpeechOutput {
    private class Tape(
        val track: AudioTrack,
        val onProgress: (Int, Long, Boolean) -> Unit,
        val onDrained: (Int) -> Unit,
        var take: Int,
    ) {
        val chunks = ArrayList<ByteArray>()
        val starts = ArrayList<Long>()
        var frames = 0L
        /** The frame that the track's own position zero stands for. */
        var origin = 0L
        var next = 0L
        var padded = 0
        var complete = false
        var paused = false
        @Volatile var ended = false
    }

    private val lock = Object()
    private var tape: Tape? = null

    override fun begin(
        take: Int,
        speed: Float,
        onProgress: (take: Int, frame: Long, sounding: Boolean) -> Unit,
        onDrained: (take: Int) -> Unit,
    ) {
        end()
        val opened = Tape(openTrack(), onProgress, onDrained, take)
        synchronized(lock) { tape = opened }
        setSpeed(speed)
        opened.track.play()
        Thread({ feed(opened) }, "read-aloud").apply { isDaemon = true }.start()
    }

    private fun openTrack(): AudioTrack {
        val smallest = AudioTrack.getMinBufferSize(
            OpenRouterTts.SAMPLE_RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT,
        )
        val track = AudioTrack.Builder()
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
            // At 4x the track drains its buffer four times as fast.
            .setBufferSizeInBytes(maxOf(smallest * 5, 24_000))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        if (Build.VERSION.SDK_INT >= 31) runCatching { track.setStartThresholdInFrames(2_400) }
        return track
    }

    override fun append(pcm: ByteArray) = withTape {
        it.starts.add(it.frames)
        it.chunks.add(pcm)
        it.frames += pcm.size / 2
    }

    override fun complete() = withTape { it.complete = true }

    override fun seek(take: Int, frame: Long) = withTape {
        it.take = take
        it.track.pause()
        it.track.flush()
        it.origin = frame
        it.next = frame
        it.padded = 0
        if (!it.paused) it.track.play()
    }

    override fun setPaused(paused: Boolean) = withTape {
        it.paused = paused
        if (paused) it.track.pause() else it.track.play()
    }

    override fun setSpeed(speed: Float) = withTape {
        runCatching { it.track.playbackParams = PlaybackParams().allowDefaults().setPitch(1f).setSpeed(speed) }
    }

    override fun end() = withTape {
        it.ended = true
        tape = null
    }

    private fun withTape(change: (Tape) -> Unit) = synchronized(lock) {
        tape?.let {
            change(it)
            lock.notifyAll()
        }
        Unit
    }

    private fun feed(tape: Tape) {
        var last = -1L to false
        while (!tape.ended) {
            var report: () -> Unit = {}
            synchronized(lock) {
                if (!tape.ended) lock.wait(TICK_MS)
                if (!tape.ended && !tape.paused) {
                    write(tape)
                    val head = tape.track.playbackHeadPosition.toLong() and 0xFFFFFFFFL
                    val played = minOf(tape.frames, tape.origin + head)
                    val now = played to (played > tape.origin && played < tape.frames)
                    val take = tape.take
                    if (tape.complete && played >= tape.frames) {
                        report = { tape.onDrained(take) }
                    } else if (now != last) {
                        report = { tape.onProgress(take, now.first, now.second) }
                    }
                    last = now
                }
            }
            report()
        }
        runCatching { tape.track.pause() }
        runCatching { tape.track.flush() }
        runCatching { tape.track.release() }
    }

    private fun write(tape: Tape) {
        while (tape.next < tape.frames) {
            val index = tape.starts.binarySearch(tape.next).let { if (it >= 0) it else -it - 2 }
            val offset = ((tape.next - tape.starts[index]) * 2).toInt()
            val chunk = tape.chunks[index]
            val written = tape.track.write(chunk, offset, chunk.size - offset, AudioTrack.WRITE_NON_BLOCKING)
            if (written <= 0) return
            tape.next += written / 2
        }
        // A track keeps the last moments back until its buffer is full, so silence pushes them out.
        while (tape.complete && tape.padded < tape.track.bufferSizeInFrames) {
            val written = tape.track.write(SILENCE, 0, SILENCE.size, AudioTrack.WRITE_NON_BLOCKING)
            if (written <= 0) return
            tape.padded += written / 2
        }
    }

    private companion object {
        const val TICK_MS = 30L
        val SILENCE = ByteArray(2_400)
    }
}
