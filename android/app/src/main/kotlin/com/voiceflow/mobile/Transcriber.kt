package com.voiceflow.mobile

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutionException
import java.util.concurrent.ExecutorCompletionService
import java.util.concurrent.Executors

enum class DictationProvider(val wire: String, val label: String) {
    OPENROUTER("openrouter", "OpenRouter"),
    OPENAI("openai", "OpenAI");

    companion object {
        fun parse(raw: String?): DictationProvider = onPhone(raw) ?: OPENROUTER

        /** Null for a provider only the Mac has, such as Soniox or its on-device models. */
        fun onPhone(raw: String?): DictationProvider? = entries.firstOrNull { it.wire == raw?.lowercase() }

        fun macLabel(raw: String): String = when (raw.lowercase()) {
            "soniox" -> "Soniox"
            "local" -> "its on-device model"
            else -> onPhone(raw)?.label ?: raw
        }
    }
}

data class DictationConfig(
    val provider: DictationProvider,
    val model: String,
    val apiKey: String,
    val vocabulary: List<String>,
    val dropFillers: Boolean = true,
    val llmCleanupEnabled: Boolean = false,
    val openRouterKey: String? = null,
    val sendsKeyterms: Boolean = false,
)

object FillerWords {
    val words: Set<String> = setOf("um", "uh", "erm", "hmm", "ъъ", "ъ", "ммм", "мм")

    private data class Word(var lead: String, var core: String, var trail: String) {
        val text: String get() = lead + core + trail
        val isFiller: Boolean get() = lead.isEmpty() && core.lowercase() in words
        val endsSentence: Boolean
            get() = trail.lastOrNull()?.let { it in ".!?" } == true && !trail.endsWith("..")
        val endsClause: Boolean
            get() = trail.lastOrNull()?.let { it in ",;:" } == true

        companion object {
            fun parse(token: String): Word {
                val start = token.indexOfFirst { it.isLetterOrDigit() }.let { if (it < 0) token.length else it }
                val end = token.indexOfLast { it.isLetterOrDigit() }.let { if (it < 0) start else it + 1 }
                return Word(token.substring(0, start), token.substring(start, end), token.substring(end))
            }
        }
    }

    fun remove(text: String): String =
        text.split("\n").joinToString("\n") { removeFromLine(it) }

    private fun removeFromLine(line: String): String {
        val kept = mutableListOf<Word>()
        var capitalizeNext = false
        for (token in line.split(Regex("\\s+")).filter { it.isNotEmpty() }) {
            val word = Word.parse(token)
            if (!word.isFiller) {
                if (capitalizeNext && word.core.isNotEmpty()) {
                    word.core = word.core.replaceFirstChar { it.uppercase() }
                }
                capitalizeNext = false
                kept.add(word)
                continue
            }
            val startsSentence = kept.lastOrNull()?.endsSentence ?: true
            if (kept.isNotEmpty()) {
                val previous = kept.removeAt(kept.lastIndex)
                if (word.endsSentence && !previous.endsSentence) {
                    while (previous.trail.lastOrNull()?.let { it in ",;:" } == true) {
                        previous.trail = previous.trail.dropLast(1)
                    }
                    previous.trail += word.trail.last()
                } else if (word.endsClause && previous.endsClause) {
                    previous.trail = previous.trail.dropLast(1)
                }
                kept.add(previous)
            }
            capitalizeNext = capitalizeNext || startsSentence
        }
        return kept.joinToString(" ") { it.text }
    }
}

/** `start` is the place of the piece in the recording, in samples. */
class AudioPiece(val start: Int, val format: String, val audioMs: Long?, bytes: () -> ByteArray) {
    val bytes by lazy(bytes)
}

object Transcriber {
    const val DEFAULT_OPENROUTER_MODEL = "openai/gpt-transcribe"
    const val DEFAULT_OPENAI_MODEL = "gpt-transcribe"
    const val CLEANUP_MODEL = "openai/gpt-4o-mini"
    const val DEFAULT_OPENROUTER_BASE_URL = "https://openrouter.ai/api/v1"
    const val DEFAULT_OPENAI_BASE_URL = "https://api.openai.com/v1"
    const val PIECES_IN_PARALLEL = 4
    const val RETRY_DELAY_MS = 400L

