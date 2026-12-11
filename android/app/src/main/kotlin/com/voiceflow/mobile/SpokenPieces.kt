package com.voiceflow.mobile

import java.io.IOException
import java.util.concurrent.CancellationException
import java.util.concurrent.ExecutionException
import java.util.concurrent.FutureTask
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.math.abs

/**
 * Sends a recording to OpenRouter piece by piece while it is spoken, and keeps each answer until the words are
 * delivered. The file stays the source: a piece without an answer is sent from there.
 */
class SpokenPieces(
    private val openRouterBaseUrl: String,
    private val retryDelayMs: Long = Transcriber.RETRY_DELAY_MS,
    private val deadlineMs: (audioMs: Long) -> Long = Transcriber::pieceDeadlineMs,
    settings: () -> DictationConfig?,
) {
    private val config by lazy {
        runCatching(settings).getOrNull()?.takeIf { it.provider == DictationProvider.OPENROUTER }
    }
    private val cutter = ThreadPoolExecutor(
        1, 1, 0L, TimeUnit.MILLISECONDS, LinkedBlockingQueue(),
        { task -> Thread(task, "cut-pieces").apply { isDaemon = true } },
        ThreadPoolExecutor.DiscardPolicy(),
    )
    private val sending = Sending()
    private val cuts = mutableListOf<IntRange>()
    private val answers = HashMap<Int, FutureTask<String>>()

    private var uncut = ShortArray(SpeechPieces.LONGEST)
    private var uncutCount = 0
    private var uncutFrom = 0
    private var checkedCount = 0
    private var loudness = 0L

    /** Called on the thread that reads the microphone, so it only hands the samples over. */
    fun append(pcm: ByteArray, length: Int) {
        val chunk = pcm.copyOf(length)
        cutter.execute {
            try {
                hear(chunk)
            } catch (_: Throwable) {
                cutter.shutdownNow()
            }
        }
    }

    private fun hear(chunk: ByteArray) {
        val config = config ?: return
        val count = chunk.size / 2
        if (uncutCount + count > uncut.size) uncut = uncut.copyOf(uncutCount + count + SpeechPieces.LONGEST)
        for (i in 0 until count) {
            val sample = ((chunk[i * 2].toInt() and 0xFF) or (chunk[i * 2 + 1].toInt() shl 8)).toShort()
            uncut[uncutCount + i] = sample
            loudness += abs(sample.toInt())
        }
        uncutCount += count
        if (uncutCount - checkedCount < CHECK_EVERY) return
        val quiet = SpeechPieces.quietLevel((loudness / (uncutFrom + uncutCount)).toInt())
        while (true) {
            val cut = SpeechPieces.cut(uncut, 0, quiet, uncutCount) ?: break
            send(uncutFrom until uncutFrom + cut, SpeechPieces.wav(uncut, cut), config)
            uncut.copyInto(uncut, 0, cut, uncutCount)
            uncutCount -= cut
            uncutFrom += cut
        }
        checkedCount = uncutCount
    }

    private fun send(range: IntRange, wav: ByteArray, config: DictationConfig) {
        val piece = AudioPiece(range.first, "wav", WavFormat.durationMs(range.count() * 2L)) { wav }
        val request = FutureTask {
            Transcriber.sendPiece(piece, config, openRouterBaseUrl, retryDelayMs, deadlineMs, sending)
        }
        synchronized(answers) {
            if (sending.stopped) return
            cuts.add(range)
            answers[range.first] = request
        }
        thread(isDaemon = true, name = "transcribe-piece") { request.run() }
    }

    fun fits(other: DictationConfig): Boolean = config?.let {
        it.provider == other.provider && it.model == other.model && it.apiKey == other.apiKey
    } ?: false

    /**
     * The pieces cut while speaking, in order. Those that failed so far lose their answer, so that they are sent
     * again. A refusal while speaking is thrown instead, because another try would be refused too.
     */
    fun finish(): List<IntRange> {
        val firstTry = !cutter.isShutdown
        cutter.shutdown()
        cutter.awaitTermination(Long.MAX_VALUE, TimeUnit.NANOSECONDS)
        uncut = ShortArray(0)
        synchronized(answers) {
            val failures = answers.filterValues { it.isDone }.mapNotNull { (start, request) ->
                runCatching { request.get() }.exceptionOrNull()?.let { start to it }
            }
            failures.forEach { (start, _) -> answers.remove(start) }
            val refusal = failures.firstNotNullOfOrNull { (_, failure) -> (failure.cause as? Net.HttpError)?.takeIf { it.isRefusal } }
            if (firstTry && refusal != null) throw refusal
            return cuts.toList()
        }
    }

    /**
     * The text of a piece: kept, still on its way, or asked for now with `send`. One that was on its way when the
     * connection broke, such as when the phone left the Wi-Fi, is sent once more too.
     */
    fun answer(start: Int, send: () -> String): String {
        val early = synchronized(answers) { answers[start] }
        if (early != null) {
            try {
                return textOf(early)
            } catch (_: IOException) {
                synchronized(answers) { answers.remove(start, early) }
            }
        }
        return textOf(synchronized(answers) { answers.getOrPut(start) { FutureTask(send) } })
    }

    private fun textOf(request: FutureTask<String>): String {
        request.run()
        return try {
            request.get()
        } catch (e: ExecutionException) {
            throw e.cause ?: e
        } catch (_: CancellationException) {
            throw SendingStopped()
        }
    }

    /** Ends every request at once. Answers that already arrived stay. */
    fun stop() {
        cutter.shutdownNow()
        sending.stop()
        synchronized(answers) { answers.values.forEach { it.cancel(true) } }
    }

    private companion object {
        const val CHECK_EVERY = SpeechPieces.BLOCK * 5
    }
}
