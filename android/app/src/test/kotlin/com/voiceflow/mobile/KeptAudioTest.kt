package com.voiceflow.mobile

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

class KeptAudioTest {
    @get:Rule val folder = TemporaryFolder()

    private object PlainDisk : Disk {
        override fun read(file: File) = file.readBytes()
        override fun write(file: File, bytes: ByteArray) = file.writeBytes(bytes)
    }

    private val now = System.currentTimeMillis()
    private val config = DictationConfig(DictationProvider.OPENROUTER, "openai/gpt-transcribe", "sk-or-key", emptyList())
    private var days = 30
    private lateinit var recordings: Recordings
    private lateinit var history: History

    @Before
    fun start() = openTheApp()

    /** What a new process sees: only what is on disk. */
    private fun openTheApp() {
        recordings = Recordings(folder.root, PlainDisk) { days }
        history = History(folder.root, PlainDisk, recordings)
        recordings.recover()
    }

    private fun daysAgo(days: Double) = now - (days * TimeUnit.DAYS.toMillis(1)).toLong()

    private fun wav(recordedAt: Long): File = File(recordings.audioDir, "rec-$recordedAt.wav").apply {
        writeBytes(WavFormat.header(32_000) + ByteArray(32_000) { 42 })
    }

    private fun record(recordedAt: Long = now, mode: String = "pasted"): String =
        recordings.keep(RecordingResult.Speech(wav(recordedAt), 1_000), mode)!!.id

    /** Sends what waits, the way the Record page does, and returns what was asked for. */
    private fun deliver(answer: (File) -> String = { "the words" }): List<String> {
        val asked = mutableListOf<String>()
        DictationProcessor.drain(
            recordings, QueueClaimer(), config, { true },
            transcribe = { file, _, _, _ -> asked += file.name; answer(file) },
            onEvent = { if (it is QueueEvent.Transcribed) history.add(row(it.text), listOf(File(it.item.file).name)) },
        )
        return asked
    }

    private fun row(text: String, id: String = text) = DictationEntry(id, "10:00:00", "2026-12-01", text, "pasted", false)
    private fun audioOf(id: String) = recordings.rows()[id]?.files.orEmpty().map { it.name }
    private fun wordless() = KeptAudio.of(history.rows(), recordings, null, emptySet()).wordless.map { it.file.name }
    private fun expire() = recordings.expire { id -> history.rows().any { it.id == id } }

    @Test
    fun theAudioStaysWithItsRowAfterTheWordsAreDelivered() {
        val sound = record().let { File(recordings.audioDir, it).readBytes() }
        deliver()

        val file = recordings.rows().getValue("the words").files.single()
        assertEquals(sound.toList(), file.readBytes().toList())
        assertEquals(emptyList<QueueItem>(), recordings.queue())
        assertEquals(emptyList<String>(), wordless())
    }

    @Test
    fun theNextStartDoesNotSendDeliveredAudioAgain() {
        record()
        deliver()
        openTheApp()
        assertEquals(emptyList<String>(), deliver { "twice" })
        assertEquals(listOf("the words"), history.rows().map { it.text })
    }

    @Test
    fun aStartWithAnUnreadableQueueDoesNotSendDeliveredAudioAgain() {
        record()
        deliver()
        File(folder.root, "queue.json").writeText("[{\"id\":")
        openTheApp()
        assertEquals(emptyList<String>(), deliver { "twice" })
        assertEquals(1, audioOf("the words").size)
    }

    @Test
    fun anAppThatDiedRightAfterSavingTheWordsOnlyPutsTheAudioAway() {
        val name = record()
        history.add(row("saved"), listOf(name))
        openTheApp()
        assertEquals(emptyList<String>(), deliver { "twice" })
        assertEquals(listOf("saved"), history.rows().map { it.text })
        assertEquals(listOf(name), audioOf("saved"))
        assertEquals(emptyList<QueueItem>(), recordings.queue())
    }

    @Test
    fun keptAudioIsDeletedAfterThirtyDaysAndNotBefore() {
        val old = record(daysAgo(30.1))
        val young = record(daysAgo(29.9))
        deliver { it.name }
        expire()
        assertEquals(emptyList<String>(), audioOf(old))
        assertEquals(listOf(young), audioOf(young))
        assertEquals("the words stay", setOf(old, young), history.rows().map { it.text }.toSet())

        expire()
        assertEquals(listOf(young), recordings.kept().map { it.file.name })
    }

    @Test
    fun whatWasNotDeliveredNeverExpires() {
        val failed = record(daysAgo(400.0))
        deliver { throw Net.HttpError(500, "no") }
        val waiting = record(daysAgo(399.0))
        days = 0
        expire()
        recordings.delete(recordings.kept().map { it.file.name })
        openTheApp()
        assertEquals(setOf(failed, waiting), recordings.queue().filter { File(it.file).exists() }.map { it.id }.toSet())
    }

    @Test
    fun aRecordingWithoutWordsIsKeptApartAndExpiresToo() {
        val name = record(daysAgo(3.0))
        val old = record(daysAgo(31.0))
        deliver { " " }
        assertEquals(emptyList<QueueItem>(), recordings.queue())
        assertEquals(listOf(name, old), wordless())
        assertEquals(emptyList<DictationEntry>(), history.rows())

        expire()
        openTheApp()
        assertEquals(listOf(name), wordless())
        assertEquals(emptyList<String>(), deliver())
    }

    @Test
    fun keepingNothingDeletesTheAudioWithDelivery() {
        days = 0
        record()
        deliver()
        assertEquals(listOf("the words"), history.rows().map { it.text })
        assertEquals(emptyList<KeptRecording>(), recordings.kept())
    }

