package com.voiceflow.mobile

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.sin

internal object SyntheticSpeech {
    const val RATE = WavFormat.SAMPLE_RATE
    const val PAUSE_SAMPLES = 6_400
    val pauseStarts = (1..8).map { it * 12 * RATE }

    fun tone(samples: Int, amplitudeAt: (Int) -> Int): ShortArray =
        ShortArray(samples) { i -> (amplitudeAt(i) * sin(2 * PI * 220 * i / RATE)).toInt().toShort() }

    fun pausedSpeech(amplitudeOfSegment: (Int) -> Int = { 8_000 }): ShortArray =
        tone(100 * RATE) { i ->
            if (pauseStarts.any { i >= it && i < it + PAUSE_SAMPLES }) 0
            else amplitudeOfSegment(pauseStarts.count { it <= i })
        }

    fun pcm(samples: ShortArray): ByteArray {
        val buffer = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        buffer.asShortBuffer().put(samples)
        return buffer.array()
    }

    fun wav(samples: ShortArray): ByteArray = pcm(samples).let { WavFormat.header(it.size.toLong()) + it }
}

class SpeechPiecesTest {
    private fun assertCoversInOrder(ranges: List<IntRange>, total: Int) {
        assertEquals("first piece starts at the first sample", 0, ranges.first().first)
        ranges.zipWithNext().forEach { (a, b) -> assertEquals("pieces are contiguous", a.last + 1, b.first) }
        assertEquals("last piece ends at the last sample", total - 1, ranges.last().last)
    }

    private fun assertPieceLengths(ranges: List<IntRange>) {
        ranges.forEach { assertTrue("no piece is longer than 25 s", it.count() <= SpeechPieces.LONGEST) }
        ranges.dropLast(1).forEach { assertTrue("only the last piece is shorter than 10 s", it.count() >= SpeechPieces.SHORTEST) }
    }

    @Test
    fun cutsLandInsidePausesAndCoverEverySampleOnce() {
        val samples = SyntheticSpeech.pausedSpeech()
        val ranges = SpeechPieces.ranges(samples)

        assertCoversInOrder(ranges, samples.size)
        assertPieceLengths(ranges)
        assertEquals(SyntheticSpeech.pauseStarts.size + 1, ranges.size)
        ranges.drop(1).map { it.first }.forEachIndexed { index, cut ->
            val pause = SyntheticSpeech.pauseStarts[index]
            assertTrue("cut $cut lies inside the pause at $pause", cut > pause && cut < pause + SyntheticSpeech.PAUSE_SAMPLES)
        }
    }

    @Test
    fun speechWithoutPausesIsCutAtItsQuietestPointBefore25Seconds() {
        val total = 100 * SyntheticSpeech.RATE
        val fading = SyntheticSpeech.tone(total) { i -> 30_000 - (10_000L * i / total).toInt() }
        val fadingRanges = SpeechPieces.ranges(fading)
        assertCoversInOrder(fadingRanges, total)
        assertEquals(listOf(397_600, 397_600, 397_600, 397_600, 9_600), fadingRanges.map { it.count() })

        val steady = SyntheticSpeech.tone(total) { 8_000 }
        val steadyRanges = SpeechPieces.ranges(steady)
        assertCoversInOrder(steadyRanges, total)
        assertPieceLengths(steadyRanges)
    }

    @Test
    fun recordingShorterThanTenSecondsIsOnePiece() {
        val samples = SyntheticSpeech.tone(5 * SyntheticSpeech.RATE) { 8_000 }
        assertEquals(listOf(0 until samples.size), SpeechPieces.ranges(samples))
    }

    @Test
    fun silentAndEmptyRecordingsAreHandled() {
        val silent = ShortArray(100 * SyntheticSpeech.RATE)
        val ranges = SpeechPieces.ranges(silent)
        assertCoversInOrder(ranges, silent.size)
        assertPieceLengths(ranges)

        assertEquals(emptyList<IntRange>(), SpeechPieces.ranges(ShortArray(0)))
    }
}
