package com.voiceflow.mobile

import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import java.io.Closeable
import java.io.DataInputStream
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.Files
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

class SpokenPiecesTest {
    private class Request(val segment: Int, val model: String, val keyterms: Boolean, val pcm: ByteArray)

    /** Answers each piece with the number of its segment, read from its loudness. A null answer never comes. */
    private class FakeOpenRouter(port: Int = 0, private val answer: (Request) -> Pair<Int, String>? = ::words) : Closeable {
        private val socket = ServerSocket(port, 50, InetAddress.getByName("127.0.0.1"))
        private val clients = CopyOnWriteArrayList<Socket>()
        val port get() = socket.localPort
        val baseUrl get() = "http://127.0.0.1:$port"
        val requests = CopyOnWriteArrayList<Request>()
        val segments get() = requests.map { it.segment }
        val aborted = AtomicInteger(0)

        init {
            thread(isDaemon = true) {
                runCatching {
                    while (true) {
                        val client = socket.accept()
                        clients.add(client)
                        thread(isDaemon = true) { client.use { runCatching { serve(it) } } }
                    }
                }
            }
        }

        private fun serve(client: Socket) {
            val input = DataInputStream(client.getInputStream().buffered())
            var length = 0
            while (true) {
                @Suppress("DEPRECATION") val line = input.readLine() ?: return
                if (line.isEmpty()) break
                if (line.lowercase().startsWith("content-length:")) length = line.substringAfter(':').trim().toInt()
            }
            val request = parse(ByteArray(length).also(input::readFully))
            requests.add(request)
            val (status, json) = answer(request) ?: run {
                if (runCatching { input.read() }.getOrDefault(-1) < 0) aborted.incrementAndGet()
                return
            }
            client.getOutputStream().write(
                "HTTP/1.1 $status Answer\r\nContent-Type: application/json\r\nContent-Length: ${json.length}\r\nConnection: close\r\n\r\n$json".toByteArray(),
            )
        }

        private fun parse(body: ByteArray): Request {
            val text = String(body, Charsets.ISO_8859_1)
            if (!text.startsWith("{")) return Request(-1, "multipart", false, body)
            val json = JSONObject(text)
            val audio = Base64.getDecoder().decode(json.getJSONObject("input_audio").getString("data"))
            val pcm = audio.copyOfRange(WavFormat.HEADER_BYTES, audio.size)
            val segment = (WavFormat.peakOfPcm16Le(pcm) - 3_000 + 500) / 1_000
            return Request(segment, json.getString("model"), json.has("keyterms"), pcm)
        }

        override fun close() {
            socket.close()
            clients.forEach { runCatching { it.close() } }
        }
    }

    private class Recordings(private var item: QueueItem?) : QueueRepository {
        override fun queue() = listOfNotNull(item).toMutableList()
        override fun dequeue(id: String) { File(item!!.file).delete(); item = null }
        override fun isDelivered(item: QueueItem) = false
        override fun settle(id: String) = dequeue(id)
        override fun markFailed(id: String, reason: String) { item = item?.copy(status = QueueStatus.FAILED, error = reason) }
        override fun markPending(id: String, note: String?) { item = item?.copy(status = QueueStatus.PENDING, error = note) }
        override fun resetForRetry(id: String): Boolean { markPending(id, null); return true }
    }

