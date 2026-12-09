package com.voiceflow.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicInteger

class OpenRouterTranscriptionCatalogTest {
    private val transcriptionModels = fixture("transcription-models.json")
    private val modelList = fixture("models-transcription.json")
    private val base = "https://openrouter.test/api/v1"

    private fun fixture(name: String): String =
        javaClass.classLoader!!.getResource("openrouter/$name")!!.readText()

    private fun cacheFile(): File {
        val dir = Files.createTempDirectory("vf-catalog-").toFile()
        dir.deleteOnExit()
        return File(dir, OpenRouterTranscriptionCatalog.CACHE_FILE)
    }

    private fun online(calls: AtomicInteger = AtomicInteger()): (String) -> String? = { url ->
        calls.incrementAndGet()
        when (url) {
            "$base/audio/transcriptions/models" -> transcriptionModels
            "$base/models?output_modalities=transcription" -> modelList
            else -> null
        }
    }

    private val offline: (String) -> String? = { null }

    private fun parsed() = OpenRouterTranscriptionCatalog.entries(transcriptionModels, modelList).associateBy { it.id }

    @Test
    fun keepsOnlyModelsServedByTheTranscriptionEndpoint() {
        assertEquals(
            setOf(
                "openai/gpt-transcribe",
                "openai/gpt-4o-mini-transcribe",
                "cohere/transcribe-2-nano",
                "microsoft/mai-transcribe-2",
                "google/gemini-3.5-transcribe",
                "fish-audio/transcribe-2-pro:free",
            ),
            parsed().keys,
        )
        assertTrue(modelList.contains("\"openai/gpt-4o-mini\""))
        assertTrue(modelList.contains("\"google/gemini-3.5-flash-tts\""))
    }

    @Test
    fun keytermsComeFromTheTranscriptionCatalogWithTheBuiltInOverride() {
        val models = parsed()
        assertTrue(models.getValue("openai/gpt-transcribe").keyterms)
        assertTrue(models.getValue("microsoft/mai-transcribe-2").keyterms)
        assertFalse(models.getValue("openai/gpt-4o-mini-transcribe").keyterms)
        assertFalse(models.getValue("cohere/transcribe-2-nano").keyterms)
        assertFalse(models.getValue("fish-audio/transcribe-2-pro:free").keyterms)
        assertTrue(transcriptionModels.contains("keyterms"))
    }

    @Test
    fun pricePerMinuteIsDerivedOnlyFromPerSecondAudioPrices() {
        val models = parsed()
        assertEquals(0.0045, models.getValue("openai/gpt-transcribe").dollarsPerMinute!!, 1e-12)
        assertEquals(0.0004998, models.getValue("cohere/transcribe-2-nano").dollarsPerMinute!!, 1e-12)
        assertEquals(0.003, models.getValue("openai/gpt-4o-mini-transcribe").dollarsPerMinute!!, 1e-12)
        assertEquals(0.006, models.getValue("google/gemini-3.5-transcribe").dollarsPerMinute!!, 1e-12)
        assertNull(models.getValue("microsoft/mai-transcribe-2").dollarsPerMinute)
        assertEquals("free", models.getValue("fish-audio/transcribe-2-pro:free").priceLabel)
        assertNull(OpenRouterTranscriptionCatalog.dollarsPerMinute("0.000002", "0.000012"))
        assertNull(OpenRouterTranscriptionCatalog.dollarsPerMinute("0.1", "0"))
        assertNull(OpenRouterTranscriptionCatalog.dollarsPerMinute("-0.0001", "0"))
        assertNull(OpenRouterTranscriptionCatalog.dollarsPerMinute(null, "0"))
        assertEquals(0.006, OpenRouterTranscriptionCatalog.dollarsPerMinute("0.0001", null)!!, 1e-12)
    }

    @Test
    fun priceLabelsMatchTheMac() {
        fun label(dollars: Double?) = TranscriptionModel("a/b", "A", dollars, keyterms = false).priceLabel
        assertEquals("0.6¢ a minute", label(0.006))
        assertEquals("0.3¢ a minute", label(0.003))
        assertEquals("0.02¢ a minute", label(0.0002))
        assertEquals("0.05¢ a minute", label(0.0004998))
        assertEquals("price not published", label(null))
        assertEquals("free", label(0.0))
    }