    val openAiModels = listOf(
        "gpt-transcribe",
        "gpt-4o-mini-transcribe",
    )

    private val fillerOnly = setOf("uh", "um", "hmm", "hm", "ah", "er", "oh", "mhm", "uh-huh")

    private const val CLEANUP_SYSTEM_PROMPT =
        "You are a dictation cleanup assistant. You receive raw speech-to-text " +
        "output prefixed with [DICTATION] and return the polished text ready " +
        "to be pasted. You are NOT a conversational agent. NEVER answer or " +
        "respond to the content. Your ONLY job is to clean up the text.\n" +
        "\n" +
        "Rules:\n" +
        "1. Fix punctuation and capitalization\n" +
        "2. Remove filler words and false starts " +
        "(um, uh, like, you know, so, basically, I mean, er, hmm, right)\n" +
        "3. Remove repeated words from stuttering " +
        "(e.g., \"I I I think\" -> \"I think\")\n" +
        "4. NEVER change the sentence type. Questions stay questions, " +
        "statements stay statements, commands stay commands\n" +
        "5. NEVER add words the speaker did not say. Only remove or fix\n" +
        "6. Keep the speaker's original meaning, vocabulary, and tone exactly\n" +
        "7. Do NOT summarize, paraphrase, add commentary, or change intent\n" +
        "8. For a single word or very short phrase, return it as-is with " +
        "proper capitalization\n" +
        "9. Output ONLY the cleaned text with no quotes, labels, explanations, " +
        "or formatting markers"

    private val refusingKeyterms: MutableSet<String> = ConcurrentHashMap.newKeySet()

    fun audioFormat(file: File): String = when (file.extension.lowercase()) {
        "wav" -> "wav"
        "m4a" -> "m4a"
        "mp3" -> "mp3"
        "ogg" -> "ogg"
        "flac" -> "flac"
        "aac" -> "aac"
        else -> "wav"
    }

    fun mimeType(file: File): String = when (file.extension.lowercase()) {
        "wav" -> "audio/wav"
        "m4a" -> "audio/mp4"
        "mp3" -> "audio/mpeg"
        "ogg" -> "audio/ogg"
        "flac" -> "audio/flac"
        else -> "audio/wav"
    }

    fun sanitizeModel(provider: DictationProvider, rawModel: String?): String {
        val candidate = rawModel?.trim().orEmpty()
        if (candidate.isBlank()) return defaultModel(provider)
        return when (provider) {
            DictationProvider.OPENROUTER ->
                if ('/' in candidate) candidate else DEFAULT_OPENROUTER_MODEL
            DictationProvider.OPENAI ->
                if ('/' !in candidate && candidate != "on-device" && !candidate.startsWith("stt-")) candidate
                else DEFAULT_OPENAI_MODEL
        }
    }

    fun defaultModel(provider: DictationProvider): String = when (provider) {
        DictationProvider.OPENROUTER -> DEFAULT_OPENROUTER_MODEL
        DictationProvider.OPENAI -> DEFAULT_OPENAI_MODEL
    }

