package com.voiceflow.mobile

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.Closeable
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketException
import java.nio.file.Files
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

class TranscriberAndQueueTest {
    private class HttpFixture(
        private val handler: (requestLine: String, headers: Map<String, String>, body: ByteArray) -> ByteArray,
    ) : Closeable {
        val socket = ServerSocket(0, 10, InetAddress.getByName("127.0.0.1"))
        val baseUrl get() = "http://127.0.0.1:${socket.localPort}"
        private val worker = kotlin.concurrent.thread(isDaemon = true) {
            try {
                while (!socket.isClosed) {
                    val client = socket.accept()
                    kotlin.concurrent.thread(isDaemon = true) {
                        try {
                            client.use { serve(it) }
                        } catch (_: java.io.IOException) {
                        }
                    }
                }
            } catch (_: SocketException) {
            }
        }

        private fun serve(client: java.net.Socket) {
            client.soTimeout = 3_000
            val input = client.getInputStream()
            val headerBytes = ArrayList<Byte>()
            var stage = 0
            while (true) {
                val b = input.read()
                if (b < 0) break
                headerBytes.add(b.toByte())
                stage = when {
                    b == '\r'.code && (stage == 0 || stage == 2) -> stage + 1
                    b == '\n'.code && (stage == 1 || stage == 3) -> stage + 1
                    else -> 0
                }
                if (stage == 4) break
            }
            val head = String(headerBytes.toByteArray(), Charsets.UTF_8)
            val lines = head.split("\r\n")
            val requestLine = lines.firstOrNull().orEmpty()
            val headers = mutableMapOf<String, String>()
            for (line in lines.drop(1)) {
                val idx = line.indexOf(':')
                if (idx > 0) {
                    headers[line.substring(0, idx).lowercase()] = line.substring(idx + 1).trim()
                }
            }
            val contentLength = headers["content-length"]?.toIntOrNull() ?: 0
            val body = ByteArray(contentLength)
            var read = 0
            while (read < contentLength) {
                val n = input.read(body, read, contentLength - read)
                if (n < 0) break
                read += n
            }
            client.getOutputStream().write(handler(requestLine, headers, body))
        }

        override fun close() {
            socket.close()
            worker.join(3_000)
        }
    }

    private fun jsonResponse(status: Int, reason: String, json: String): ByteArray {
        val bytes = json.toByteArray(Charsets.UTF_8)
        return ("HTTP/1.1 $status $reason\r\nContent-Type: application/json\r\nContent-Length: ${bytes.size}\r\nConnection: close\r\n\r\n")
            .toByteArray(Charsets.UTF_8) + bytes
    }

    private fun tempWav(bytes: ByteArray = WavFormat.header(6_400) + ByteArray(6_400) { 42 }): File {
        val file = Files.createTempFile("vf-test-", ".wav").toFile()
        file.writeBytes(bytes)
        file.deleteOnExit()
        return file
    }

    private class MemoryQueueRepository(initial: List<QueueItem>) : QueueRepository {
        private val items = initial.toMutableList()
        override fun queue(): MutableList<QueueItem> = synchronized(items) { items.toMutableList() }
        override fun dequeue(id: String) = synchronized(items) {
            items.firstOrNull { it.id == id }?.let { File(it.file).delete() }
            items.removeAll { it.id == id }
            Unit
        }
        override fun isDelivered(item: QueueItem) = false
        override fun settle(id: String) = dequeue(id)
        override fun markFailed(id: String, reason: String) = synchronized(items) {
            for (i in items.indices) {
                if (items[i].id == id) items[i] = items[i].copy(status = QueueStatus.FAILED, error = reason)
            }
        }
        override fun markPending(id: String, note: String?) = synchronized(items) {
            for (i in items.indices) {
                if (items[i].id == id) items[i] = items[i].copy(status = QueueStatus.PENDING, error = note)
            }
        }
        override fun resetForRetry(id: String): Boolean = synchronized(items) {
            val idx = items.indexOfFirst { it.id == id }
            if (idx < 0) return false
            items[idx] = items[idx].copy(status = QueueStatus.PENDING, error = null)
            true
        }
    }

