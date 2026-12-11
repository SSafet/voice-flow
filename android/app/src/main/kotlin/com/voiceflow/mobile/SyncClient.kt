package com.voiceflow.mobile

import android.content.Context
import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject

/** The preferences that local sync may change. */
interface SyncedSettings {
    fun string(name: String): String?
    fun put(name: String, value: String)
    fun put(name: String, value: Boolean)
    fun put(name: String, value: Float)
}

class PreferenceSettings(private val prefs: SharedPreferences, private val edit: SharedPreferences.Editor) : SyncedSettings {
    override fun string(name: String): String? = prefs.getString(name, null)
    override fun put(name: String, value: String) { edit.putString(name, value) }
    override fun put(name: String, value: Boolean) { edit.putBoolean(name, value) }
    override fun put(name: String, value: Float) { edit.putFloat(name, value) }
}

/**
 * Takes over the Mac's settings. A setting is adopted when the Mac's value changed since the last sync, so a choice
 * made on the phone stays until the Mac changes the same setting.
 */
object SyncSettingsApplicator {
    const val MAC_DICTATION_PROVIDER = "mac_dictation_provider"
    const val MAC_SPEECH_PROVIDER = "mac_speech_provider"
    private const val SEEN = "mac_seen."

    fun apply(
        response: JSONObject,
        readKey: (String) -> String?,
        saveKey: (String, String) -> Unit,
        settings: SyncedSettings,
    ) {
        response.optJSONObject("keys")?.let { served ->
            for ((field, name) in listOf("openai" to Keys.OPENAI, "agent" to Keys.AGENT)) {
                val key = served.optString(field).trim()
                if (key.isNotBlank() && readKey(name) != key) saveKey(name, key)
            }
        }

        fun adopt(name: String, served: String, change: () -> Unit) {
            if (settings.string(SEEN + name) == served) return
            settings.put(SEEN + name, served)
            change()
        }
        fun adoptText(name: String) {
            val served = response.optString(name).trim()
            if (served.isNotBlank()) adopt(name, served) { settings.put(name, served) }
        }
        fun adoptSwitch(name: String) {
            if (!response.has(name)) return
            val served = response.optBoolean(name, true)
            adopt(name, served.toString()) { settings.put(name, served) }
        }

        response.optJSONArray("vocabulary")?.toString()?.let { served ->
            adopt("vocabulary", served) { settings.put("vocabulary", served) }
        }
        adoptText("agent_model")
        adoptSwitch("cleanup_enabled")
        adoptSwitch("dictation_drop_fillers")
        adoptText(SpeechSettings.MODEL)
        adoptText(SpeechSettings.VOICE)
        adoptText(SpeechSettings.INSTRUCTIONS)
        val speed = response.optDouble(SpeechSettings.SPEED)
        if (!speed.isNaN()) {
            adopt(SpeechSettings.SPEED, speed.toString()) {
                settings.put(SpeechSettings.SPEED, SpeechSettings.clampSpeed(speed.toFloat()))
            }
        }
        response.optString("speech_provider").trim().takeIf { it.isNotBlank() }
            ?.let { settings.put(MAC_SPEECH_PROVIDER, it) }

        val provider = response.optString("dictation_provider").trim()
        if (provider.isBlank()) return
        settings.put(MAC_DICTATION_PROVIDER, provider)
        val model = response.optString("dictation_model").trim()
        adopt("dictation", "$provider|$model") {
            // The phone has no Soniox and no on-device model, so it keeps its own provider, or takes the default one.
            val onPhone = DictationProvider.onPhone(provider)
            val chosen = onPhone ?: DictationProvider.parse(settings.string("dictation_provider"))
            settings.put("dictation_provider", chosen.wire)
            val chosenModel = if (onPhone == null) settings.string("dictation_model") else model
            if (onPhone == null || model.isNotBlank()) {
                settings.put("dictation_model", Transcriber.sanitizeModel(chosen, chosenModel))
            }
        }
    }
}

class SyncClient(private val context: Context, private val store: Store, private val keys: Keys) {
    private val prefs = context.getSharedPreferences("app", Context.MODE_PRIVATE)

    var lastError: String? = null
        private set

    fun configured(): Boolean =
        when (CloudPreferences(context).transport) {
            SyncTransport.CLOUD -> CloudSync(context).configured()
            SyncTransport.LOCAL -> prefs.getBoolean("paired", false) && !keys.load(Keys.SYNC_TOKEN).isNullOrBlank()
            SyncTransport.OFF -> false
        }

    fun hasPendingDelivery(): Boolean =
        if (CloudPreferences(context).transport == SyncTransport.CLOUD) CloudSync(context).hasDelivery()
        else store.pendingSyncCount() > 0

    fun retryable(): Boolean = configured() && (lastError != null || hasPendingDelivery())

    fun macName(): String =
        if (CloudPreferences(context).transport == SyncTransport.CLOUD) "Atika"
        else prefs.getString("mac_name", "Mac") ?: "Mac"