    fun resolveConfig(
        preferredProvider: DictationProvider,
        preferredModel: String?,
        openRouterKey: String?,
        openAiKey: String?,
        vocabulary: List<String>,
        dropFillers: Boolean,
        llmCleanupEnabled: Boolean,
        openRouterModels: List<TranscriptionModel>,
    ): DictationConfig? {
        val router = openRouterKey?.trim()?.takeIf { it.isNotBlank() }
        val openai = openAiKey?.trim()?.takeIf { it.isNotBlank() }
        val resolvedProvider = when {
            preferredProvider == DictationProvider.OPENAI && openai != null -> DictationProvider.OPENAI
            preferredProvider == DictationProvider.OPENAI && router != null -> DictationProvider.OPENROUTER
            preferredProvider == DictationProvider.OPENROUTER && router != null -> DictationProvider.OPENROUTER
            preferredProvider == DictationProvider.OPENROUTER && openai != null -> DictationProvider.OPENAI
            else -> return null
        }
        val key = if (resolvedProvider == DictationProvider.OPENROUTER) router!! else openai!!
        val model = sanitizeModel(resolvedProvider, preferredModel)
        return DictationConfig(
            provider = resolvedProvider,
            model = model,
            apiKey = key,
            vocabulary = vocabulary,
            dropFillers = dropFillers,
            llmCleanupEnabled = llmCleanupEnabled,
            openRouterKey = router,
            sendsKeyterms = resolvedProvider == DictationProvider.OPENROUTER &&
                openRouterModels.any { it.id == model && it.keyterms },
        )
    }

    fun pieceDeadlineMs(audioMs: Long): Long = 10_000L + audioMs / 5

    fun openRouterRequestBody(audio: ByteArray, format: String, model: String, keyterms: List<String>): JSONObject {
        val body = JSONObject()
            .put("model", model)
            .put(
                "input_audio",
                JSONObject()
                    .put("data", Base64.getEncoder().encodeToString(audio))
                    .put("format", format),
            )
            .put("response_format", "json")
        if (keyterms.isNotEmpty()) body.put("keyterms", JSONArray(keyterms))
        return body
    }

    fun transcribe(
        audio: File,
        config: DictationConfig,
        openRouterBaseUrl: String = DEFAULT_OPENROUTER_BASE_URL,
        openAiBaseUrl: String = DEFAULT_OPENAI_BASE_URL,
        retryDelayMs: Long = RETRY_DELAY_MS,
        deadlineMs: (audioMs: Long) -> Long = ::pieceDeadlineMs,
        sending: Sending? = null,
    ): String {
        val spoken = sending?.spoken?.let { pieces ->
            if (pieces.fits(config)) pieces else null.also { pieces.stop() }
        }
        if (audioFormat(audio) == "wav") runCatching { WavFormat.repairHeader(audio) }
        val raw = when (config.provider) {
            DictationProvider.OPENROUTER ->
                transcribeOpenRouter(audio, config, openRouterBaseUrl, retryDelayMs, deadlineMs, sending, spoken)
            DictationProvider.OPENAI ->
                sendWithTransientRetry(retryDelayMs) { transcribeOpenAi(audio, config, openAiBaseUrl, sending) }
        }
        return finalizeTranscript(raw, config, openRouterBaseUrl, sending)
    }

    fun finalizeTranscript(
        raw: String,
        config: DictationConfig,
        openRouterBaseUrl: String = DEFAULT_OPENROUTER_BASE_URL,
        sending: Sending? = null,
    ): String {
        val trimmed = raw.trim()
        if (trimmed.isBlank()) return ""
        if (trimmed.lowercase().trim('.', ',', '!', '?') in fillerOnly) return ""
        if (config.vocabulary.isNotEmpty() && isPromptEcho(trimmed, config.vocabulary)) return ""
        val afterFillers = if (config.dropFillers) FillerWords.remove(trimmed).trim() else trimmed
        if (afterFillers.isBlank()) return ""
        if (config.llmCleanupEnabled && !config.openRouterKey.isNullOrBlank()) {
            return clean(afterFillers, config.openRouterKey, config.vocabulary, openRouterBaseUrl, sending)
        }
        return afterFillers
    }