    @Test
    fun openRouterRequestFormatAndKeytermsMatchMacContract() {
        val wav = tempWav()
        val capturedPath = AtomicReference<String>()
        val capturedAuth = AtomicReference<String>()
        val capturedBody = AtomicReference<String>()

        HttpFixture { requestLine, headers, body ->
            capturedPath.set(requestLine)
            capturedAuth.set(headers["authorization"])
            capturedBody.set(String(body, Charsets.UTF_8))
            jsonResponse(200, "OK", """{"text":"Um, check Pantrella and FLORA."}""")
        }.use { server ->
            val config = Transcriber.resolveConfig(
                preferredProvider = DictationProvider.OPENROUTER,
                preferredModel = null,
                openRouterKey = "sk-or-test-key",
                openAiKey = null,
                vocabulary = listOf("Pantrella", "FLORA"),
                dropFillers = true,
                llmCleanupEnabled = false,
                openRouterModels = OpenRouterTranscriptionCatalog.builtIn,
            )!!
            assertEquals(DictationProvider.OPENROUTER, config.provider)
            assertEquals("openai/gpt-transcribe", config.model)

            val result = Transcriber.transcribe(wav, config, openRouterBaseUrl = server.baseUrl, retryDelayMs = 0)
            assertEquals("Check Pantrella and FLORA.", result)
            assertTrue(capturedPath.get().startsWith("POST /audio/transcriptions "))
            assertEquals("Bearer sk-or-test-key", capturedAuth.get())

            val parsed = JSONObject(capturedBody.get())
            assertEquals("openai/gpt-transcribe", parsed.getString("model"))
            assertEquals("json", parsed.getString("response_format"))
            val inputAudio = parsed.getJSONObject("input_audio")
            assertEquals("wav", inputAudio.getString("format"))
            assertArrayEquals(wav.readBytes(), Base64.getDecoder().decode(inputAudio.getString("data")))
            val keyterms = parsed.getJSONArray("keyterms")
            assertEquals(2, keyterms.length())
            assertEquals("Pantrella", keyterms.getString(0))
            assertEquals("FLORA", keyterms.getString(1))
        }
    }

    private fun openRouterConfig(model: String, vocabulary: List<String>) = Transcriber.resolveConfig(
        preferredProvider = DictationProvider.OPENROUTER,
        preferredModel = model,
        openRouterKey = "sk-or-test-key",
        openAiKey = null,
        vocabulary = vocabulary,
        dropFillers = false,
        llmCleanupEnabled = false,
        openRouterModels = OpenRouterTranscriptionCatalog.builtIn +
            TranscriptionModel("test/refuses-keyterms", "Refuses keyterms", null, keyterms = true),
    )!!

    private fun sentKeyterms(body: ByteArray): Boolean = JSONObject(String(body, Charsets.UTF_8)).has("keyterms")

    @Test
    fun openRouterKeytermsFollowTheCatalogFlag() {
        val bodies = CopyOnWriteArrayList<Boolean>()
        val models = mutableListOf<String>()
        HttpFixture { _, _, body ->
            bodies.add(sentKeyterms(body))
            jsonResponse(200, "OK", """{"text":"hello"}""")
        }.use { server ->
            for (model in listOf("openai/gpt-transcribe", "openai/gpt-4o-mini-transcribe", "acme/custom-stt")) {
                val config = openRouterConfig(model, listOf("Pantrella"))
                models.add(config.model)
                Transcriber.transcribe(tempWav(), config, openRouterBaseUrl = server.baseUrl, retryDelayMs = 0)
            }
        }
        assertEquals(listOf("openai/gpt-transcribe", "openai/gpt-4o-mini-transcribe", "acme/custom-stt"), models)
        assertEquals(listOf(true, false, false), bodies.toList())
    }

