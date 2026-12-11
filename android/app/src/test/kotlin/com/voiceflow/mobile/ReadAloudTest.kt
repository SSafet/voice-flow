package com.voiceflow.mobile

import android.content.SharedPreferences
import org.junit.Assert.*
import org.junit.Test
import java.lang.reflect.Proxy

class ReadAloudTest {
    private class Request(val line: SpeechLine, val send: (SpeechEvent) -> Unit) {
        var cancelled = false
        fun audio(frames: Int, value: Byte = 1) = send(SpeechEvent.Audio(ByteArray(frames * 2) { value }))
        fun finish() = send(SpeechEvent.Finished)
        fun fail(message: String) = send(SpeechEvent.Failed(message))
    }

    private class Speaker : SpeechOutput {
        var tape = byteArrayOf()
        var completed = false
        var ended = false
        var held = false
        var pace = 0f
        var take = 0
        var position = 0L
        private lateinit var progress: (Int, Long, Boolean) -> Unit
        private lateinit var drained: (Int) -> Unit

        override fun begin(take: Int, speed: Float, onProgress: (Int, Long, Boolean) -> Unit, onDrained: (Int) -> Unit) {
            tape = byteArrayOf()
            completed = false
            ended = false
            held = false
            position = 0
            this.take = take
            pace = speed
            progress = onProgress
            drained = onDrained
        }
        override fun append(pcm: ByteArray) { tape += pcm }
        override fun complete() { completed = true }
        override fun seek(take: Int, frame: Long) { this.take = take; position = frame }
        override fun setPaused(paused: Boolean) { held = paused }
        override fun setSpeed(speed: Float) { pace = speed }
        override fun end() { ended = true }

        fun playTo(frame: Long, take: Int = this.take) { position = frame; progress(take, frame, true) }
        fun drain() = drained(take)
    }

    private val requests = mutableListOf<Request>()
    private val speaker = Speaker()
    private var reading: Reading? = null
    private var failure: String? = null
    private val player = ReadAloudPlayer(
        source = { line, onEvent ->
            val request = Request(line, onEvent)
            requests.add(request)
            ({ request.cancelled = true })
        },
        output = speaker,
        post = { it() },
        onChange = { reading = it },
        onFailure = { failure = it },
    )

    private fun start(sentences: Int = 5) =
        player.start("id", "Title", listOf((1..sentences).map { "Sentence $it." }), SpeechSettings(speed = 1.2f))

    @Test
    fun threeSentencesAreRequestedAtOnceAndTheNextOneWhenOneIsDone() {
        start()
        assertEquals(listOf("Sentence 1.", "Sentence 2.", "Sentence 3."), requests.map { it.line.text })
        requests[1].finish()
        assertEquals("a sentence that is ready still holds its place", 3, requests.size)
        requests[0].audio(10)
        requests[0].finish()
        assertEquals(5, requests.size)
    }

    @Test
    fun sentencesThatArriveOutOfOrderAreHeardInOrder() {
        start(3)
        requests[2].audio(10, 3)
        requests[2].finish()
        requests[1].audio(10, 2)
        assertEquals("nothing plays before the first sentence", 0, speaker.tape.size)
        requests[0].audio(10, 1)
        requests[1].audio(10, 2)
        requests[0].finish()
        requests[1].finish()

        assertEquals((1..3).flatMap { v -> List(if (v == 2) 40 else 20) { v.toByte() } }, speaker.tape.toList())
        assertTrue(speaker.completed)
    }

    @Test
    fun theHighlightMovesWithTheVoiceAndNotWithTheDownload() {
        start(3)
        requests.take(3).forEach { it.audio(100); it.finish() }
        assertEquals(0, reading!!.sentence)
        speaker.playTo(99)
        assertEquals(0, reading!!.sentence)
        speaker.playTo(100)
        assertEquals(1, reading!!.sentence)
        speaker.playTo(250)
        assertEquals(2, reading!!.sentence)
        speaker.drain()
        assertNull(reading)
        assertTrue(speaker.ended)
        assertNull(failure)
    }

    @Test
    fun aTapOnAReadySentenceSeeksWithoutAskingAgain() {
        start(3)
        requests.take(3).forEach { it.audio(100); it.finish() }
        speaker.playTo(250)
        val before = speaker.take
        player.skipTo(1)
        assertEquals(100L, speaker.position)
        assertEquals(1, reading!!.sentence)
        speaker.playTo(290, take = before)
        assertEquals("progress from before the jump does not move the highlight", 1, reading!!.sentence)
        assertEquals(3, requests.size)
    }

    @Test
    fun aTapFarAheadCancelsTheOldRequestsAndStartsThere() {
        start(9)
        requests[0].audio(50, 1)
        player.skipTo(7)
        assertTrue(requests.take(3).all { it.cancelled })
        assertEquals(listOf("Sentence 8.", "Sentence 9."), requests.drop(3).map { it.line.text })
        assertEquals(7, reading!!.sentence)
        requests[0].audio(50, 1)
        assertEquals("late audio of the old place is dropped", 0, speaker.tape.size)
        requests[3].audio(5, 8)
        assertEquals(10, speaker.tape.size)
    }

    @Test
    fun pauseHoldsAndATapOnASentenceGoesOn() {
        start(3)
        requests[0].audio(100)
        requests[0].finish()
        speaker.playTo(10)
        assertEquals(WaveDotsMode.SPEAKING, reading!!.playback)
        player.togglePause()
        assertTrue(speaker.held)
        assertEquals(WaveDotsMode.PAUSED, reading!!.playback)
        player.skipTo(0)
        assertFalse(speaker.held)
    }