    @Test
    fun defaultModelLeadsThenNamesInCaseInsensitiveOrder() {
        val catalog = OpenRouterTranscriptionCatalog(cacheFile(), base, online())
        assertTrue(catalog.refreshIfStale(1_000L))
        val names = catalog.models.map { it.name }
        assertEquals("OpenAI: GPT Transcribe", names.first())
        assertEquals(names.drop(1).sortedWith(String.CASE_INSENSITIVE_ORDER), names.drop(1))
        assertEquals(6, names.size)
    }

    @Test
    fun withNoCacheAndNoNetworkTheBuiltInListIsOffered() {
        val catalog = OpenRouterTranscriptionCatalog(cacheFile(), base, offline)
        assertFalse(catalog.refreshIfStale(1_000L))
        assertEquals(
            listOf("openai/gpt-transcribe", "google/gemini-3.5-transcribe", "openai/gpt-4o-mini-transcribe"),
            catalog.models.map { it.id },
        )
        assertFalse(catalog.model("openai/gpt-4o-mini-transcribe").keyterms)
        assertTrue(catalog.model("openai/gpt-transcribe").keyterms)
    }

    @Test
    fun aFailedOrEmptyRefreshKeepsTheCachedListAcrossRestarts() {
        val file = cacheFile()
        assertTrue(OpenRouterTranscriptionCatalog(file, base, online()).refreshIfStale(1_000L))
        val expected = OpenRouterTranscriptionCatalog(file, base, offline).models
        assertEquals(6, expected.size)

        val stale = 1_000L + OpenRouterTranscriptionCatalog.MAX_AGE_MS
        val unreachable = OpenRouterTranscriptionCatalog(file, base, offline)
        assertFalse(unreachable.refreshIfStale(stale))
        assertEquals(expected, unreachable.models)

        val empty = OpenRouterTranscriptionCatalog(file, base) { """{"data":[]}""" }
        assertFalse(empty.refreshIfStale(stale))
        assertEquals(expected, empty.models)

        for (missing in listOf("$base/audio/transcriptions/models", "$base/models?output_modalities=transcription")) {
            val partial = OpenRouterTranscriptionCatalog(file, base) { url -> if (url == missing) null else online()(url) }
            assertFalse(partial.refreshIfStale(stale))
            assertEquals(expected, partial.models)
        }
        assertEquals(expected, OpenRouterTranscriptionCatalog(file, base, offline).models)
    }

    @Test
    fun refreshesAtMostOncePerDay() {
        val calls = AtomicInteger()
        val catalog = OpenRouterTranscriptionCatalog(cacheFile(), base, online(calls))
        assertTrue(catalog.refreshIfStale(1_000L))
        assertFalse(catalog.refreshIfStale(1_000L + OpenRouterTranscriptionCatalog.MAX_AGE_MS - 1))
        assertEquals(2, calls.get())
        assertTrue(catalog.refreshIfStale(1_000L + OpenRouterTranscriptionCatalog.MAX_AGE_MS))
        assertEquals(4, calls.get())
    }

    @Test
    fun aSavedUnknownModelStaysSelectableAndUsable() {
        val catalog = OpenRouterTranscriptionCatalog(cacheFile(), base, offline)
        val custom = catalog.model("acme/custom-stt")
        assertEquals(TranscriptionModel("acme/custom-stt", "acme/custom-stt", null, keyterms = false), custom)
        assertEquals(catalog.models + custom, catalog.choices("acme/custom-stt"))
        assertEquals(catalog.models, catalog.choices("openai/gpt-transcribe"))
        assertEquals(catalog.models, catalog.choices("gpt-transcribe"))
        assertEquals(catalog.models, catalog.choices(""))
        assertEquals("acme/custom-stt", Transcriber.sanitizeModel(DictationProvider.OPENROUTER, "acme/custom-stt"))
        val config = Transcriber.resolveConfig(
            preferredProvider = DictationProvider.OPENROUTER,
            preferredModel = "acme/custom-stt",
            openRouterKey = "sk-or-test-key",
            openAiKey = null,
            vocabulary = listOf("Pantrella"),
            dropFillers = true,
            llmCleanupEnabled = false,
            openRouterModels = catalog.models,
        )!!
        assertEquals("acme/custom-stt", config.model)
        assertFalse(config.sendsKeyterms)
    }
}
