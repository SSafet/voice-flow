package com.voiceflow.mobile

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID

data class DictationEntry(
    val id: String,
    val time: String,
    val date: String,
    val text: String,
    val kind: String,
    var synced: Boolean,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("id", id).put("time", time).put("date", date)
        .put("timestamp", if (date.isBlank() || time.isBlank()) "" else "${date}T${time}")
        .put("text", text).put("kind", kind).put("synced", synced)

    companion object {
        fun fromJson(o: JSONObject) = DictationEntry(
            o.optString("id", UUID.randomUUID().toString()),
            o.optString("time"), o.optString("date"),
            o.optString("text"), o.optString("kind", "pasted"),
            o.optBoolean("synced", false),
        )

        fun now(text: String, kind: String): DictationEntry {
            val d = Date()
            return DictationEntry(
                UUID.randomUUID().toString(),
                SimpleDateFormat("HH:mm:ss", Locale.US).format(d),
                SimpleDateFormat("yyyy-MM-dd", Locale.US).format(d),
                text, kind, false,
            )
        }
    }
}

data class ChatMessage(
    val id: String,
    val role: String,
    val text: String,
    val ts: Long,
    var synced: Boolean,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("id", id).put("role", role).put("text", text)
        .put("ts", ts).put("synced", synced)

    companion object {
        fun fromJson(o: JSONObject) = ChatMessage(
            o.optString("id", UUID.randomUUID().toString()),
            o.optString("role"), o.optString("text"),
            o.optLong("ts"), o.optBoolean("synced", false),
        )

        fun now(role: String, text: String) =
            ChatMessage(UUID.randomUUID().toString(), role, text, System.currentTimeMillis(), false)
    }
}

enum class QueueStatus(val wire: String) {
    PENDING("pending"),
    FAILED("failed");

    companion object {
        fun parse(raw: String?): QueueStatus =
            entries.firstOrNull { it.wire == raw } ?: PENDING
    }
}

data class QueueItem(
    val id: String,
    val file: String,
    val mode: String,
    val createdAt: Long,
    val status: QueueStatus = QueueStatus.PENDING,
    val error: String? = null,
    val updatedAt: Long = createdAt,
    val durationMs: Long = 0L,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("id", id)
        .put("file", file)
        .put("mode", mode)
        .put("createdAt", createdAt)
        .put("status", status.wire)
        .put("updatedAt", updatedAt)
        .put("durationMs", durationMs)
        .apply { if (!error.isNullOrBlank()) put("error", error) }

    companion object {
        /** A recording found on disk after the app died. Its words go to History as kept, never into another app. */
        const val RECOVERED = "recovered"

        fun fromJson(o: JSONObject): QueueItem {
            val createdAt = o.optLong("createdAt")
            return QueueItem(
                id = o.optString("id"),
                file = o.optString("file"),
                mode = o.optString("mode", "pasted"),
                createdAt = createdAt,
                status = QueueStatus.parse(o.optString("status", "pending")),
                error = o.optString("error", "").takeIf { it.isNotBlank() },
                updatedAt = o.optLong("updatedAt", createdAt),
                durationMs = o.optLong("durationMs", 0L),
            )
        }
    }
}

class QueueClaimer {
    private val claimed = HashMap<String, Sending>()
    private val spoken = HashMap<String, SpokenPieces>()

    /** Keeps what was sent while speaking for the drain that sends the rest of this recording. */
    fun keep(id: String, pieces: SpokenPieces) {
        synchronized(claimed) { spoken[id] = pieces }
    }

    fun forget(id: String) {
        synchronized(claimed) { spoken.remove(id) }?.stop()
    }

    /** Null when another drain already sends this recording. */
    fun tryClaim(id: String): Sending? = synchronized(claimed) {
        if (id in claimed) null else Sending(spoken[id]).also { claimed[id] = it }
    }

    fun release(id: String) {
        synchronized(claimed) { claimed.remove(id) }
    }

    fun isClaimed(id: String): Boolean = synchronized(claimed) { id in claimed }

    fun claimed(): Set<String> = synchronized(claimed) { claimed.keys.toSet() }

    fun anyClaimed(): Boolean = synchronized(claimed) { claimed.isNotEmpty() }

    /** True when the recording was being sent. The drain that sends it then keeps it as not sent. */
    fun stop(id: String): Boolean {
        val (sending, pieces) = synchronized(claimed) { claimed[id] to spoken[id] }
        if (sending != null) sending.stop() else pieces?.stop()
        return sending != null
    }
}

