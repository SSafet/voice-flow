package com.voiceflow.mobile

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.Closeable
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketException
import java.util.concurrent.atomic.AtomicReference

class InsertionAndAudioTest {
    @Test
    fun insertionTextHandlesPunctuationGlueAndSelections() {
        val comma = InsertionText.compose("Hello", 5, 5, ", world")
        assertEquals("Hello, world", comma.fullText)
        assertEquals(", world", comma.pastedChunk)
        assertEquals(12, comma.cursor)

        val period = InsertionText.compose("Done", 4, 4, ".")
        assertEquals("Done.", period.fullText)
        assertEquals(".", period.pastedChunk)

        val normal = InsertionText.compose("Hello", 5, 5, "world")
        assertEquals("Hello world", normal.fullText)
        assertEquals(" world", normal.pastedChunk)

        val afterSpace = InsertionText.compose("Hello ", 6, 6, "world")
        assertEquals("Hello world", afterSpace.fullText)
        assertEquals("world", afterSpace.pastedChunk)

        val afterParen = InsertionText.compose("See (", 5, 5, "note)")
        assertEquals("See (note)", afterParen.fullText)
        assertEquals("note)", afterParen.pastedChunk)

        val replaceMid = InsertionText.compose("Hello old world", 6, 9, "new")
        assertEquals("Hello new world", replaceMid.fullText)
        assertEquals(9, replaceMid.cursor)
    }

    @Test
    fun accessibilityComponentMatchAvoidsSyncQaFalsePositive() {
        val enabled = "com.voiceflow.mobile.syncqa/com.voiceflow.mobile.InsertionService"
        assertFalse(
            InsertionText.isComponentEnabled(enabled, "com.voiceflow.mobile", "com.voiceflow.mobile.InsertionService"),
        )
        assertTrue(
            InsertionText.isComponentEnabled(enabled, "com.voiceflow.mobile.syncqa", "com.voiceflow.mobile.InsertionService"),
        )
        assertTrue(
            InsertionText.isComponentEnabled(
                "com.other/a:com.voiceflow.mobile/.InsertionService",
                "com.voiceflow.mobile",
                "com.voiceflow.mobile.InsertionService",
            ),
        )
    }

    @Test
    fun wavHeaderAndSilenceDetectionWorkDeterministically() {
        val header = WavFormat.header(32_000)
        assertEquals(44, header.size)
        assertEquals("RIFF", String(header, 0, 4))
        assertEquals("WAVE", String(header, 8, 4))
        assertEquals("data", String(header, 36, 4))
        assertEquals(1_000L, WavFormat.durationMs(32_000))

        val silent = ByteArray(16) { 0 }
        assertTrue(WavFormat.isFlatSilence(WavFormat.peakOfPcm16Le(silent)))

        val speech = byteArrayOf(0x00, 0x10, 0x00, 0xF0.toByte())
        assertEquals(4096, WavFormat.peakOfPcm16Le(speech))
        assertFalse(WavFormat.isFlatSilence(WavFormat.peakOfPcm16Le(speech)))
    }

    @Test
    fun openRouterTtsRequestAndEvenPcmStreamingWork() {
        val body = OpenRouterTts.requestBody("Hello Safet", "google/gemini-3.8-flash-tts", "Kore")
        assertEquals("google/gemini-3.8-flash-tts", body.getString("model"))
        assertEquals("Hello Safet", body.getString("input"))
        assertEquals("Kore", body.getString("voice"))
        assertEquals("pcm", body.getString("response_format"))
        assertEquals("audio", body.getString("stream_format"))

        val (first, carry1) = OpenRouterTts.frameEvenPcm(ByteArray(0), byteArrayOf(1, 2, 3), 3)
        assertArrayEquals(byteArrayOf(1, 2), first)
        assertArrayEquals(byteArrayOf(3), carry1)
        val (second, carry2) = OpenRouterTts.frameEvenPcm(carry1, byteArrayOf(4, 5, 6), 3)
        assertArrayEquals(byteArrayOf(3, 4, 5, 6), second)
        assertEquals(0, carry2.size)

        val receivedPath = AtomicReference<String>()
        val receivedBody = AtomicReference<String>()
        val socket = ServerSocket(0, 10, InetAddress.getByName("127.0.0.1"))
        val pcmPayload = byteArrayOf(10, 20, 30, 40, 50, 60)
        val server = object : Closeable {
            private val worker = kotlin.concurrent.thread(isDaemon = true) {
                try {
                    socket.accept().use { client ->
                        val reader = client.getInputStream().bufferedReader()
                        receivedPath.set(reader.readLine())
                        var length = 0
                        while (true) {
                            val line = reader.readLine() ?: break
                            if (line.isEmpty()) break
                            if (line.lowercase().startsWith("content-length:")) {
                                length = line.substringAfter(":").trim().toInt()
                            }
                        }
                        val chars = CharArray(length)
                        var read = 0
                        while (read < length) {
                            val n = reader.read(chars, read, length - read)
                            if (n < 0) break
                            read += n
                        }
                        receivedBody.set(String(chars))
                        val header = "HTTP/1.1 200 OK\r\nContent-Type: audio/pcm\r\nContent-Length: ${pcmPayload.size}\r\nConnection: close\r\n\r\n"
                        client.getOutputStream().write(header.toByteArray() + pcmPayload)
                    }
                } catch (_: SocketException) {
                }
            }
            override fun close() {
                socket.close()
                worker.join(2_000)
            }
        }
        server.use {
            val collected = ArrayList<Byte>()
            OpenRouterTts.streamPcm(
                text = "Test read aloud",
                apiKey = "sk-or-tts",
                baseUrl = "http://127.0.0.1:${socket.localPort}",
            ) { chunk ->
                chunk.forEach(collected::add)
            }
            assertTrue(receivedPath.get().startsWith("POST /audio/speech "))
            assertEquals("Test read aloud", JSONObject(receivedBody.get()).getString("input"))
            assertArrayEquals(pcmPayload, collected.toByteArray())
        }
    }
}