    @Test
    fun sendingAgainAddsARowAndKeepsTheOldWords() {
        record()
        deliver { "teh wrods" }
        val files = recordings.rows().getValue("teh wrods").files
        val again = DictationProcessor.sendAgain(files, config, Sending()) { "the words" } as SentAgain.Words
        history.add(row(again.text), files.map { it.name }, sentAgain = true)

        assertEquals(listOf("the words", "teh wrods"), history.rows().map { it.text })
        assertEquals(listOf(true, false), listOf("the words", "teh wrods").map { recordings.rows().getValue(it).sentAgain })
        assertEquals(audioOf("teh wrods"), audioOf("the words"))

        history.delete("teh wrods")
        assertEquals("the other row still uses it", 1, audioOf("the words").size)
        history.delete("the words")
        assertEquals(emptyList<KeptRecording>(), recordings.kept())
    }

    @Test
    fun sendingAgainThatFailsChangesNothing() {
        record()
        deliver()
        val files = recordings.rows().getValue("the words").files
        fun problem(transcribe: (File) -> String) =
            (DictationProcessor.sendAgain(files, config, Sending(), transcribe) as SentAgain.Failed).reason
        assertEquals("No words heard", problem { " " })
        assertEquals("No connection. The recording is still here", problem { throw IOException("offline") })
        assertEquals(SendingStopped.MESSAGE, problem { throw SendingStopped() })
        assertEquals(Transcriber.humanError(config.provider, Net.HttpError(402, "")), problem { throw Net.HttpError(402, "") })
        assertTrue(files.single().exists())
    }

    @Test
    fun aContinuedRowHasAllItsRecordingsInOrder() {
        val first = record(now - 5_000)
        deliver { "one" }
        val second = record(now)
        DictationProcessor.drain(recordings, QueueClaimer(), config, { true }, { _, _, _, _ -> "two" }) {
            history.add(row("one\n\ntwo", id = "one"), listOf(second))
        }
        assertEquals(listOf(first, second), audioOf("one"))
        val again = DictationProcessor.sendAgain(recordings.rows().getValue("one").files, config, Sending()) { it.name }
        assertEquals(SentAgain.Words("$first\n\n$second"), again)
    }

    @Test
    fun anOldRowStaysWhileItsAudioIsHere() {
        val name = record(daysAgo(29.0))
        deliver { "old words" }
        history.save((1..700).map { row("new $it") } + history.rows())
        assertEquals(501, history.rows().size)
        assertEquals(listOf(name), audioOf("old words"))

        days = 7
        expire()
        history.save(history.rows())
        assertEquals(500, history.rows().size)
        assertFalse(history.rows().any { it.text == "old words" })
    }

    @Test
    fun deletingARowDeletesItsAudioAndIsRemembered() {
        record(now - 5_000)
        deliver { "first" }
        val second = record(now)
        deliver { "second" }
        history.delete("first")
        openTheApp()
        assertEquals(listOf("second"), history.rows().map { it.text })
        assertEquals(listOf(second), recordings.kept().map { it.file.name })
        assertEquals(setOf("first"), history.deleted())
    }

    @Test
    fun deletingAllKeptAudioLeavesTheWordsAndWhatWasNotSent() {
        record(now - 9_000)
        deliver { "words" }
        record(now - 5_000)
        deliver { "" }
        val failed = record(now)
        deliver { throw Net.HttpError(500, "no") }

        recordings.delete(recordings.kept().map { it.file.name })
        openTheApp()
        assertEquals(emptyList<KeptRecording>(), recordings.kept())
        assertEquals(listOf("words"), history.rows().map { it.text })
        assertEquals(listOf(failed), recordings.queue().map { it.id })
        assertTrue(File(recordings.queue().single().file).exists())
    }

    @Test
    fun aBrokenHistoryIsPutAsideAndItsAudioCanStillBeFound() {
        val name = record()
        deliver()
        val broken = "[{\"id\":\"a\",\"text\":\"half a fi"
        File(folder.root, "dictations.json").writeText(broken)
        openTheApp()
        history.add(row("next"), emptyList())

        assertEquals(listOf("next"), history.rows().map { it.text })
        val aside = folder.root.listFiles()!!.single { it.name.startsWith("dictations.unreadable-") }
        assertEquals(broken, aside.readText())
        assertEquals(listOf(name), wordless())
    }

    @Test
    fun theFilesOfVersion021KeepWorking() {
        val waiting = wav(now - 60_000).name
        val failed = wav(daysAgo(90.0)).name
        val orphan = wav(now - 30_000).name
        fun item(name: String, status: String, error: String?) = JSONObject()
            .put("id", name).put("file", File(recordings.audioDir, name).path).put("mode", "pasted")
            .put("createdAt", 1L).put("status", status).put("updatedAt", 1L).put("durationMs", 1_000L).put("error", error)
        File(folder.root, "queue.json").writeText(
            "[${item(waiting, "pending", null)},${item(failed, "failed", "Nothing heard in recording")}]",
        )
        File(folder.root, "dictations.json").writeText(
            """[{"id":"a","time":"10:11:12","date":"2026-12-01","timestamp":"2026-12-01T10:11:12","text":"Old words","kind":"kept","synced":true}]""",
        )
        openTheApp()
        assertEquals(setOf(waiting, orphan), deliver { it.name }.toSet())
        expire()

        assertEquals(setOf("Old words", waiting, orphan), history.rows().map { it.text }.toSet())
        assertEquals(emptyList<String>(), audioOf("a"))
        assertEquals(listOf(failed), recordings.queue().map { it.id })
        assertTrue(File(recordings.audioDir, failed).exists())
    }
}