interface QueueRepository {
    fun queue(): MutableList<QueueItem>
    fun dequeue(id: String)
    /** True when the words were saved and only the audio was not put away yet. */
    fun isDelivered(item: QueueItem): Boolean
    /** Nothing more to send: the audio leaves the queue and is kept for a while. */
    fun settle(id: String)
    fun markFailed(id: String, reason: String)
    fun markPending(id: String, note: String?)
    fun resetForRetry(id: String): Boolean
}

/** Ends every send of the chosen recordings. Each stays in the queue as not sent, with its file. */
fun QueueRepository.stopSending(claimer: QueueClaimer, chosen: (QueueItem) -> Boolean): Int {
    val waiting = queue().filter { it.status == QueueStatus.PENDING && chosen(it) }
    for (item in waiting) if (!claimer.stop(item.id)) markFailed(item.id, SendingStopped.MESSAGE)
    return waiting.size
}

class Store(private val context: Context) {
    companion object {
        val lock = Any()
        val claims = QueueClaimer()
    }

    private val dictationsFile get() = File(context.filesDir, "dictations.json")
    private val chatFile get() = File(context.filesDir, "chat.json")
    private val prefs = context.getSharedPreferences("app", Context.MODE_PRIVATE)
    val recordings = Recordings(context.filesDir, AtomicDisk) { keepAudioDays }
    private val history = History(context.filesDir, AtomicDisk, recordings)

    var keepAudioDays: Int
        get() = prefs.getInt(Recordings.KEEP_DAYS, Recordings.DEFAULT_DAYS)
        set(value) = prefs.edit().putInt(Recordings.KEEP_DAYS, value).apply()

    private fun legacyForCloud(file: File): JSONArray = synchronized(lock) {
        if (!file.exists()) return@synchronized JSONArray()
        val bytes = file.readBytes()
        val array = try { JSONArray(String(bytes, Charsets.UTF_8)) } catch (_: Exception) { throw CloudFailure.Storage() }
        val backup = File(context.filesDir, "cloud-import-backup/${file.name}")
        if (!backup.exists()) {
            backup.parentFile!!.mkdirs()
            AtomicDisk.write(backup, bytes)
        }
        val hash = java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        var changed = false
        for (index in 0 until array.length()) {
            val row = array.getJSONObject(index)
            if (!row.has("id") || row.optString("id").isBlank()) {
                row.put("id", CloudDatabase.get(context).importedId("${file.name}:$hash:$index"))
                changed = true
            }
            CloudWire.id(row.getString("id"))
        }
        if (changed) AtomicDisk.write(file, array.toString().toByteArray(Charsets.UTF_8))
        array
    }

    fun legacyDictationsForCloud(): List<DictationEntry> = synchronized(lock) {
        val values = legacyForCloud(dictationsFile)
        List(values.length()) { DictationEntry.fromJson(values.getJSONObject(it)) }
    }

    fun legacyChatForCloud(): List<ChatMessage> = synchronized(lock) {
        val values = legacyForCloud(chatFile)
        List(values.length()) { ChatMessage.fromJson(values.getJSONObject(it)) }
    }

    fun dictations(): MutableList<DictationEntry> = synchronized(lock) {
        val local = history.rows()
        val cloud = CloudSync(context)
        val partition = cloud.preferences.partition
        if (cloud.preferences.transport != SyncTransport.CLOUD || partition == null) return@synchronized local
        val state = cloud.engine.state(partition)
        val rows = state.records.values.filter { it.collection == CloudCollection.DICTATIONS }.mapNotNull { row ->
            val payload = row.payload as? CloudPayload.Dictation ?: return@mapNotNull null
            val date = runCatching {
                java.time.OffsetDateTime.parse(payload.modifiedAt ?: payload.createdAt)
                    .atZoneSameInstant(java.time.ZoneId.systemDefault()).toLocalDateTime()
            }.getOrNull()
            val legacy = payload.legacyTimestamp?.split("T")
            DictationEntry(
                row.recordId,
                date?.toLocalTime()?.withNano(0)?.toString() ?: legacy?.getOrNull(1) ?: "",
                date?.toLocalDate()?.toString() ?: legacy?.firstOrNull() ?: "",
                payload.text,
                payload.destination,
                row.pending.isEmpty() && row.conflicts.isEmpty(),
            )
        }.associateBy { it.id }.toMutableMap()
        state.reviewCopies.filter { !it.corrected && it.collection == CloudCollection.DICTATIONS }.forEach { review ->
            val value = JSONObject(review.portableJSON)
            rows[review.recordId] = DictationEntry(review.recordId, "", "", value.optString("text"), value.optString("destination", "pasted"), false)
        }
        if (!state.imported) {
            local.filter {
                cloud.engine.sourceOwner(CloudCollection.DICTATIONS, it.id).let { owner -> owner == null || owner == partition }
            }.forEach { rows[it.id] = it }
        }
        history.cut(rows.values.sortedWith(compareByDescending<DictationEntry> { it.date }.thenByDescending { it.time })).toMutableList()
    }

