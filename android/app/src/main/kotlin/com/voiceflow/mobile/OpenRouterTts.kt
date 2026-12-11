package com.voiceflow.mobile

import org.json.JSONObject
import java.net.HttpURLConnection

object OpenRouterTts {
    const val DEFAULT_BASE_URL = "https://openrouter.ai/api/v1"
    const val DEFAULT_MODEL = "google/gemini-3.8-flash-tts"
    const val DEFAULT_VOICE = "Kore"
    const val SAMPLE_RATE = 24_000

    fun requestBody(
        text: String,
        model: String = DEFAULT_MODEL,
        voice: String = DEFAULT_VOICE,
        instructions: String = "",
    ): JSONObject {
        val body = JSONObject()
            .put("model", model.ifBlank { DEFAULT_MODEL })
            .put("input", text)
            .put("voice", voice.ifBlank { DEFAULT_VOICE })
            .put("response_format", "pcm")
            .put("stream_format", "audio")
        if (instructions.isNotBlank()) body.put("instructions", instructions)
        return body
    }

    fun frameEvenPcm(carry: ByteArray, chunk: ByteArray, length: Int): Pair<ByteArray, ByteArray> {
        val total = carry.size + length
        val whole = total - (total % 2)
        if (whole == 0) {
            val nextCarry = ByteArray(total)
            System.arraycopy(carry, 0, nextCarry, 0, carry.size)
            System.arraycopy(chunk, 0, nextCarry, carry.size, length)
            return Pair(ByteArray(0), nextCarry)
        }
        val playable = ByteArray(whole)
        val fromCarry = minOf(carry.size, whole)
        if (fromCarry > 0) System.arraycopy(carry, 0, playable, 0, fromCarry)
        val fromChunk = whole - fromCarry
        if (fromChunk > 0) System.arraycopy(chunk, 0, playable, fromCarry, fromChunk)
        val remainder = total - whole
        val nextCarry = if (remainder > 0) {
            ByteArray(remainder).also { dst ->
                System.arraycopy(chunk, fromChunk, dst, 0, remainder)
            }
        } else {
            ByteArray(0)
        }
        return Pair(playable, nextCarry)
    }

    fun streamPcm(
        text: String,
        apiKey: String,
        model: String = DEFAULT_MODEL,
        voice: String = DEFAULT_VOICE,
        instructions: String = "",
        baseUrl: String = DEFAULT_BASE_URL,
        isCancelled: () -> Boolean = { false },
        onConnection: (HttpURLConnection) -> Unit = {},
        onPcm: (ByteArray) -> Unit,
    ) {
        val url = baseUrl.trimEnd('/') + "/audio/speech"
        val body = requestBody(text, model, voice, instructions)
        Net.postJsonForAudioStream(
            url = url,
            body = body,
            headers = mapOf("Authorization" to "Bearer ${apiKey.trim()}"),
            timeoutMs = 10_000,
            connectTimeoutMs = 8_000,
            onConnection = onConnection,
        ) { stream ->
            val buf = ByteArray(4_096)
            var carry = ByteArray(0)
            while (!isCancelled()) {
                val read = stream.read(buf)
                if (read <= 0) break
                val (playable, nextCarry) = frameEvenPcm(carry, buf, read)
                carry = nextCarry
                if (playable.isNotEmpty() && !isCancelled()) {
                    onPcm(playable)
                }
            }
        }
    }
}