    @Test
    fun speedChangesWhileReadingAndKeepsThePlace() {
        start(3)
        assertEquals(1.2f, speaker.pace)
        player.setSpeed(1.3f)
        assertEquals(1.3f, speaker.pace)
        assertEquals(1.3f, reading!!.speed)
        assertEquals(3, requests.size)
    }

    @Test
    fun aFailureLetsTheReadySentencesFinishFirst() {
        start(3)
        requests[0].audio(100)
        requests[0].finish()
        requests[1].fail("OpenRouter limit reached: try again shortly")
        assertNotNull(reading)
        assertNull(failure)
        assertTrue(speaker.completed)
        speaker.drain()
        assertNull(reading)
        assertEquals("OpenRouter limit reached: try again shortly", failure)
    }

    @Test
    fun aFailureBeforeAnySoundEndsTheReading() {
        start(1)
        requests[0].fail("OpenRouter key rejected: check Settings")
        assertNull(reading)
        assertEquals("OpenRouter key rejected: check Settings", failure)
    }

    @Test
    fun stopCancelsEverythingAndSaysNothing() {
        start()
        player.stop()
        assertTrue(requests.all { it.cancelled })
        assertTrue(speaker.ended)
        assertNull(reading)
        assertNull(failure)
    }

    @Test
    fun aTextWithNothingToSayDoesNotStart() {
        assertFalse(player.start("id", "Title", listOf(listOf("***")), SpeechSettings()))
        assertNull(reading)
    }

    // ── the reader ──

    private fun reader() = ReaderModel(listOf(listOf("One.", "Two."), emptyList(), listOf("Three.")))

    @Test
    fun theReaderShowsParagraphsAndFollowsTheVoice() {
        val reader = reader()
        assertEquals("One. Two.\n\nThree.", reader.text)
        assertEquals(listOf("One.", "Two.", "Three."), reader.ranges.map { reader.text.substring(it) })
        assertTrue(reader.voiceMovedTo(1))
        assertFalse(reader.offersCurrent(currentVisible = false))
    }

    @Test
    fun scrollingByHandStopsFollowingUntilCurrentIsTapped() {
        val reader = reader()
        reader.voiceMovedTo(0)
        reader.scrolledByHand()
        assertFalse(reader.voiceMovedTo(1))
        assertTrue(reader.offersCurrent(currentVisible = false))
        assertFalse("no button while the sentence is in sight", reader.offersCurrent(currentVisible = true))
        reader.returnToCurrent()
        assertTrue(reader.voiceMovedTo(2))
    }

    @Test
    fun aTapPicksTheSentenceUnderTheFingerAndFollowsAgain() {
        val reader = reader()
        reader.scrolledByHand()
        assertEquals(1, reader.tapped(reader.text.indexOf("Two")))
        assertEquals("the gap after a sentence belongs to it", 1, reader.tapped(reader.text.indexOf("Three") - 1))
        assertTrue(reader.following)
        assertEquals(2, reader.tapped(reader.text.length))
    }

    // ── what is spoken ──

    @Test
    fun markdownCodeAndLinksAreNotReadOut() {
        val text = """
            ## Done

            - **Fixed** the [pill](https://example.com/a/b) in `Bubble.kt`
            - See https://www.example.com/x?y=1 for more

            ```kotlin
            val a = 1

            val b = 2
            ```
            It is in commit 8dbd97d now.
        """.trimIndent()
        val spoken = SpeechText.paragraphs(text).flatten().joinToString(" ")
        assertTrue(spoken, spoken.startsWith("Done Fixed the pill in Bubble.kt"))
        assertTrue(spoken, "a link to example.com" in spoken)
        assertTrue(spoken, "There's a kotlin code block." in spoken)
        assertTrue(spoken, "a commit now" in spoken)
        for (unspoken in listOf("**", "`", "#", "val a", "val b", "8dbd97d", "https")) assertFalse(spoken, unspoken in spoken)
    }

    @Test
    fun sentencesKeepEveryWordInOrder() {
        val text = "Това е първото изречение тук. А това е второто, малко по-дълго изречение! Short one. And the last line here"
        val sentences = SpeechSentencer.sentences(text)
        assertTrue(sentences.size in 2..4)
        assertEquals(text, sentences.joinToString(" "))
    }

    // ── settings ──

    private fun preferences(vararg stored: Pair<String, Any>): SharedPreferences {
        val values = mapOf(*stored)
        return Proxy.newProxyInstance(javaClass.classLoader, arrayOf(SharedPreferences::class.java)) { _, _, args ->
            values[args[0]] ?: args[1]
        } as SharedPreferences
    }

    @Test
    fun preferencesOfTheOldAppKeepTheirVoiceAndGetTheUsualSpeedAndStyle() {
        val settings = SpeechSettings.load(preferences("gemini_speech_voice" to "Puck", "gemini_speech_model" to "google/gemini-3.8-flash-lite-tts"))
        assertEquals(SpeechSettings("google/gemini-3.8-flash-lite-tts", "Puck", 1f, SpeechSettings.DEFAULT_INSTRUCTIONS), settings)
    }

    @Test
    fun speedMovesInTenthsWithinTheMacsRange() {
        assertEquals(1.1f, SpeechSettings.step(1f, 1))
        assertEquals(1.2f, SpeechSettings.step(1.25f, -1), 0.051f)
        assertEquals(4f, SpeechSettings.step(4f, 1))
        assertEquals(0.25f, SpeechSettings.step(0.25f, -1))
        assertEquals("Your own", SpeechSettings.styleTitle("Like a pirate"))
    }
}