    fun saveDictations(list: List<DictationEntry>) = synchronized(lock) { history.save(list) }

    fun deletedDictations(): Set<String> = synchronized(lock) { history.deleted() }

    /** `audio` names the recordings that these words came from. */
    fun addDictation(entry: DictationEntry, audio: List<String> = emptyList(), sentAgain: Boolean = false) = synchronized(lock) {
        CloudSync(context).let { it.capture(listOf(it.dictation(entry))) }
        history.add(entry, audio, sentAgain, dictations())
        if (!entry.synced) SyncJob.request(context)
    }

    /** Also deletes the audio. With Atika the row goes on the other devices too. */
    fun deleteDictation(id: String) = synchronized(lock) {
        CloudSync(context).capture(listOf(CloudEdit(CloudCollection.DICTATIONS, id, null)))
        history.delete(id, dictations())
        if (CloudPreferences(context).transport == SyncTransport.CLOUD) SyncJob.request(context)
    }

    /** Puts away what was delivered, and deletes audio that is too old or whose row was deleted on another device. */
    fun tidyAudio() = synchronized(lock) {
        runCatching {
            val cloud = CloudSync(context)
            if (cloud.preferences.transport == SyncTransport.CLOUD) cloud.state()?.let { state ->
                recordings.rows().keys.filter { id ->
                    val row = state.records[CloudEngine.key(CloudCollection.DICTATIONS, id)]
                    row?.remote?.deletedAt != null && row.payload == null && row.pending.isEmpty()
                }.forEach(recordings::release)
            }
            val rows by lazy { dictations().mapTo(HashSet()) { it.id } }
            recordings.expire { it in rows }
        }
        Unit
    }

    fun appendToDictation(id: String, text: String, audio: List<String> = emptyList()): Boolean = synchronized(lock) {
        val list = dictations()
        val idx = list.indexOfFirst { it.id == id }
        if (idx < 0) return@synchronized false
        val d = Date()
        val entry = list.removeAt(idx)
        val updated = entry.copy(
            text = entry.text + "\n\n" + text,
            time = SimpleDateFormat("HH:mm:ss", Locale.US).format(d),
            date = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(d),
            synced = false,
        )
        CloudSync(context).let { it.capture(listOf(it.dictation(updated))) }
        history.add(updated, audio, rows = list)
        SyncJob.request(context)
        return@synchronized true
    }

    fun chat(): MutableList<ChatMessage> = synchronized(lock) {
        val local = JsonFile(chatFile, AtomicDisk).rows().map(ChatMessage::fromJson).toMutableList()
        val cloud = CloudSync(context)
        val partition = cloud.preferences.partition
        if (cloud.preferences.transport != SyncTransport.CLOUD || partition == null) return@synchronized local
        local.filter {
            cloud.engine.sourceOwner(CloudCollection.MESSAGES, it.id).let { owner -> owner == null || owner == partition }
        }.toMutableList()
    }

    fun saveChat(list: List<ChatMessage>) = synchronized(lock) {
        JsonFile(chatFile, AtomicDisk).write(list.takeLast(400).map { it.toJson() })
    }

    fun addChat(msg: ChatMessage) = synchronized(lock) {
        val list = chat()
        CloudSync(context).let { it.capture(it.chat(msg, list.lastOrNull()?.id)) }
        list.add(msg)
        saveChat(list)
        if (!msg.synced) SyncJob.request(context)
    }

    fun pendingSyncCount(): Int = synchronized(lock) {
        dictations().count { !it.synced } + chat().count { !it.synced }
    }
}
