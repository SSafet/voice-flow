package com.voiceflow.mobile

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs

object SpeechPieces {
    const val BLOCK = WavFormat.SAMPLE_RATE / 10
    const val PAUSE_BLOCKS = 3
    const val SHORTEST = 10 * WavFormat.SAMPLE_RATE
    const val LONGEST = 25 * WavFormat.SAMPLE_RATE

    fun quietLevel(meanLoudness: Int): Int = maxOf(16, meanLoudness / 4)

    fun ranges(samples: ShortArray, from: Int = 0): List<IntRange> {
        val quiet = quietLevel(meanLoudness(samples, 0, samples.size))
        val ranges = mutableListOf<IntRange>()
        var start = from
        while (true) {
            val next = cut(samples, start, quiet) ?: break
            ranges.add(start until next)
            start = next
        }
        if (samples.size > start) ranges.add(start until samples.size)
        return ranges
    }

    fun wav(samples: ShortArray, count: Int): ByteArray {
        val bytes = WavFormat.header(count * 2L).copyOf(WavFormat.HEADER_BYTES + count * 2)
        ByteBuffer.wrap(bytes, WavFormat.HEADER_BYTES, count * 2).order(ByteOrder.LITTLE_ENDIAN)
            .asShortBuffer().put(samples, 0, count)
        return bytes
    }

    fun cut(samples: ShortArray, start: Int, quiet: Int, count: Int = samples.size): Int? {
        if (count - start < SHORTEST) return null
        val end = minOf(count, start + LONGEST)
        val first = start + SHORTEST
        val blocks = maxOf(0, (end - first) / BLOCK)
        val loudness = IntArray(blocks) { meanLoudness(samples, first + it * BLOCK, BLOCK) }
        val windows = maxOf(0, blocks - PAUSE_BLOCKS + 1)
        fun centre(window: Int) = first + window * BLOCK + PAUSE_BLOCKS * BLOCK / 2
        fun sum(window: Int) = (window until window + PAUSE_BLOCKS).sumOf { loudness[it] }
        val pause = (0 until windows).firstOrNull { window ->
            (window until window + PAUSE_BLOCKS).all { loudness[it] <= quiet }
        }
        if (pause != null) return centre(pause)
        if (count < start + LONGEST) return null
        val quietest = (0 until windows).minByOrNull { sum(it) } ?: return end
        return centre(quietest)
    }

    private fun meanLoudness(samples: ShortArray, from: Int, length: Int): Int {
        if (length <= 0) return 0
        var total = 0L
        for (i in from until from + length) total += abs(samples[i].toInt())
        return (total / length).toInt()
    }
}