    /** A recording the way `Recorder` makes it: each chunk goes to the file, then to the pieces. */
    private inner class Dictation(
        val samples: ShortArray,
        baseUrl: String,
        var config: DictationConfig = openRouter,
        settings: () -> DictationConfig? = { openRouter },
    ) {
        private val pcm = SyntheticSpeech.pcm(samples)
        private var spokenBytes = 0
        private val url = baseUrl
        val file: File = Files.createTempFile("vf-spoken-", ".wav").toFile().apply { deleteOnExit() }
        val pieces = SpokenPieces(baseUrl, retryDelayMs = 0, settings = settings)
        val claimer = QueueClaimer()
        val recordings = Recordings(QueueItem("rec.wav", file.path, "bubble", 1L))
        val events = CopyOnWriteArrayList<QueueEvent>()
        var save: (String) -> Unit = {}

        init { file.writeBytes(WavFormat.header(pcm.size.toLong())) }

        fun speak(toSecond: Int = samples.size / WavFormat.SAMPLE_RATE) {
            file.appendBytes(pcm.copyOfRange(spokenBytes, toSecond * WavFormat.SAMPLE_RATE * 2))
            while (spokenBytes < toSecond * WavFormat.SAMPLE_RATE * 2) {
                val chunk = pcm.copyOfRange(spokenBytes, minOf(spokenBytes + 1_280, pcm.size))
                pieces.append(chunk, chunk.size)
                spokenBytes += chunk.size
            }
        }

        fun stopRecording() = claimer.keep("rec.wav", pieces)

        fun send(openAiUrl: String = "http://127.0.0.1:1"): QueueEvent {
            DictationProcessor.drain(recordings, claimer, config, { true }, { audio, _, cfg, sending ->
                Transcriber.transcribe(audio, cfg, url, openAiUrl, retryDelayMs = 0, sending = sending)
            }, { event ->
                if (event is QueueEvent.Transcribed) save(event.text)
                events.add(event)
            })
            return events.last()
        }

        fun sendAgain(): QueueEvent {
            recordings.resetForRetry("rec.wav")
            return send()
        }
    }

    private val openRouter =
        DictationConfig(DictationProvider.OPENROUTER, "openai/gpt-transcribe", "sk-or-key", listOf("Pantrella"), sendsKeyterms = true)

    private fun speech(seconds: Int = 100) =
        SyntheticSpeech.pausedSpeech { 3_000 + 1_000 * it }.copyOf(seconds * WavFormat.SAMPLE_RATE)

    private fun words(segments: Int) = (0 until segments).joinToString(" ") { "part $it." }

    private fun waitFor(what: String, done: () -> Boolean) {
        val end = System.nanoTime() + 5_000_000_000
        while (!done()) {
            assertTrue("waited 5 s for $what", System.nanoTime() < end)
            Thread.sleep(5)
        }
    }

    private val servers = mutableListOf<Closeable>()
    private fun server(port: Int = 0, answer: (Request) -> Pair<Int, String>? = ::words) =
        FakeOpenRouter(port, answer).also(servers::add)

    @After
    fun closeServers() = servers.forEach { it.close() }

    private fun assertDelivered(text: String, event: QueueEvent, dictation: Dictation) {
        assertEquals(text, (event as QueueEvent.Transcribed).text)
        assertTrue(dictation.recordings.queue().isEmpty())
    }

    @Test
    fun piecesArriveWhileSpeakingAndOnlyTheRestIsSentOnStop() {
        val server = server()
        val dictation = Dictation(speech(), server.baseUrl)
        dictation.speak(toSecond = 30)
        waitFor("two pieces while still speaking") { server.requests.size == 2 }
        dictation.speak()
        waitFor("every piece up to the last pause") { server.requests.size == 8 }

        dictation.stopRecording()
        assertDelivered(words(9), dictation.send(), dictation)

        assertEquals("only the rest is sent on stop", 9, server.requests.size)
        assertEquals(8, server.segments.last())
        val sent = server.requests.sortedBy { it.segment }.flatMap { it.pcm.asList() }.toByteArray()
        assertArrayEquals("every sample is sent once", SyntheticSpeech.pcm(dictation.samples), sent)
        assertTrue(server.requests.all { it.keyterms })
    }

    @Test
    fun textsKeepSpeechOrderWhenAnswersComeBackOutOfOrder() {
        val lastAnswered = CountDownLatch(1)
        val server = server {
            if (it.segment == 3) lastAnswered.countDown() else lastAnswered.await()
            words(it)
        }
        val dictation = Dictation(speech(40), server.baseUrl)
        dictation.speak()
        dictation.stopRecording()
        assertDelivered(words(4), dictation.send(), dictation)
    }

