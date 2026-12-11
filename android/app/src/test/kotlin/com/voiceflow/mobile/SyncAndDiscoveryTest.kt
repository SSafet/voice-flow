package com.voiceflow.mobile

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.net.InetAddress
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class SyncAndDiscoveryTest {
    @Test
    fun localSyncDiscoveryCountsDownImmediatelyOnIpv4Resolution() {
        val hosts = CopyOnWriteArraySet<String>()
        val latch = CountDownLatch(1)
        val ipv6 = InetAddress.getByName("fe80::1")
        val ipv4 = InetAddress.getByName("192.168.1.42")

        assertEquals(0, LocalSyncDiscovery.recordResolvedAddresses(listOf(ipv6), hosts, latch))
        assertEquals(1L, latch.count)
        assertTrue(hosts.isEmpty())

        val startedNs = System.nanoTime()
        assertEquals(1, LocalSyncDiscovery.recordResolvedAddresses(listOf(ipv6, ipv4), hosts, latch))
        assertTrue(latch.await(2, TimeUnit.SECONDS))
        val elapsedMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startedNs)

        assertTrue("Expected fast latch wake (<200ms), got ${elapsedMs}ms", elapsedMs < 200)
        assertEquals(listOf("192.168.1.42"), hosts.toList())
    }

    @Test
    fun subnetCandidatesSkipsPointToPointVpnAndEnumeratesLan24() {
        assertTrue(LocalSyncDiscovery.subnetCandidates(InetAddress.getByName("10.10.20.2").address, 32).isEmpty())
        val lan = LocalSyncDiscovery.subnetCandidates(InetAddress.getByName("10.10.10.56").address, 24)
        assertEquals(253, lan.size)
        assertTrue("10.10.10.40" in lan)
        assertFalse("10.10.10.56" in lan)
    }

    private class MemorySettings(vararg stored: Pair<String, Any>) : SyncedSettings {
        val values = mutableMapOf(*stored)
        override fun string(name: String) = values[name] as String?
        override fun put(name: String, value: String) { values[name] = value }
        override fun put(name: String, value: Boolean) { values[name] = value }
        override fun put(name: String, value: Float) { values[name] = value }
    }

    private fun macResponse(dictation: String = "openrouter", model: String = "openai/gpt-transcribe") = JSONObject()
        .put("vocabulary", JSONArray(listOf("Pantrella", "FLORA")))
        .put("agent_model", "anthropic/claude-sonnet-5")
        .put("dictation_provider", dictation)
        .put("dictation_model", model)
        .put("dictation_drop_fillers", true)
        .put("speech_provider", "gemini")
        .put("gemini_speech_model", "google/gemini-3.8-flash-tts")
        .put("gemini_speech_voice", "Puck")

    private fun sync(
        response: JSONObject,
        settings: MemorySettings,
        keys: MutableMap<String, String> = mutableMapOf(),
    ) = SyncSettingsApplicator.apply(response, keys::get, { name, key -> keys[name] = key }, settings)

    @Test
    fun aSyncBringsTheMacsKeysAndSettings() {
        val keys = mutableMapOf(Keys.OPENAI to "sk-old-openai", Keys.AGENT to "sk-or-old-key")
        val settings = MemorySettings()
        val served = JSONObject().put("openai", "sk-new-openai").put("agent", "sk-or-rotated-key")

        sync(macResponse(model = "google/gemini-3.5-transcribe").put("keys", served), settings, keys)

        assertEquals(mapOf(Keys.OPENAI to "sk-new-openai", Keys.AGENT to "sk-or-rotated-key"), keys)
        assertEquals("openrouter", settings.values["dictation_provider"])
        assertEquals("google/gemini-3.5-transcribe", settings.values["dictation_model"])
        assertEquals(true, settings.values["dictation_drop_fillers"])
        assertEquals("""["Pantrella","FLORA"]""", settings.values["vocabulary"])
        assertEquals("google/gemini-3.8-flash-tts", settings.values["gemini_speech_model"])
        assertEquals("Puck", settings.values["gemini_speech_voice"])
    }

    @Test
    fun blankServedKeysLeaveThePhonesKeysAlone() {
        val keys = mutableMapOf(Keys.AGENT to "sk-or-keep")
        sync(JSONObject().put("keys", JSONObject().put("agent", "").put("openai", "   ")), MemorySettings(), keys)
        assertEquals(mapOf(Keys.AGENT to "sk-or-keep"), keys)
    }

    @Test
    fun speedAndStyleComeFromTheMac() {
        val settings = MemorySettings()
        sync(macResponse().put("tts_speed", 1.3).put("tts_instructions", "Slow and warm."), settings)
        assertEquals(1.3f, settings.values["tts_speed"])
        assertEquals("Slow and warm.", settings.values["tts_instructions"])
    }

    @Test
    fun aMacWithoutTheNewFieldsLeavesThePhonesSpeedAndStyle() {
        val settings = MemorySettings("tts_speed" to 1.6f, "tts_instructions" to "Mine")
        sync(macResponse(), settings)
        assertEquals(1.6f, settings.values["tts_speed"])
        assertEquals("Mine", settings.values["tts_instructions"])
    }

    @Test
    fun aChoiceMadeOnThePhoneStaysUntilTheMacChangesThatSetting() {
        val settings = MemorySettings()
        sync(macResponse().put("tts_speed", 1.0), settings)
        settings.put("gemini_speech_voice", "Kore")
        settings.put("tts_speed", 1.4f)

        sync(macResponse().put("tts_speed", 1.0), settings)
        assertEquals("Kore", settings.values["gemini_speech_voice"])
        assertEquals(1.4f, settings.values["tts_speed"])

        sync(macResponse().put("tts_speed", 1.2).put("gemini_speech_voice", "Zephyr"), settings)
        assertEquals("Zephyr", settings.values["gemini_speech_voice"])
        assertEquals(1.2f, settings.values["tts_speed"])
    }

    @Test
    fun aProviderOnlyTheMacHasKeepsThePhonesOwnProviderAndModel() {
        for (macOnly in listOf("soniox" to "stt-rt-v6", "local" to "on-device")) {
            val settings = MemorySettings("dictation_provider" to "openai", "dictation_model" to "gpt-4o-mini-transcribe")
            sync(macResponse(macOnly.first, macOnly.second), settings)
            assertEquals("openai", settings.values["dictation_provider"])
            assertEquals("gpt-4o-mini-transcribe", settings.values["dictation_model"])
            assertEquals(macOnly.first, settings.values[SyncSettingsApplicator.MAC_DICTATION_PROVIDER])
        }
    }

    @Test
    fun aFreshPhoneWithASonioxMacDictatesWithOpenRouter() {
        val settings = MemorySettings()
        sync(macResponse("soniox", "stt-rt-v6"), settings)
        val config = Transcriber.resolveConfig(
            preferredProvider = DictationProvider.parse(settings.string("dictation_provider")),
            preferredModel = settings.string("dictation_model"),
            openRouterKey = "sk-or-key", openAiKey = null, vocabulary = emptyList(),
            dropFillers = true, llmCleanupEnabled = false, openRouterModels = OpenRouterTranscriptionCatalog.builtIn,
        )!!
        assertEquals(DictationProvider.OPENROUTER, config.provider)
        assertEquals("openai/gpt-transcribe", config.model)
    }
}
