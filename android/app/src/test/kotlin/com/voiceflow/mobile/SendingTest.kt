package com.voiceflow.mobile

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

class SendingTest {
    private class Recordings(vararg initial: QueueItem) : QueueRepository {
        private val items = initial.toMutableList()
        override fun queue() = synchronized(items) { items.toMutableList() }
        override fun dequeue(id: String) { synchronized(items) { items.removeAll { it.id == id } } }
        override fun isDelivered(item: QueueItem) = false
        override fun settle(id: String) = dequeue(id)
        override fun markFailed(id: String, reason: String) = change(id) { it.copy(status = QueueStatus.FAILED, error = reason) }
        override fun markPending(id: String, note: String?) = change(id) { it.copy(status = QueueStatus.PENDING, error = note) }
        override fun resetForRetry(id: String): Boolean {
            change(id) { it.copy(status = QueueStatus.PENDING, error = null) }
            return true
        }
        private fun change(id: String, to: (QueueItem) -> QueueItem) =
            synchronized(items) { items.replaceAll { if (it.id == id) to(it) else it } }
    }

    private val config = DictationConfig(DictationProvider.OPENROUTER, "openai/gpt-transcribe", "sk-or-key", emptyList())

    private fun recording(): File = Files.createTempFile("vf-stop-", ".wav").toFile().apply {
        writeBytes(WavFormat.header(6_400) + ByteArray(6_400) { 42 })
        deleteOnExit()
    }

    /** Accepts the upload and never answers. */
    private class HungServer : AutoCloseable {
        private val socket = ServerSocket(0, 10, InetAddress.getByName("127.0.0.1"))
        val asked = CountDownLatch(1)
        val baseUrl = "http://127.0.0.1:${socket.localPort}"
        init {
            thread(isDaemon = true) {
                runCatching {
                    val client = socket.accept()
                    client.getInputStream().read()
                    asked.countDown()
                    Thread.sleep(60_000)
                }
            }
        }
        override fun close() = socket.close()
    }

    @Test
    fun stoppingAHungRequestReturnsAtOnceAndKeepsTheRecording() = HungServer().use { server ->
        val file = recording()
        val recordings = Recordings(QueueItem("one", file.path, "bubble", 1L))
        val claimer = QueueClaimer()
        val events = CopyOnWriteArrayList<QueueEvent>()
        val drain = thread {
            DictationProcessor.drain(recordings, claimer, config, { true }, { audio, _, cfg, sending ->
                Transcriber.transcribe(audio, cfg, openRouterBaseUrl = server.baseUrl, sending = sending)
            }, events::add)
        }
        assertTrue(server.asked.await(5, TimeUnit.SECONDS))

        assertEquals(1, recordings.stopSending(claimer) { it.mode == "bubble" })
        drain.join(2_000)

        assertFalse("the drain still waits for the request", drain.isAlive)
        val kept = recordings.queue().single()
        assertEquals(QueueStatus.FAILED, kept.status)
        assertEquals("Sending stopped", kept.error)
        assertTrue(file.exists())
        assertEquals(listOf<QueueEvent>(QueueEvent.Stopped(events.filterIsInstance<QueueEvent.Stopped>().single().item)), events)
        assertFalse(claimer.isClaimed("one"))
    }

    @Test
    fun aStoppedRecordingCanBeSentAgain() {
        val file = recording()
        val recordings = Recordings(QueueItem("one", file.path, "pasted", 1L, QueueStatus.FAILED, "Sending stopped"))
        val claimer = QueueClaimer()
        val words = mutableListOf<String>()
        recordings.resetForRetry("one")
        DictationProcessor.drain(recordings, claimer, config, { true }, { _, _, _, _ -> "the words" }) {
            if (it is QueueEvent.Transcribed) words.add(it.text)
        }
        assertEquals(listOf("the words"), words)
        assertTrue(recordings.queue().isEmpty())
    }

    @Test
    fun stoppingBeforeItsTurnMeansItIsNeverSent() {
        val first = recording()
        val second = recording()
        val recordings = Recordings(QueueItem("one", first.path, "bubble", 1L), QueueItem("two", second.path, "bubble", 2L))
        val claimer = QueueClaimer()
        val sent = mutableListOf<String>()
        DictationProcessor.drain(recordings, claimer, config, { true }, { _, item, _, _ ->
            sent.add(item.id)
            recordings.stopSending(claimer) { it.id == "two" }
            "words"
        }, {})
        assertEquals(listOf("one"), sent)
        assertEquals("two", recordings.queue().single().id)
        assertTrue(second.exists())
    }

    @Test
    fun aScreenThatClosesDoesNotLoseTheWords() {
        val sending = Sending()
        val asked = CountDownLatch(1)
        val answer = CountDownLatch(1)
        var words = ""
        val caller = thread {
            words = sending.run {
                asked.countDown()
                answer.await()
                "still here"
            }
        }
        asked.await()
        caller.interrupt()
        answer.countDown()
        caller.join(2_000)
        assertEquals("still here", words)
    }

    @Test
    fun recordsWrittenByTheOldAppStillLoad() {
        val old = QueueItem.fromJson(JSONObject("""{"id":"rec.wav","file":"/data/rec.wav","mode":"bubble","createdAt":5,"status":"failed","error":"OpenRouter timed out","updatedAt":6,"durationMs":2500}"""))
        assertEquals(QueueItem("rec.wav", "/data/rec.wav", "bubble", 5, QueueStatus.FAILED, "OpenRouter timed out", 6, 2500), old)
        val words = DictationEntry.fromJson(JSONObject("""{"id":"a","time":"10:11:12","date":"2026-12-01","timestamp":"2026-12-01T10:11:12","text":"Old words","kind":"kept","synced":true}"""))
        assertEquals(DictationEntry("a", "10:11:12", "2026-12-01", "Old words", "kept", true), words)
    }
}
