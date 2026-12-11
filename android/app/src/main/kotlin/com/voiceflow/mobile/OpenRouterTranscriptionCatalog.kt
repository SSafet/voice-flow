package com.voiceflow.mobile

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

data class TranscriptionModel(
    val id: String,
    val name: String,
    val dollarsPerMinute: Double?,
    val keyterms: Boolean,
) {
    val priceLabel: String get() = priceLabel(dollarsPerMinute)
}

fun priceLabel(dollarsPerMinute: Double?): String {
    val dollars = dollarsPerMinute ?: return "price not published"
    if (dollars == 0.0) return "free"
    val cents = dollars * 100
    return String.format(Locale.US, if (cents < 0.1) "%.2f¢ a minute" else "%.1f¢ a minute", cents)
}

class OpenRouterTranscriptionCatalog(
    private val cacheFile: File,
    private val baseUrl: String = Transcriber.DEFAULT_OPENROUTER_BASE_URL,
    private val get: (String) -> String? = { Net.getTextOrNull(it, timeoutMs = 10_000) },
) {
    private class Cache(val fetchedAt: Long, val entries: List<TranscriptionModel>)

    private val refreshing = AtomicBoolean(false)

    @Volatile
    private var fetchedAt: Long?

    @Volatile
    var models: List<TranscriptionModel>
        private set

    init {
        val cache = readCache()
        fetchedAt = cache?.fetchedAt
        models = ordered(cache?.entries.orEmpty())
    }

    fun model(id: String): TranscriptionModel = models.firstOrNull { it.id == id } ?: custom(id)

    fun choices(including: String): List<TranscriptionModel> =
        if ('/' !in including || models.any { it.id == including }) models else models + custom(including)

    fun refreshIfStale(nowMs: Long = System.currentTimeMillis()): Boolean {
        if (fetchedAt?.let { nowMs - it < MAX_AGE_MS } == true) return false
        if (!refreshing.compareAndSet(false, true)) return false
        try {
            val base = baseUrl.trimEnd('/')
            val transcription = get("$base/audio/transcriptions/models")
            val listed = get("$base/models?output_modalities=transcription")
            if (transcription == null || listed == null) return false
            val found = entries(transcription, listed)
            if (found.isEmpty()) return false
            writeCache(Cache(nowMs, found))
            fetchedAt = nowMs
            models = ordered(found)
            return true
        } finally {
            refreshing.set(false)
        }
    }

    private fun readCache(): Cache? = runCatching {
        val json = JSONObject(cacheFile.readText())
        val rows = json.getJSONArray("entries")
        Cache(json.getLong("fetchedAt"), List(rows.length()) { index ->
            val row = rows.getJSONObject(index)
            TranscriptionModel(
                id = row.getString("id"),
                name = row.getString("name"),
                dollarsPerMinute = if (row.isNull("dollarsPerMinute")) null else row.getDouble("dollarsPerMinute"),
                keyterms = row.getBoolean("keyterms"),
            )
        })
    }.getOrNull()

    private fun writeCache(cache: Cache) {
        val rows = JSONArray(cache.entries.map { entry ->
            JSONObject()
                .put("id", entry.id)
                .put("name", entry.name)
                .put("dollarsPerMinute", entry.dollarsPerMinute ?: JSONObject.NULL)
                .put("keyterms", entry.keyterms)
        })
        val staged = File(cacheFile.parentFile, cacheFile.name + ".tmp")
        runCatching {
            cacheFile.parentFile?.mkdirs()
            staged.writeText(JSONObject().put("fetchedAt", cache.fetchedAt).put("entries", rows).toString())
            if (!staged.renameTo(cacheFile)) staged.delete()
        }
    }

    companion object {
        const val ENDPOINT = "/api/v1/audio/transcriptions"
        const val MAX_AGE_MS = 24L * 3600 * 1000
        const val CACHE_FILE = "openrouter-transcription-models.json"

        val builtIn = listOf(
            TranscriptionModel("openai/gpt-transcribe", "OpenAI: GPT Transcribe", 0.0045, keyterms = true),
            TranscriptionModel("openai/gpt-4o-mini-transcribe", "OpenAI: GPT-4o mini Transcribe", 0.003, keyterms = false),
            TranscriptionModel("google/gemini-3.5-transcribe", "Google: Gemini 3.5 Transcribe", 0.006, keyterms = true),
        )

        @Volatile
        private var shared: OpenRouterTranscriptionCatalog? = null

        fun shared(context: Context): OpenRouterTranscriptionCatalog = shared ?: synchronized(this) {
            shared ?: OpenRouterTranscriptionCatalog(File(context.applicationContext.filesDir, CACHE_FILE), OpenRouterEndpoint.base(context))
                .also { shared = it }
        }

        fun custom(id: String) = TranscriptionModel(id, id, null, keyterms = false)

        fun ordered(entries: List<TranscriptionModel>): List<TranscriptionModel> =
            entries.ifEmpty { builtIn }.sortedWith(
                compareBy<TranscriptionModel> { it.id != Transcriber.DEFAULT_OPENROUTER_MODEL }
                    .thenBy(String.CASE_INSENSITIVE_ORDER) { it.name },
            )

        fun entries(transcriptionCatalog: String?, modelList: String?): List<TranscriptionModel> {
            val transcribing = rows(transcriptionCatalog)
            val listed = rows(modelList).filter { row ->
                val endpoints = row.optJSONArray("endpoints") ?: return@filter false
                (0 until endpoints.length()).any { endpoints.opt(it) == ENDPOINT }
            }
            val listedById = listed.groupBy { it.getString("id") }.mapValues { it.value.first() }
            val transcribingById = transcribing.groupBy { it.getString("id") }.mapValues { it.value.first() }
            val known = builtIn.associateBy { it.id }
            return (transcribing + listed).map { it.getString("id") }.distinct().map { id ->
                val declared = transcribingById[id]?.let(::declaresKeyterms) == true
                val pricing = (listedById[id] ?: transcribingById[id])?.optJSONObject("pricing")
                val name = transcribingById[id]?.optNonBlank("name") ?: listedById[id]?.optNonBlank("name") ?: id
                TranscriptionModel(
                    id = id,
                    name = name,
                    dollarsPerMinute = dollarsPerMinute(pricing?.optNonBlank("prompt"), pricing?.optNonBlank("completion"))
                        ?: known[id]?.dollarsPerMinute,
                    keyterms = declared && known[id]?.keyterms != false,
                )
            }
        }

        fun dollarsPerMinute(prompt: String?, completion: String?): Double? {
            val perSecond = prompt?.toDoubleOrNull() ?: return null
            if ((completion ?: "0").toDoubleOrNull() != 0.0 || perSecond !in 0.0..0.01) return null
            return perSecond * 60
        }

        private fun rows(json: String?): List<JSONObject> {
            val data = json?.let { runCatching { JSONObject(it).optJSONArray("data") }.getOrNull() } ?: return emptyList()
            return (0 until data.length()).mapNotNull { index ->
                data.optJSONObject(index)?.takeIf { it.optNonBlank("id") != null }
            }
        }

        private fun declaresKeyterms(row: JSONObject): Boolean {
            val outputs = row.optJSONArray("output_modalities") ?: return false
            val transcription = (0 until outputs.length()).mapNotNull { outputs.optJSONObject(it) }
                .firstOrNull { it.optString("type") == "transcription" } ?: return false
            return transcription.optJSONObject("supported_parameters")?.has("keyterms") == true
        }

        private fun JSONObject.optNonBlank(key: String): String? =
            if (isNull(key)) null else optString(key).takeIf { it.isNotBlank() }
    }
}
