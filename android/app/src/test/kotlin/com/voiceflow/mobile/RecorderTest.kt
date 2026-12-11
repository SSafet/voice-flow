package com.voiceflow.mobile

import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue

class RecorderTest {
    private class FakeMicrophone : Microphone {
        private val sound = LinkedBlockingQueue<() -> ByteArray?>()
        @Volatile private var open = true

        fun hear(seconds: Double, amplitude: Int = 8_000) {
            val samples = SyntheticSpeech.tone((seconds * WavFormat.SAMPLE_RATE).toInt()) { amplitude }
            SyntheticSpeech.pcm(samples).asList().chunked(1_280).forEach { chunk -> sound.add { chunk.toByteArray() } }
        }

        fun die() = sound.add { null }
        fun failWith(error: Exception) = sound.add { throw error }

        override fun start() {}
        override fun read(into: ByteArray): Int {
            while (open) {
                val next = sound.poll(5, java.util.concurrent.TimeUnit.MILLISECONDS) ?: continue
                val chunk = next() ?: return -6
                chunk.copyInto(into)
                return chunk.size
            }
            return 0
        }
        override fun stop() { open = false }
        override fun release() {}
    }

    private val dir: File = Files.createTempDirectory("vf-takes-").toFile()
    private val microphone = FakeMicrophone()
    private val recorder = Recorder { microphone }

    @After
    fun cleanUp() {
        recorder.cancel()
        dir.deleteRecursively()
    }

    private fun start(): File {
        recorder.start(dir, SpokenPieces("http://127.0.0.1:1") { null })
        return recorder.currentFile!!
    }

    private fun waitFor(what: String, done: () -> Boolean) {
        val end = System.nanoTime() + 5_000_000_000
        while (!done()) {
            assertTrue("waited 5 s for $what", System.nanoTime() < end)
            Thread.sleep(2)
        }
    }

    private fun bytes(seconds: Double) = WavFormat.HEADER_BYTES + (seconds * 32_000).toLong()

    /** What is on disk when the app dies while it records: sound behind an empty header. */
    private fun cutOff(name: String, seconds: Double, amplitude: Int = 8_000): File {
        val sound = SyntheticSpeech.pcm(SyntheticSpeech.tone((seconds * WavFormat.SAMPLE_RATE).toInt()) { amplitude })
        return File(dir, name).apply { writeBytes(ByteArray(WavFormat.HEADER_BYTES) + sound) }
    }

    @Test
    fun aRecordingCutOffByADeadAppIsQueuedWithAWorkingFile() {
        val file = cutOff("rec-1700000000000.wav", 3.0)
        val sound = file.readBytes().drop(WavFormat.HEADER_BYTES)

        val item = Recorder.lost(dir, emptyList()).single()

        assertEquals(QueueItem(file.name, file.absolutePath, QueueItem.RECOVERED, 1_700_000_000_000, durationMs = 3_000), item)
        assertArrayEquals(WavFormat.header(96_000), file.readBytes().copyOf(WavFormat.HEADER_BYTES))
        assertEquals(sound, file.readBytes().drop(WavFormat.HEADER_BYTES))
    }

    @Test
    fun everyQueuedRecordingComesBackWhenTheQueueIsUnreadable() {
        val files = (1..3).map { n ->
            val sound = cutOff("rec-$n.wav", 1.0)
            WavFormat.repairHeader(sound)
            sound
        }
        assertEquals(files.map { it.name }, Recorder.lost(dir, emptyList()).map { it.id })
        assertEquals(emptyList<QueueItem>(), Recorder.lost(dir, files.map { QueueItem(it.name, it.path, "pasted", 1) }))
    }

    @Test
    fun aRecoveredSilenceWaitsInHistoryAndAnEmptyFileIsCleanedUp() {
        cutOff("rec-1.wav", 2.0, amplitude = 0)
        val empty = File(dir, "rec-2.wav").apply { writeBytes(ByteArray(WavFormat.HEADER_BYTES)) }
        val item = Recorder.lost(dir, emptyList()).single()
        assertEquals("rec-1.wav", item.id)
        assertEquals(QueueStatus.FAILED, item.status)
        assertFalse(empty.exists())
    }

    @Test
    fun aRecordingBeingMadeIsNeverPickedUpUntilItIsQueued() {
        val file = start()
        microphone.hear(1.0)
        waitFor("the sound on disk") { file.length() == bytes(1.0) }
        assertEquals(emptyList<QueueItem>(), Recorder.lost(dir, emptyList()))

        recorder.stop()
        assertEquals("the surface has not queued it yet", emptyList<QueueItem>(), Recorder.lost(dir, emptyList()))

        Recorder.letGo(file)
        assertEquals(file.name, Recorder.lost(dir, emptyList()).single().id)
    }

    @Test
    fun theSoundIsOnDiskWhileItIsStillBeingRecorded() {
        val file = start()
        microphone.hear(0.08)
        waitFor("80 ms of sound on disk") { file.length() == bytes(0.08) }
        assertTrue(recorder.isRecording)
    }

    @Test
    fun aHeaderThatCannotBeWrittenDoesNotCostTheRecording() {
        val file = start()
        microphone.hear(1.0)
        waitFor("the sound on disk") { file.length() == bytes(1.0) }
        assertTrue(file.setReadOnly())

        val result = recorder.stop() as RecordingResult.Speech
        assertEquals(1_000, result.durationMs)
        assertEquals(bytes(1.0), file.length())

        file.setWritable(true)
        WavFormat.repairHeader(file)
        assertArrayEquals(WavFormat.header(32_000), file.readBytes().copyOf(WavFormat.HEADER_BYTES))
        Recorder.letGo(file)
    }

    private fun assertBreaksWith(reason: String, breakIt: () -> Unit) {
        val told = CopyOnWriteArrayList<Pair<File, String>>()
        recorder.onBroken = { file, why -> told.add(file to why) }
        val file = start()
        microphone.hear(1.0)
        breakIt()
        waitFor("the surface to hear about it") { told.isNotEmpty() }
        assertEquals(listOf(file to reason), told)

        assertTrue("the take stays open for the surface to end", recorder.isRecording)
        assertEquals(1_000, (recorder.stop() as RecordingResult.Speech).durationMs)
        assertTrue(file.exists())
        Recorder.letGo(file)
    }

    @Test
    fun aMicrophoneThatStopsIsReportedAndWhatItHeardIsKept() =
        assertBreaksWith("The microphone stopped") { microphone.die() }

    @Test
    fun aFullDiskIsReportedAndWhatWasWrittenIsKept() =
        assertBreaksWith("The phone could not save more audio") { microphone.failWith(IOException("No space left on device")) }

    @Test
    fun onlyACancelOrATooShortTakeDeletesTheFile() {
        val tooShort = start()
        microphone.hear(0.1)
        waitFor("the sound on disk") { tooShort.length() == bytes(0.1) }
        assertEquals(RecordingResult.TooShort, recorder.stop())
        assertFalse(tooShort.exists())

        val other = FakeMicrophone()
        val second = Recorder { other }
        second.start(dir, SpokenPieces("http://127.0.0.1:1") { null })
        other.hear(1.0)
        val cancelled = second.currentFile!!
        second.cancel()
        assertFalse(cancelled.exists())
    }

    @Test
    fun aSecondStartNeverReplacesARunningTake() {
        val file = start()
        microphone.hear(1.0)
        assertThrows(IllegalStateException::class.java) { start() }
        waitFor("the sound on disk") { file.length() == bytes(1.0) }
        assertEquals(file, recorder.currentFile)
    }
}