    @Test
    fun keytermsRefusalResendsThePieceWithoutKeytermsAndRemembersTheModel() {
        val bodies = CopyOnWriteArrayList<Boolean>()
        HttpFixture { _, _, body ->
            val withKeyterms = sentKeyterms(body)
            bodies.add(withKeyterms)
            if (withKeyterms) {
                jsonResponse(400, "Bad Request", """{"error":{"message":"Provider returned error: unsupported parameter KEYTERMS"}}""")
            } else {
                jsonResponse(200, "OK", """{"text":"hello there"}""")
            }
        }.use { server ->
            val config = openRouterConfig("test/refuses-keyterms", listOf("Pantrella"))
            assertTrue(config.sendsKeyterms)
            assertEquals("hello there", Transcriber.transcribe(tempWav(), config, openRouterBaseUrl = server.baseUrl, retryDelayMs = 0))
            assertEquals(listOf(true, false), bodies.toList())
            assertEquals("hello there", Transcriber.transcribe(tempWav(), config, openRouterBaseUrl = server.baseUrl, retryDelayMs = 0))
            assertEquals(listOf(true, false, false), bodies.toList())
        }
    }

    @Test
    fun otherBadRequestsAreNotResent() {
        val requests = AtomicInteger(0)
        HttpFixture { _, _, _ ->
            requests.incrementAndGet()
            jsonResponse(400, "Bad Request", """{"error":{"message":"audio too short"}}""")
        }.use { server ->
            val config = openRouterConfig("openai/gpt-transcribe", listOf("Pantrella"))
            val error = assertThrows(Net.HttpError::class.java) {
                Transcriber.transcribe(tempWav(), config, openRouterBaseUrl = server.baseUrl, retryDelayMs = 0)
            }
            assertEquals(400, error.code)
        }
        assertEquals(1, requests.get())
    }

    @Test
    fun providerSelectionNeverRequiresOpenAiWhenOpenRouterKeyExists() {
        val fromOpenAiPref = Transcriber.resolveConfig(
            preferredProvider = DictationProvider.OPENAI,
            preferredModel = "gpt-transcribe",
            openRouterKey = "sk-or-only",
            openAiKey = "",
            vocabulary = emptyList(),
            dropFillers = true,
            llmCleanupEnabled = false,
            openRouterModels = OpenRouterTranscriptionCatalog.builtIn,
        )!!
        assertEquals(DictationProvider.OPENROUTER, fromOpenAiPref.provider)
        assertEquals("openai/gpt-transcribe", fromOpenAiPref.model)
        assertEquals("sk-or-only", fromOpenAiPref.apiKey)

        val explicitOpenAi = Transcriber.resolveConfig(
            preferredProvider = DictationProvider.OPENAI,
            preferredModel = null,
            openRouterKey = "sk-or-only",
            openAiKey = "sk-openai-key",
            vocabulary = emptyList(),
            dropFillers = true,
            llmCleanupEnabled = false,
            openRouterModels = OpenRouterTranscriptionCatalog.builtIn,
        )!!
        assertEquals(DictationProvider.OPENAI, explicitOpenAi.provider)
        assertEquals("gpt-transcribe", explicitOpenAi.model)
    }

    @Test
    fun http5xxRetainsAudioFileAndMarksFailedForRetry() {
        val wav = tempWav()
        val repo = MemoryQueueRepository(
            listOf(QueueItem("rec-1.wav", wav.absolutePath, "pasted", 1_000L, durationMs = 2_500L)),
        )
        val events = mutableListOf<QueueEvent>()
        val config = DictationConfig(DictationProvider.OPENROUTER, "openai/gpt-transcribe", "sk-or-key", emptyList())

        HttpFixture { _, _, _ ->
            jsonResponse(503, "Service Unavailable", """{"error":{"message":"upstream down"}}""")
        }.use { server ->
            DictationProcessor.drain(
                repository = repo,
                claimer = QueueClaimer(),
                config = config,
                predicate = { true },
                transcribe = { file, _, cfg, _ ->
                    Transcriber.transcribe(file, cfg, openRouterBaseUrl = server.baseUrl, retryDelayMs = 0)
                },
                onEvent = { events.add(it) },
            )
        }

        assertTrue(wav.exists())
        val retained = repo.queue().single()
        assertEquals(QueueStatus.FAILED, retained.status)
        assertTrue(retained.error!!.contains("503"))
        assertTrue(events.single() is QueueEvent.Failed)
    }

