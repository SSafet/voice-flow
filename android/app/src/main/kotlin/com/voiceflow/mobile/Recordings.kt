package com.voiceflow.mobile

import android.util.AtomicFile
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException

/** Replaces a file whole or not at all. */
interface Disk {
    fun read(file: File): ByteArray
    fun write(file: File, bytes: ByteArray)
}

object AtomicDisk : Disk {
    override fun read(file: File): ByteArray = AtomicFile(file).readFully()

    override fun write(file: File, bytes: ByteArray) {
        val atomic = AtomicFile(file)
        val out = atomic.startWrite()
        try {
            out.write(bytes)
            atomic.finishWrite(out)
        } catch (error: Throwable) {
            atomic.failWrite(out)
            throw error
        }
    }
}

/** A JSON file. One that cannot be read is put aside, so that the next save does not replace it. */
class JsonFile(private val file: File, private val disk: Disk) {
    fun rows(): List<JSONObject> = read(emptyList()) { text ->
        JSONArray(text).let { rows -> List(rows.length()) { rows.getJSONObject(it) } }
    }

    fun <T> read(empty: T, parse: (String) -> T): T {
        val bytes = try { disk.read(file) } catch (_: FileNotFoundException) { return empty }
        return try {
            parse(String(bytes, Charsets.UTF_8))
        } catch (_: JSONException) {
            file.renameTo(File(file.parentFile, "${file.nameWithoutExtension}.unreadable-${System.currentTimeMillis()}.json"))
            empty
        }
    }

    fun write(rows: List<JSONObject>) = write(JSONArray(rows).toString())
    fun write(json: String) = disk.write(file, json.toByteArray(Charsets.UTF_8))
}

data class KeptRecording(val file: File) {
    val recordedAt: Long get() = Recorder.recordedAt(file)
    val durationMs: Long get() = WavFormat.durationMs(maxOf(0L, file.length() - WavFormat.HEADER_BYTES))
}

/** The audio of one History row. A continued row has several recordings, and one recording can belong to several rows. */
data class RowAudio(val files: List<File>, val sentAgain: Boolean)

/**
 * Every recording on this phone. It is in `queue` until its words are delivered and is never deleted from there by
 * itself. After that it is in `kept`, out of reach of the queue and of recovery, until it is too old.
 */
