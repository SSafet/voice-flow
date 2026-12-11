package com.voiceflow.mobile

import java.io.ByteArrayOutputStream
import kotlin.math.abs

data class SpeechLine(val text: String, val settings: SpeechSettings)

sealed class SpeechEvent {
    class Audio(val pcm: ByteArray) : SpeechEvent()
    data object Finished : SpeechEvent()
    data class Failed(val message: String) : SpeechEvent()
}

/** Turns one sentence into 16-bit 24 kHz mono PCM. The returned function cancels it. */
fun interface SpeechSource {
    fun speak(line: SpeechLine, onEvent: (SpeechEvent) -> Unit): () -> Unit
}

/**
 * Plays a growing tape. Positions are frames from the start of the tape. Each event carries the take of the last
 * `begin` or `seek`, so the player can drop what was reported before it.
 */
interface SpeechOutput {
    fun begin(
        take: Int,
        speed: Float,
        onProgress: (take: Int, frame: Long, sounding: Boolean) -> Unit,
        onDrained: (take: Int) -> Unit,
    )
    fun append(pcm: ByteArray)
    /** No more audio comes: play what is left, then report that it drained. */
    fun complete()
    fun seek(take: Int, frame: Long)
    fun setPaused(paused: Boolean)
    fun setSpeed(speed: Float)
    fun end()
}

data class Reading(
    val id: String,
    val title: String,
    val paragraphs: List<List<String>>,
    val sentence: Int?,
    val playback: WaveDotsMode,
    val speed: Float,
)

/**
 * Reads a text sentence by sentence (`TTSController` in swift/TTS.swift). Up to `PARALLEL` sentences generate at
 * once, so the next ones are ready while one plays. Each sentence joins the tape in order, and its tape position
 * moves the highlight. Every call and event comes on one thread, which `post` reaches.
 */