    @Test
    fun aPieceThatFailedWhileSpeakingIsSentOnceMoreAndTheOthersAreNot() {
        val failures = AtomicInteger(2)
        val server = server { if (it.segment == 1 && failures.getAndDecrement() > 0) 503 to "{}" else words(it) }
        val dictation = Dictation(speech(40), server.baseUrl)
        dictation.speak()
        waitFor("the piece and its retry to fail") { server.requests.size == 4 }
        dictation.stopRecording()
        assertDelivered(words(4), dictation.send(), dictation)
        assertEquals(listOf(0, 1, 1, 1, 2, 3), server.segments.sorted())
    }

    @Test
    fun goingOfflineWhileSpeakingLosesNothingAndPaysForNothingTwice() {
        val before = server()
        val dictation = Dictation(speech(40), before.baseUrl)
        dictation.speak(toSecond = 14)
        waitFor("the first piece") { before.requests.size == 1 }
        Thread.sleep(100)
        before.close()
        dictation.speak()
        dictation.stopRecording()

        assertTrue(dictation.send() is QueueEvent.Offline)
        assertEquals(QueueStatus.PENDING, dictation.recordings.queue().single().status)
        assertTrue(dictation.file.exists())

        val after = server(before.port)
        assertDelivered(words(4), dictation.send(), dictation)
        assertEquals(listOf(1, 2, 3), after.segments.sorted())
    }

    @Test
    fun aRecordingWithoutItsLiveAnswersIsSentFromTheFile() {
        val server = server()
        val dictation = Dictation(speech(40), server.baseUrl, settings = { null })
        dictation.speak()
        assertDelivered(words(4), dictation.send(), dictation)
        assertEquals(listOf(0, 1, 2, 3), server.segments.sorted())
    }

    @Test
    fun aModelChangedSinceTheRecordingStartedTranscribesTheWholeFile() {
        val server = server()
        val dictation = Dictation(speech(40), server.baseUrl)
        dictation.speak()
        waitFor("the pieces sent while speaking") { server.requests.size == 3 }
        dictation.config = openRouter.copy(model = "other/model")
        dictation.stopRecording()
        assertDelivered(words(4), dictation.send(), dictation)
        assertEquals(listOf(0, 1, 2, 3), server.requests.filter { it.model == "other/model" }.map { it.segment }.sorted())
    }

    @Test
    fun stoppingEndsTheRequestsStartedWhileSpeakingAndKeepsWhatArrived() {
        var answering = false
        val server = server { if (answering || it.segment == 0) words(it) else null }
        val dictation = Dictation(speech(40), server.baseUrl)
        dictation.speak()
        dictation.stopRecording()
        val drain = thread { dictation.send() }
        waitFor("every piece to be in flight") { server.requests.size == 4 }

        dictation.recordings.stopSending(dictation.claimer) { true }
        drain.join(1_000)

        assertFalse("the drain still waits", drain.isAlive)
        assertEquals("Sending stopped", dictation.recordings.queue().single().error)
        assertTrue(dictation.file.exists())
        waitFor("every request to be aborted") { server.aborted.get() == 3 }
        Thread.sleep(200)
        assertEquals("nothing more is sent", 4, server.requests.size)

        answering = true
        assertDelivered(words(4), dictation.sendAgain(), dictation)
        assertEquals("the piece that had its answer is not sent again", listOf(0, 1, 1, 2, 2, 3, 3), server.segments.sorted())
    }

    @Test
    fun stoppingBeforeItsTurnEndsTheRequestsStartedWhileSpeaking() {
        val server = server { null }
        val dictation = Dictation(speech(40), server.baseUrl)
        dictation.speak()
        waitFor("the pieces to be in flight") { server.requests.size == 3 }
        dictation.stopRecording()
        dictation.recordings.stopSending(dictation.claimer) { true }
        waitFor("every request to be aborted") { server.aborted.get() == 3 }
        assertEquals("Sending stopped", dictation.recordings.queue().single().error)
    }

    @Test
    fun aCancelledRecordingEndsItsRequestsAndSendsNothingMore() {
        val server = server { null }
        val dictation = Dictation(speech(40), server.baseUrl)
        dictation.speak(toSecond = 27)
        waitFor("two pieces in flight") { server.requests.size == 2 }
        dictation.pieces.stop()
        dictation.speak()
        waitFor("both requests to be aborted") { server.aborted.get() == 2 }
        Thread.sleep(200)
        assertEquals(2, server.requests.size)
    }