class Recordings(
    private val root: File,
    private val disk: Disk,
    private val keepDays: () -> Int,
) : QueueRepository {
    private val queueFile = JsonFile(File(root, "queue.json"), disk)
    private val rowsFile = JsonFile(File(root, "kept-audio.json"), disk)
    val audioDir: File get() = File(root, "queue").apply { mkdirs() }
    private val keptDir: File get() = File(root, "kept").apply { mkdirs() }

    // ── Not delivered ──

    override fun queue(): MutableList<QueueItem> = synchronized(Store.lock) {
        queueFile.rows().map(QueueItem::fromJson).toMutableList()
    }

    private fun saveQueue(list: List<QueueItem>) = queueFile.write(list.map { it.toJson() })

    private fun enqueue(item: QueueItem) = synchronized(Store.lock) {
        saveQueue(queue().filterNot { it.id == item.id } + item)
    }

    /**
     * Queues a finished take. With a full disk the queue cannot be written. The item then comes back with an error
     * to show, the file stays, and `recover` queues it once there is space.
     */
    fun keep(take: RecordingResult, mode: String): QueueItem? {
        val item = take.queueItem(mode) ?: return null
        (take as? RecordingResult.Speech)?.spoken?.let { Store.claims.keep(item.id, it) }
        val queued = runCatching { enqueue(item) }.isSuccess
        Recorder.letGo(File(item.file))
        return if (queued) item else item.copy(error = "The phone is full. The recording is kept and sent later")
    }

    fun recover() = synchronized(Store.lock) {
        runCatching { Recorder.lost(audioDir, queue()).forEach(::enqueue) }
        Unit
    }

    override fun dequeue(id: String) = synchronized(Store.lock) {
        val list = queue()
        Store.claims.forget(id)
        list.firstOrNull { it.id == id }?.let { File(it.file).delete() }
        saveQueue(list.filterNot { it.id == id })
    }

    private fun change(id: String, to: (QueueItem) -> QueueItem): Boolean = synchronized(Store.lock) {
        val list = queue()
        val now = System.currentTimeMillis()
        saveQueue(list.map { if (it.id == id) to(it).copy(updatedAt = now) else it })
        list.any { it.id == id }
    }

    override fun markFailed(id: String, reason: String) {
        change(id) { it.copy(status = QueueStatus.FAILED, error = reason) }
    }

    override fun markPending(id: String, note: String?) {
        change(id) { it.copy(status = QueueStatus.PENDING, error = note) }
    }

    override fun resetForRetry(id: String): Boolean =
        change(id) { it.copy(status = QueueStatus.PENDING, error = null) }

    override fun isDelivered(item: QueueItem): Boolean = synchronized(Store.lock) {
        val name = File(item.file).name
        links().values.any { name in it.files }
    }

    override fun settle(id: String) = synchronized(Store.lock) {
        val list = queue()
        Store.claims.forget(id)
        list.firstOrNull { it.id == id }?.let { item ->
            val file = File(item.file)
            if (keepDays() > 0) file.renameTo(File(keptDir, file.name)) else file.delete()
        }
        saveQueue(list.filterNot { it.id == id })
    }

    // ── Delivered, or no words ──

    private data class Link(val files: List<String>, val sentAgain: Boolean)

    private fun links(): Map<String, Link> = rowsFile.read(emptyMap()) { text ->
        val rows = JSONObject(text)
        rows.keys().asSequence().associateWith { id ->
            val row = rows.getJSONObject(id)
            val files = row.getJSONArray("files")
            Link(List(files.length()) { files.getString(it) }, row.optBoolean("sentAgain"))
        }
    }

    private fun saveLinks(links: Map<String, Link>) {
        val rows = JSONObject()
        links.forEach { (id, link) ->
            rows.put(id, JSONObject().put("files", JSONArray(link.files)).put("sentAgain", link.sentAgain))
        }
        rowsFile.write(rows.toString())
    }

    /** Ties recordings to a saved row. Call it after the row is saved: without the row the words would be lost. */
    fun link(row: String, files: List<String>, sentAgain: Boolean = false) = synchronized(Store.lock) {
        if (files.isEmpty()) return@synchronized
        val links = links()
        val old = links[row]
        saveLinks(links + (row to Link((old?.files.orEmpty() + files).distinct(), sentAgain || old?.sentAgain == true)))
    }

    /** The row is gone. Its audio goes too, unless another row uses it. */
    fun release(row: String) = synchronized(Store.lock) {
        val links = links()
        val link = links[row] ?: return@synchronized
        val rest = links - row
        saveLinks(rest)
        delete(link.files.filter { name -> rest.values.none { name in it.files } })
    }

    private fun keptFiles(): List<File> =
        keptDir.listFiles { file -> file.extension == "wav" }.orEmpty().sortedByDescending { Recorder.recordedAt(it) }

    fun kept(): List<KeptRecording> = synchronized(Store.lock) { keptFiles().map(::KeptRecording) }

    fun rows(): Map<String, RowAudio> = synchronized(Store.lock) {
        val here = keptFiles().associateBy { it.name }
        links().mapValues { (_, link) -> RowAudio(link.files.mapNotNull(here::get), link.sentAgain) }
    }

    fun delete(files: List<String>) = synchronized(Store.lock) {
        files.forEach { File(keptDir, it).delete() }
    }

    fun tooOld(days: Int, now: Long = System.currentTimeMillis()): List<KeptRecording> =
        kept().filter { it.recordedAt <= now - days * DAY_MS }

    /** Deletes kept audio that is too old, and what the list still says about audio that is gone. */
    fun expire(now: Long = System.currentTimeMillis(), rowExists: (String) -> Boolean) = synchronized(Store.lock) {
        delete(tooOld(keepDays(), now).map { it.file.name })
        val here = keptFiles().mapTo(HashSet()) { it.name }
        audioDir.list()?.let(here::addAll)
        val links = links()
        val current = links.mapValues { (_, link) -> link.copy(files = link.files.filter { it in here }) }
            .filter { (id, link) -> link.files.isNotEmpty() || link.sentAgain && rowExists(id) }
        if (current != links) saveLinks(current)
    }

    companion object {
        const val KEEP_DAYS = "keep_audio_days"
        const val DEFAULT_DAYS = 30
        private const val DAY_MS = 86_400_000L
    }
}

/** The dictations saved on this phone. `rows` is what History shows, which in cloud mode includes other devices. */
class History(root: File, disk: Disk, private val recordings: Recordings) {
    private val file = JsonFile(File(root, "dictations.json"), disk)
    private val deletedFile = JsonFile(File(root, "deleted-dictations.json"), disk)

    fun rows(): MutableList<DictationEntry> = file.rows().map(DictationEntry::fromJson).toMutableList()

    /** The newest rows, and every older one whose audio is still here. */
    fun cut(rows: List<DictationEntry>): List<DictationEntry> {
        if (rows.size <= LIMIT) return rows
        val audio = recordings.rows()
        return rows.filterIndexed { index, row -> index < LIMIT || audio[row.id]?.files?.isNotEmpty() == true }
    }

    fun save(rows: List<DictationEntry>) = file.write(cut(rows).map { it.toJson() })

    fun add(entry: DictationEntry, audio: List<String>, sentAgain: Boolean = false, rows: List<DictationEntry> = rows()) {
        save(listOf(entry) + rows.filterNot { it.id == entry.id })
        recordings.link(entry.id, audio, sentAgain)
    }

    fun delete(id: String, rows: List<DictationEntry> = rows()) {
        deletedFile.write(JSONArray((deleted() - id + id).toList().takeLast(DELETED_LIMIT)).toString())
        save(rows.filterNot { it.id == id })
        recordings.release(id)
    }

    /** The Mac sends its own copy of a row with each sync. These do not come back. */
    fun deleted(): Set<String> = deletedFile.read(emptySet()) { text ->
        JSONArray(text).let { ids -> List(ids.length()) { ids.getString(it) } }.toSet()
    }

    companion object {
        private const val LIMIT = 500
        private const val DELETED_LIMIT = 1_000
    }
}