    @Test
    fun atomicQueueClaimPreventsConcurrentDoubleTranscription() {
        val wav = tempWav()
        val repo = MemoryQueueRepository(
            listOf(QueueItem("rec-race.wav", wav.absolutePath, "bubble", 1_000L)),
        )
        val claimer = QueueClaimer()
        val config = DictationConfig(DictationProvider.OPENROUTER, "openai/gpt-transcribe", "sk-or-key", emptyList())
        val transcribeCalls = AtomicInteger(0)
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val pool = Executors.newFixedThreadPool(2)

        val first = pool.submit {
            DictationProcessor.drain(
                repository = repo,
                claimer = claimer,
                config = config,
                predicate = { true },
                transcribe = { _, _, _, _ ->
                    transcribeCalls.incrementAndGet()
                    entered.countDown()
                    release.await(3, TimeUnit.SECONDS)
                    "hello world"
                },
                onEvent = {},
            )
        }
        assertTrue(entered.await(2, TimeUnit.SECONDS))

        val second = pool.submit {
            DictationProcessor.drain(
                repository = repo,
                claimer = claimer,
                config = config,
                predicate = { true },
                transcribe = { _, _, _, _ ->
                    transcribeCalls.incrementAndGet()
                    "duplicate"
                },
                onEvent = {},
            )
        }
        second.get(2, TimeUnit.SECONDS)
        release.countDown()
        first.get(2, TimeUnit.SECONDS)
        pool.shutdownNow()

        assertEquals(1, transcribeCalls.get())
        assertTrue(repo.queue().isEmpty())
        assertFalse(wav.exists())
    }

    private class ReceivedPiece(val segment: Int, val pcm: ByteArray, val keyterms: List<String>)

    private fun receivedPiece(body: ByteArray): ReceivedPiece {
        val json = JSONObject(String(body, Charsets.UTF_8))
        val audio = Base64.getDecoder().decode(json.getJSONObject("input_audio").getString("data"))
        assertEquals("RIFF", String(audio, 0, 4, Charsets.US_ASCII))
        val pcm = audio.copyOfRange(WavFormat.HEADER_BYTES, audio.size)
        val segment = (WavFormat.peakOfPcm16Le(pcm) - 3_000 + 500) / 1_000
        val keyterms = json.optJSONArray("keyterms")?.let { terms -> (0 until terms.length()).map { terms.getString(it) } }.orEmpty()
        return ReceivedPiece(segment, pcm, keyterms)
    }

    private fun segmentAmplitude(segment: Int) = 3_000 + 1_000 * segment