    @Test
    fun aRefusedKeyFailsAtOnceAndSendAgainTriesAgain() {
        var refuses = true
        val server = server { if (refuses) 401 to "{}" else words(it) }
        val dictation = Dictation(speech(40), server.baseUrl)
        dictation.speak()
        waitFor("the pieces sent while speaking") { server.requests.size == 3 }
        Thread.sleep(100)
        dictation.stopRecording()
        assertEquals("OpenRouter rejected the API key", (dictation.send() as QueueEvent.Failed).reason)
        assertEquals(3, server.requests.size)
        refuses = false
        assertDelivered(words(4), dictation.sendAgain(), dictation)
    }

    @Test
    fun wordsThatCannotBeSavedKeepTheAudioAndAreNotPaidForTwice() {
        val server = server()
        val dictation = Dictation(speech(40), server.baseUrl)
        dictation.speak()
        dictation.stopRecording()
        dictation.save = { throw java.io.IOException("No space left on device") }
        assertEquals("The words could not be saved", (dictation.send() as QueueEvent.Failed).reason)
        assertEquals(QueueStatus.FAILED, dictation.recordings.queue().single().status)
        assertTrue(dictation.file.exists())

        var fileWhenSaved = false
        dictation.save = { fileWhenSaved = dictation.file.exists() }
        assertDelivered(words(4), dictation.sendAgain(), dictation)
        assertTrue("the words are saved before the audio goes", fileWhenSaved)
        assertFalse(dictation.file.exists())
        assertEquals(4, server.requests.size)
    }

    @Test
    fun aRecordingWithAnEmptyHeaderIsSentWithAWorkingOne() {
        val server = server { 200 to """{"text":"all of it"}""" }
        val openAi = DictationConfig(DictationProvider.OPENAI, "gpt-transcribe", "sk-key", emptyList())
        val dictation = Dictation(speech(9), server.baseUrl, openAi) { openAi }
        dictation.file.writeBytes(ByteArray(WavFormat.HEADER_BYTES))
        dictation.speak()
        assertDelivered("all of it", dictation.send(openAiUrl = server.baseUrl), dictation)
        val header = String(WavFormat.header(9 * 32_000L), Charsets.ISO_8859_1)
        assertTrue(String(server.requests.single().pcm, Charsets.ISO_8859_1).contains(header))
    }

    @Test
    fun aShortRecordingIsOneRequest() {
        val server = server()
        val dictation = Dictation(speech(9), server.baseUrl)
        dictation.speak()
        dictation.stopRecording()
        assertDelivered(words(1), dictation.send(), dictation)
        assertArrayEquals(SyntheticSpeech.pcm(dictation.samples), server.requests.single().pcm)
    }

    @Test
    fun openAiStillGetsTheWholeRecordingOnceAfterStop() {
        val server = server { 200 to """{"text":"all of it"}""" }
        val openAi = DictationConfig(DictationProvider.OPENAI, "gpt-transcribe", "sk-key", emptyList())
        val dictation = Dictation(speech(40), server.baseUrl, openAi) { openAi }
        dictation.speak()
        Thread.sleep(300)
        assertEquals(0, server.requests.size)
        dictation.stopRecording()
        assertDelivered("all of it", dictation.send(openAiUrl = server.baseUrl), dictation)
        assertEquals(1, server.requests.size)
    }

    @Test
    fun aStallNeverHoldsTheMicrophoneThread() {
        val stall = CountDownLatch(1)
        val server = server()
        val dictation = Dictation(speech(), server.baseUrl) { stall.await(); openRouter }
        val started = System.nanoTime()
        dictation.speak()
        assertTrue((System.nanoTime() - started) / 1_000_000 < 1_000)
        assertEquals(0, server.requests.size)
        stall.countDown()
        dictation.stopRecording()
        assertDelivered(words(9), dictation.send(), dictation)
        assertEquals((0..8).toList(), server.segments.sorted())
    }

    private companion object {
        fun words(request: Request): Pair<Int, String> = 200 to """{"text":"part ${request.segment}."}"""
    }
}
