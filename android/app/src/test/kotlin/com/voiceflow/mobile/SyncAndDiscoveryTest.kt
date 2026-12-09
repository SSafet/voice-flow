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

    @Test
    fun syncSettingsApplicatorAdoptsRotatedKeysAndMapsMacParity() {
        val storedKeys = mutableMapOf(
            Keys.OPENAI to "sk-old-openai",
            Keys.AGENT to "sk-or-old-key",
        )
        val storedStrings = mutableMapOf<String, String>()
        val storedBools = mutableMapOf<String, Boolean>()

        val response = JSONObject()
            .put("keys", JSONObject().put("openai", "sk-new-openai").put("agent", "sk-or-rotated-key"))
            .put("vocabulary", JSONArray(listOf("Pantrella", "FLORA")))
            .put("agent_model", "anthropic/claude-sonnet-5")
            .put("dictation_provider", "soniox")
            .put("dictation_model", "stt-rt-v6")
            .put("dictation_drop_fillers", true)
            .put("speech_provider", "gemini")
            .put("gemini_speech_model", "google/gemini-3.8-flash-tts")
            .put("gemini_speech_voice", "Puck")

        SyncSettingsApplicator.apply(
            response = response,
            readKey = { storedKeys[it] },
            saveKey = { k, v -> storedKeys[k] = v },
            putString = { k, v -> storedStrings[k] = v },
            putBoolean = { k, v -> storedBools[k] = v },
        )

        assertEquals("sk-new-openai", storedKeys[Keys.OPENAI])
        assertEquals("sk-or-rotated-key", storedKeys[Keys.AGENT])
        assertEquals("openrouter", storedStrings["dictation_provider"])
        assertEquals("openai/gpt-transcribe", storedStrings["dictation_model"])
        assertEquals(true, storedBools["dictation_drop_fillers"])
        assertEquals("google/gemini-3.8-flash-tts", storedStrings["gemini_speech_model"])
        assertEquals("Puck", storedStrings["gemini_speech_voice"])
    }

    @Test
    fun syncSettingsApplicatorDoesNotWipeExistingKeysWhenBlankServed() {
        val storedKeys = mutableMapOf(Keys.AGENT to "sk-or-keep")
        val response = JSONObject().put("keys", JSONObject().put("agent", "").put("openai", "   "))

        SyncSettingsApplicator.apply(
            response = response,
            readKey = { storedKeys[it] },
            saveKey = { k, v -> storedKeys[k] = v },
            putString = { _, _ -> },
            putBoolean = { _, _ -> },
        )

        assertEquals("sk-or-keep", storedKeys[Keys.AGENT])
    }
}