    private fun hosts(): List<String> {
        val arr = try { JSONArray(prefs.getString("sync_hosts", "[]")) } catch (_: Exception) { JSONArray() }
        return List(arr.length()) { arr.getString(it) }.filter { it.isNotBlank() }
    }

    fun vocabulary(): List<String> {
        val arr = try { JSONArray(prefs.getString("vocabulary", "[]")) } catch (_: Exception) { JSONArray() }
        return List(arr.length()) { arr.getString(it) }.filter { it.isNotBlank() }
    }

    fun agentModel(): String =
        prefs.getString("agent_model", null)?.takeIf { it.isNotBlank() } ?: Assistant.DEFAULT_MODEL

    fun sync(trigger: String = "activity"): String? = synchronized(syncLock) {
        when (CloudPreferences(context).transport) {
            SyncTransport.OFF -> {
                lastError = null
                return@synchronized "Local only"
            }
            SyncTransport.CLOUD -> {
                val cloud = CloudSync(context)
                val status = cloud.sync(trigger)
                lastError = cloud.lastError
                return@synchronized status
            }
            SyncTransport.LOCAL -> Unit
        }
        val started = System.currentTimeMillis()
        prefs.edit().putLong("sync_last_attempt", started).putString("sync_last_trigger", trigger).apply()
        android.util.Log.i("VoiceFlowSync", "start trigger=$trigger pending=${store.pendingSyncCount()}")
        try {
            syncOnce()
        } catch (e: Exception) {
            lastError = "Sync could not finish; changes remain on this phone"
            throw e
        } finally {
            val pending = store.pendingSyncCount()
            prefs.edit().putString("sync_last_error", lastError).putInt("sync_pending", pending).apply()
            android.util.Log.i(
                "VoiceFlowSync",
                "finish trigger=$trigger success=${lastError == null} pending=$pending elapsedMs=${System.currentTimeMillis() - started}",
            )
        }
    }

    private fun syncOnce(): String? {
        if (!configured()) {
            lastError = "Pair this phone with VoiceFlow on the Mac"
            return null
        }
        val port = prefs.getString("sync_port", "8793")!!.trim().ifBlank { "8793" }
        val token = keys.load(Keys.SYNC_TOKEN) ?: return null

        val dictations = store.dictations()
        val chat = store.chat()
        val outDictations = dictations.filter { !it.synced }.asReversed()
        val outChat = chat.filter { !it.synced }

        val body = JSONObject()
            .put("device", "android")
            .put("dictations", JSONArray().also { arr -> outDictations.forEach { arr.put(it.toJson()) } })
            .put("chat", JSONArray().also { arr -> outChat.forEach { arr.put(it.toJson()) } })

        val candidates = hosts().distinct().take(8).toMutableList()
        var bonjourTried = false
        var subnetScanned = false
        lastError = "Mac unavailable; check Wi-Fi, VoiceFlow, and the Mac firewall"

        var payload: JSONObject? = null
        var candidateIndex = 0
        while (true) {
            if (candidateIndex == candidates.size) {
                if (!bonjourTried) {
                    bonjourTried = true
                    val discovered = runCatching { LocalSyncDiscovery.hosts(context) }.getOrDefault(emptyList())
                    discovered.filter { it !in candidates }.forEach(candidates::add)
                    if (candidateIndex < candidates.size) continue
                }
                if (!subnetScanned) {
                    subnetScanned = true
                    val now = System.currentTimeMillis()
                    if (now - prefs.getLong("sync_last_scan", 0) < 5 * 60_000) break
                    prefs.edit().putLong("sync_last_scan", now).apply()
                    val recovered = runCatching { LocalSyncDiscovery.findPairedHost(context, port, token) }.getOrNull() ?: break
                    if (recovered in candidates) break
                    candidates.add(recovered)
                } else {
                    break
                }
            }
            val host = candidates[candidateIndex++]
            payload = try {
                if (!SyncIdentity.verify(host, port, token)) continue
                Net.postJson("http://$host:$port/sync", body, mapOf("Authorization" to "Bearer $token"), 20_000, 2_000)
                    .also {
                        check(it.optBoolean("ok") && it.optJSONArray("dictations") != null) { "Invalid sync response" }
                        prefs.edit().putString("sync_hosts", JSONArray(listOf(host) + hosts().filter { h -> h != host }).toString()).apply()
                    }
            } catch (_: Net.HttpError) {
                continue
            } catch (_: Exception) {
                continue
            }
            break
        }
        val response = payload ?: return null
        lastError = null

        return synchronized(Store.lock) {
            val freshDictations = store.dictations()
            val freshChat = store.chat()
            val pulled = SyncMerge.apply(freshDictations, freshChat, outDictations, outChat, response, store.deletedDictations())
            store.saveDictations(freshDictations)
            store.saveChat(freshChat)

            val edit = prefs.edit()
            SyncSettingsApplicator.apply(
                response = response,
                readKey = keys::load,
                saveKey = keys::save,
                settings = PreferenceSettings(prefs, edit),
            )
            edit.putLong("sync_last_success", System.currentTimeMillis()).apply()
            "synced ↑${outDictations.size + outChat.size} ↓$pulled"
        }
    }

    companion object { val syncLock = Any() }
}