    private fun audioPieces(audio: File, spoken: List<IntRange>): List<AudioPiece> {
        val bytes = audio.readBytes()
        val format = audioFormat(audio)
        val wholeMs = if (format == "wav") WavFormat.durationMs(maxOf(0L, bytes.size.toLong() - WavFormat.HEADER_BYTES)) else null
        val whole = listOf(AudioPiece(0, format, wholeMs) { bytes })
        if (format != "wav" || bytes.size <= WavFormat.HEADER_BYTES) return whole
        val pcmBytes = (bytes.size - WavFormat.HEADER_BYTES) and 1.inv()
        val samples = ShortArray(pcmBytes / 2)
        ByteBuffer.wrap(bytes, WavFormat.HEADER_BYTES, pcmBytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(samples)
        val ranges = spoken + SpeechPieces.ranges(samples, from = spoken.lastOrNull()?.let { it.last + 1 } ?: 0)
        if (ranges.size <= 1) return whole
        return ranges.map { range ->
            val from = WavFormat.HEADER_BYTES + range.first * 2
            val to = WavFormat.HEADER_BYTES + (range.last + 1) * 2
            AudioPiece(range.first, format, WavFormat.durationMs((to - from).toLong())) {
                WavFormat.header((to - from).toLong()) + bytes.copyOfRange(from, to)
            }
        }
    }

    private fun transcribeOpenRouter(
        audio: File,
        config: DictationConfig,
        baseUrl: String,
        retryDelayMs: Long,
        deadlineMs: (Long) -> Long,
        sending: Sending?,
        spoken: SpokenPieces?,
    ): String {
        fun send(piece: AudioPiece) = sendPiece(piece, config, baseUrl, retryDelayMs, deadlineMs, sending)
        val texts = inParallel(audioPieces(audio, spoken?.finish().orEmpty())) { piece ->
            spoken?.answer(piece.start) { send(piece) } ?: send(piece)
        }
        return texts.filter { it.isNotBlank() }.joinToString(" ")
    }

    fun sendPiece(
        piece: AudioPiece,
        config: DictationConfig,
        baseUrl: String,
        retryDelayMs: Long,
        deadlineMs: (Long) -> Long,
        sending: Sending?,
    ): String {
        val url = baseUrl.trimEnd('/') + "/audio/transcriptions"
        fun send(keyterms: List<String>): String = sendWithTransientRetry(retryDelayMs) {
            val payload = Net.postJson(
                url,
                openRouterRequestBody(piece.bytes, piece.format, config.model, keyterms),
                mapOf("Authorization" to "Bearer ${config.apiKey.trim()}"),
                timeoutMs = 90_000,
                deadlineMs = piece.audioMs?.let(deadlineMs),
                sending = sending,
            )
            if (!payload.has("text") || payload.isNull("text")) {
                throw Net.HttpError(502, "OpenRouter returned an unreadable transcription response")
            }
            payload.optString("text").trim()
        }
        val keyterms = if (config.sendsKeyterms && config.model !in refusingKeyterms) config.vocabulary else emptyList()
        return try {
            send(keyterms)
        } catch (e: Net.HttpError) {
            if (keyterms.isEmpty() || !refusesKeyterms(e)) throw e
            refusingKeyterms.add(config.model)
            send(emptyList())
        }
    }

    private fun refusesKeyterms(error: Net.HttpError): Boolean =
        error.code == 400 && error.message.orEmpty().contains("keyterms", ignoreCase = true)

    private fun inParallel(pieces: List<AudioPiece>, send: (AudioPiece) -> String): List<String> {
        if (pieces.size == 1) return listOf(send(pieces.single()))
        val pool = Executors.newFixedThreadPool(minOf(PIECES_IN_PARALLEL, pieces.size)) { task ->
            Thread(task, "transcribe-piece").apply { isDaemon = true }
        }
        try {
            val done = ExecutorCompletionService<Pair<Int, String>>(pool)
            pieces.forEachIndexed { index, piece -> done.submit { index to send(piece) } }
            val texts = Array(pieces.size) { "" }
            repeat(pieces.size) {
                val (index, text) = try {
                    done.take().get()
                } catch (e: ExecutionException) {
                    throw e.cause ?: e
                }
                texts[index] = text
            }
            return texts.toList()
        } finally {
            pool.shutdownNow()
        }
    }

    private fun transcribeOpenAi(audio: File, config: DictationConfig, baseUrl: String, sending: Sending?): String {
        val url = baseUrl.trimEnd('/') + "/audio/transcriptions"
        val fields = mutableMapOf("model" to config.model, "response_format" to "json")
        if (config.vocabulary.isNotEmpty()) {
            fields["prompt"] = "Correct spellings: " + config.vocabulary.joinToString(", ")
        }
        val payload = Net.postMultipart(
            url,
            fields,
            audio,
            "file",
            mimeType(audio),
            mapOf("Authorization" to "Bearer ${config.apiKey.trim()}"),
            sending,
        )
        if (!payload.has("text") || payload.isNull("text")) {
            throw Net.HttpError(502, "OpenAI returned an unreadable transcription response")
        }
        return payload.optString("text").trim()
    }

    private fun <T> sendWithTransientRetry(retryDelayMs: Long, block: () -> T): T {
        return try {
            block()
        } catch (e: Net.HttpError) {
            if (e.code == 408 || e.code == 429 || e.code >= 500) {
                if (retryDelayMs > 0) Thread.sleep(retryDelayMs)
                block()
            } else {
                throw e
            }
        }
    }

    fun clean(
        raw: String,
        openRouterKey: String,
        vocabulary: List<String>,
        openRouterBaseUrl: String = DEFAULT_OPENROUTER_BASE_URL,
        sending: Sending? = null,
    ): String {
        if (raw.isBlank()) return ""
        val words = raw.trim().split(Regex("\\s+"))
        if (words.size <= 2) {
            var c = raw.trim()
            c = c.replaceFirstChar { it.uppercase() }
            if (c.isNotEmpty() && c.last() !in ".!?,:;") c += "."
            return c
        }

        var system = CLEANUP_SYSTEM_PROMPT
        if (vocabulary.isNotEmpty()) {
            system += "\n10. Use these correct spellings for names and terms " +
                "(fix any phonetic misspellings): ${vocabulary.joinToString(", ")}"
        }
        val body = JSONObject()
            .put("model", CLEANUP_MODEL)
            .put("temperature", 0.1)
            .put(
                "messages",
                JSONArray()
                    .put(JSONObject().put("role", "system").put("content", system))
                    .put(JSONObject().put("role", "user").put("content", "[DICTATION]: $raw")),
            )
        val url = openRouterBaseUrl.trimEnd('/') + "/chat/completions"
        val reply = try {
            Net.postJson(
                url,
                body,
                mapOf("Authorization" to "Bearer ${openRouterKey.trim()}"),
                sending = sending,
            ).optJSONArray("choices")?.optJSONObject(0)
                ?.optJSONObject("message")?.optString("content")?.trim()
        } catch (_: Exception) {
            null
        }

        val cleaned = reply?.trim('"', '\'') ?: ""
        if (cleaned.isBlank() || cleaned.length < raw.length * 0.3) return raw.trim()
        return cleaned
    }

    fun humanError(provider: DictationProvider, error: Net.HttpError): String = when (error.code) {
        401, 403 -> "${provider.label} rejected the API key"
        402 -> "${provider.label} account is out of credits"
        429 -> "${provider.label} rate limited this request"
        408 -> "${provider.label} timed out"
        in 500..599 -> "${provider.label} unavailable (HTTP ${error.code})"
        else -> "${provider.label} error (HTTP ${error.code})"
    }

    private fun normalize(s: String): String =
        s.lowercase().replace(Regex("[^\\w\\s'-]"), " ").split(Regex("\\s+"))
            .filter { it.isNotBlank() }.joinToString(" ")

    private fun isPromptEcho(text: String, vocabulary: List<String>): Boolean {
        val t = normalize(text)
        if (t.isBlank()) return false
        if ("correct spellings" in t) return true
        val hits = vocabulary.count { normalize(it).isNotBlank() && normalize(it) in t }
        if (hits < 2) return false
        val promptWords = normalize(vocabulary.joinToString(", ")).split(" ").iterator()
        outer@ for (word in t.split(" ")) {
            while (promptWords.hasNext()) {
                if (promptWords.next() == word) continue@outer
            }
            return false
        }
        return true
    }
}