class ReadAloudPlayer(
    private val source: SpeechSource,
    private val output: SpeechOutput,
    private val post: (() -> Unit) -> Unit,
    private val onChange: (Reading?) -> Unit,
    private val onFailure: (String) -> Unit,
) {
    private class Fetch(val chunk: Int) {
        val waiting = ByteArrayOutputStream()
        var playing = false
        var done = false
        var failure: String? = null
        var cancel: () -> Unit = {}
    }

    private class Run(
        val id: String,
        val title: String,
        val paragraphs: List<List<String>>,
        val settings: SpeechSettings,
    ) {
        val sentences = paragraphs.flatten()
        var speed = settings.speed
        /** Changes with every jump, so that late progress is dropped. */
        var take = 0
        /** Changes when the tape starts over, so that late audio is dropped. */
        var round = 0
        var next = 0
        val fetches = ArrayDeque<Fetch>()
        val starts = mutableListOf<Pair<Int, Long>>()
        val levels = ArrayList<Float>()
        var loudness = 0L
        var measured = 0
        var frames = 0L
        var frame = 0L
        var paused = false
        var sounding = false
        var completed = false
        var failure: String? = null
        val fetchedAll get() = fetches.isEmpty() && (failure != null || next >= sentences.size)
        val sentence get() = starts.lastOrNull { it.second <= frame }?.first ?: next.coerceAtMost(sentences.size - 1)
    }

    private var run: Run? = null
    private var published: Reading? = null

    val readingId: String? get() = run?.id

    val level: Float
        get() {
            val run = run ?: return 0f
            if (!run.sounding || run.levels.isEmpty()) return 0f
            return run.levels[(run.frame / LEVEL_FRAMES).toInt().coerceIn(0, run.levels.size - 1)]
        }

    /** False when the text has nothing to say. */
    fun start(id: String, title: String, paragraphs: List<List<String>>, settings: SpeechSettings): Boolean {
        stop()
        if (paragraphs.none { paragraph -> paragraph.any(SpeechText::isSpeakable) }) return false
        val next = Run(id, title, paragraphs, settings)
        run = next
        startTake(next, 0)
        publish()
        return true
    }

    fun togglePause() {
        val run = run ?: return
        run.paused = !run.paused
        if (run.paused) run.sounding = false
        output.setPaused(run.paused)
        pump(run)
        publish()
    }

    fun skipTo(sentence: Int) {
        val run = run ?: return
        if (sentence !in run.sentences.indices) return
        run.paused = false
        val start = run.starts.firstOrNull { it.first == sentence }
        if (start == null) {
            startTake(run, sentence)
        } else {
            run.frame = start.second
            run.take += 1
            output.seek(run.take, start.second)
            output.setPaused(false)
        }
        publish()
    }

    fun setSpeed(speed: Float) {
        val run = run ?: return
        run.speed = speed
        output.setSpeed(speed)
        publish()
    }

    fun stop() = end(null)

    private fun startTake(run: Run, sentence: Int) {
        cancelFetches(run)
        run.take += 1
        run.round += 1
        run.next = sentence
        run.starts.clear()
        run.levels.clear()
        run.loudness = 0
        run.measured = 0
        run.frames = 0
        run.frame = 0
        run.sounding = false
        run.completed = false
        run.failure = null
        fun current(take: Int, then: () -> Unit) = post { if (this.run === run && run.take == take) then() }
        output.begin(
            take = run.take,
            speed = run.speed,
            onProgress = { take, frame, sounding -> current(take) { advance(run, frame, sounding) } },
            onDrained = { take -> current(take) { end(run.failure) } },
        )
        pump(run)
    }

    private fun cancelFetches(run: Run) {
        run.fetches.forEach { it.cancel() }
        run.fetches.clear()
    }

    private fun pump(run: Run) {
        while (true) {
            joinTape(run)
            if (run.failure != null || run.next >= run.sentences.size) break
            if (run.fetches.size >= PARALLEL || run.frames - run.frame >= LOOKAHEAD_FRAMES) break
            request(run, run.next++)
        }
        if (run.fetchedAll && !run.completed) {
            run.completed = true
            if (run.frames == 0L) end(run.failure ?: "$SERVICE sent no sound: try again") else output.complete()
        }
    }

    /** Moves the sentences that are ready onto the tape, in order. */
    private fun joinTape(run: Run) {
        while (true) {
            val head = run.fetches.firstOrNull() ?: return
            if (!head.playing) {
                head.playing = true
                run.starts.add(head.chunk to run.frames)
                if (head.waiting.size() > 0) play(run, head.waiting.toByteArray())
                head.waiting.reset()
            }
            head.failure?.let {
                run.failure = it
                cancelFetches(run)
                return
            }
            if (!head.done) return
            run.fetches.removeFirst()
        }
    }

    private fun request(run: Run, chunk: Int) {
        val fetch = Fetch(chunk)
        run.fetches.add(fetch)
        val text = run.sentences[chunk]
        if (!SpeechText.isSpeakable(text)) {
            fetch.done = true
            return
        }
        val round = run.round
        fetch.cancel = source.speak(SpeechLine(text, run.settings)) { event ->
            post { if (this.run === run && run.round == round) receive(run, fetch, event) }
        }
    }

    private fun receive(run: Run, fetch: Fetch, event: SpeechEvent) {
        when (event) {
            is SpeechEvent.Audio -> if (fetch.playing) play(run, event.pcm) else fetch.waiting.write(event.pcm)
            SpeechEvent.Finished -> {
                fetch.done = true
                pump(run)
            }
            is SpeechEvent.Failed -> {
                fetch.failure = event.message
                pump(run)
            }
        }
        publish()
    }

    private fun play(run: Run, pcm: ByteArray) {
        run.frames += pcm.size / 2
        for (i in 0 until pcm.size - 1 step 2) {
            run.loudness += abs(((pcm[i].toInt() and 0xFF) or (pcm[i + 1].toInt() shl 8)).toShort().toInt())
            run.measured += 1
            if (run.measured == LEVEL_FRAMES) {
                run.levels.add(VoiceLevel.fromSpeech(run.loudness / LEVEL_FRAMES / 16_384f))
                run.loudness = 0
                run.measured = 0
            }
        }
        output.append(pcm)
    }

    private fun advance(run: Run, frame: Long, sounding: Boolean) {
        if (run.paused) return
        run.frame = frame
        run.sounding = sounding
        pump(run)
        publish()
    }

    private fun end(failure: String?) {
        val ended = run ?: return
        run = null
        cancelFetches(ended)
        output.end()
        publish()
        failure?.let(onFailure)
    }

    private fun publish() {
        val next = run?.let {
            Reading(
                it.id, it.title, it.paragraphs, it.sentence,
                when {
                    it.paused -> WaveDotsMode.PAUSED
                    it.sounding -> WaveDotsMode.SPEAKING
                    else -> WaveDotsMode.THINKING
                },
                it.speed,
            )
        }
        if (next == published) return
        published = next
        onChange(next)
    }

    companion object {
        const val PARALLEL = 3
        const val SERVICE = "OpenRouter"
        private const val LOOKAHEAD_FRAMES = 30L * OpenRouterTts.SAMPLE_RATE
        private const val LEVEL_FRAMES = 1_200
    }
}