    @Test
    fun longRecordingIsSentAsParallelPiecesAndJoinedInSpeechOrder() {
        val samples = SyntheticSpeech.pausedSpeech(::segmentAmplitude)
        val wav = tempWav(SyntheticSpeech.wav(samples))
        val received = java.util.concurrent.ConcurrentHashMap<Int, ReceivedPiece>()
        val inFlight = AtomicInteger(0)
        val mostInFlight = AtomicInteger(0)
        val config = DictationConfig(DictationProvider.OPENROUTER, "openai/gpt-transcribe", "sk-or-key", listOf("Pantrella"), sendsKeyterms = true)

        val text = HttpFixture { _, _, body ->
            val now = inFlight.incrementAndGet()
            mostInFlight.accumulateAndGet(now) { a, b -> maxOf(a, b) }
            val piece = receivedPiece(body)
            received[piece.segment] = piece
            Thread.sleep((12L - piece.segment) * 40L)
            inFlight.decrementAndGet()
            jsonResponse(200, "OK", """{"text":"part ${piece.segment}."}""")
        }.use { server ->
            Transcriber.transcribe(wav, config, openRouterBaseUrl = server.baseUrl, retryDelayMs = 0)
        }

        val segments = SyntheticSpeech.pauseStarts.size + 1
        assertEquals((0 until segments).joinToString(" ") { "part $it." }, text)
        assertEquals((0 until segments).toSet(), received.keys)
        assertTrue("pieces were in flight together: ${mostInFlight.get()}", mostInFlight.get() in 2..Transcriber.PIECES_IN_PARALLEL)
        val rejoined = java.io.ByteArrayOutputStream().apply { (0 until segments).forEach { write(received.getValue(it).pcm) } }
        assertArrayEquals(SyntheticSpeech.pcm(samples), rejoined.toByteArray())
        received.values.forEach { assertEquals(listOf("Pantrella"), it.keyterms) }
    }

    @Test
    fun stalledPieceIsAbortedByDeadlineRetriedOnceAndRecordingStaysQueued() {
        val samples = SyntheticSpeech.pausedSpeech(::segmentAmplitude)
        val wav = tempWav(SyntheticSpeech.wav(samples))
        val repo = MemoryQueueRepository(
            listOf(QueueItem("rec-long.wav", wav.absolutePath, "pasted", 1_000L, durationMs = 100_000L)),
        )
        val events = mutableListOf<QueueEvent>()
        val config = DictationConfig(DictationProvider.OPENROUTER, "openai/gpt-transcribe", "sk-or-key", emptyList())
        val stalledAttempts = AtomicInteger(0)
        val neverAnswer = CountDownLatch(1)
        val started = System.nanoTime()

        try {
            HttpFixture { _, _, body ->
                val piece = receivedPiece(body)
                if (piece.segment == 2) {
                    stalledAttempts.incrementAndGet()
                    neverAnswer.await(30, TimeUnit.SECONDS)
                }
                jsonResponse(200, "OK", """{"text":"part ${piece.segment}."}""")
            }.use { server ->
                DictationProcessor.drain(
                    repository = repo,
                    claimer = QueueClaimer(),
                    config = config,
                    predicate = { true },
                    transcribe = { file, _, cfg, _ ->
                        Transcriber.transcribe(file, cfg, openRouterBaseUrl = server.baseUrl, retryDelayMs = 0, deadlineMs = { 500L })
                    },
                    onEvent = { events.add(it) },
                )
            }
        } finally {
            neverAnswer.countDown()
        }

        val elapsedMs = (System.nanoTime() - started) / 1_000_000
        assertTrue("deadline ended the stall in $elapsedMs ms", elapsedMs < 10_000)
        assertEquals("stalled piece was tried twice", 2, stalledAttempts.get())
        assertTrue(wav.exists())
        val retained = repo.queue().single()
        assertEquals(QueueStatus.FAILED, retained.status)
        assertEquals("OpenRouter timed out", retained.error)
        assertEquals("OpenRouter timed out", (events.single() as QueueEvent.Failed).reason)
    }

    @Test
    fun fillerWordsRemovedInEnglishAndBulgarian() {
        assertEquals("Ship the build today.", FillerWords.remove("Um, ship uh the build, hmm, today."))
        assertEquals("Check the logs. Then retry.", FillerWords.remove("Check the logs, um. Uh then erm retry."))
        assertEquals("Прати го днес.", FillerWords.remove("Ъъ, прати го ммм днес."))
        assertEquals("Добре.\nДа тръгваме.", FillerWords.remove("Добре, ъ.\nМм, да тръгваме."))
        assertEquals("Keep \"um\" quoted.", FillerWords.remove("Keep \"um\" quoted."))
    }
}
