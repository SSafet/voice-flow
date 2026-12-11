package com.voiceflow.mobile

import android.annotation.SuppressLint
import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.text.format.DateUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import java.io.File
import java.text.DateFormat
import java.util.Date
import java.util.Locale

enum class HistoryFilter(val label: String, val emptyTitle: String, val emptyHint: String) {
    ALL("All", "No dictations yet", "Your dictations will appear here"),
    KEPT("Kept", "Nothing kept yet", "Ideas and quick captures stay here"),
    FAILED("Failed", "No failed recordings", "A recording that was not sent waits here"),
    WORDLESS("No words", "No recordings without words", "A recording in which nothing was heard waits here for a while");

    fun pick(all: List<DictationEntry>): List<DictationEntry> = when (this) {
        ALL -> all
        KEPT -> all.filter { it.kind == "kept" }
        FAILED, WORDLESS -> emptyList()
    }
}

/** What History can do with the audio that is still on this phone. `busy` files are playing or being sent. */
data class KeptAudio(
    val rows: Map<String, RowAudio> = emptyMap(),
    val wordless: List<KeptRecording> = emptyList(),
    val playing: String? = null,
    val sending: Set<String> = emptySet(),
) {
    fun isPlaying(files: List<File>) = files.any { it.name == playing }
    fun isSending(files: List<File>) = files.any { it.name in sending }

    companion object {
        /** A recording that no shown row uses has no words, or its row was lost. Either way it can be found here. */
        fun of(shown: List<DictationEntry>, recordings: Recordings, playing: String?, sending: Set<String>): KeptAudio {
            val rows = recordings.rows()
            val used = shown.flatMapTo(HashSet()) { rows[it.id]?.files.orEmpty() }
            return KeptAudio(rows, recordings.kept().filterNot { it.file in used }, playing, sending)
        }
    }
}

interface KeptActions {
    fun play(files: List<File>)
    fun sendAgain(files: List<File>, from: DictationEntry?)
    fun stopSending(files: List<File>)
    fun delete(recording: KeptRecording)
    fun delete(entry: DictationEntry)
}

/** A recording whose words have not arrived: Play, Send again and Discard, or Stop while it is being sent. */
class RecordingCards(
    private val context: Context,
    private val isPlaying: (QueueItem) -> Boolean,
    private val onStop: (QueueItem) -> Unit,
    private val onPlay: (QueueItem) -> Unit,
    private val onSendAgain: (QueueItem) -> Unit,
    private val onDiscard: (QueueItem) -> Unit,
    private val keptActions: KeptActions,
) {
    private val ui = Ui(context)

    /** A recording without words. It is quiet, because most of these are accidental taps. */
    fun card(recording: KeptRecording, audio: KeptAudio): View {
        val files = listOf(recording.file)
        val card = ui.column().apply {
            background = ui.round(Palette.card, 14)
            setPadding(ui.dp(14), ui.dp(10), ui.dp(12), ui.dp(12))
        }
        val day = DateUtils.formatDateTime(context, recording.recordedAt, DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_ABBREV_MONTH)
        card.addView(ui.oneLine(ui.text(String.format(Locale.US, "%s · %.1fs", day, recording.durationMs / 1000.0), 14f)))
        val actions = ui.row()
        fun action(label: String, color: Int, run: () -> Unit) =
            actions.addView(ui.pill(label, color, Palette.cardHi, run), ui.wrap(end = 8))
        action(if (audio.isPlaying(files)) "Stop" else "Play", Palette.text) { keptActions.play(files) }
        if (audio.isSending(files)) {
            action("Sending… Stop", Palette.accent) { keptActions.stopSending(files) }
        } else {
            action("Send again", Palette.text) { keptActions.sendAgain(files, null) }
            action("Delete", Palette.textDim) { keptActions.delete(recording) }
        }
        card.addView(actions, ui.full(top = 9))
        return card
    }

    fun card(item: QueueItem): View {
        val sending = Store.claims.isClaimed(item.id)
        val failed = item.status == QueueStatus.FAILED
        val length = if (item.durationMs > 0) String.format(Locale.US, " · %.1fs", item.durationMs / 1000.0) else ""
        val time = DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(item.createdAt))
        val state = if (sending) "Transcribing" else if (failed) "Not sent" else "Waiting"

        val card = ui.column().apply {
            background = ui.round(Palette.card, 14)
            setPadding(ui.dp(14), ui.dp(10), ui.dp(12), ui.dp(12))
        }
        val head = ui.row()
        if (sending) {
            head.addView(
                WaveDotsView(context, WaveDotsStyle.strip).apply { mode = WaveDotsMode.THINKING },
                ui.wrap(end = 8),
            )
        }
        head.addView(ui.oneLine(ui.text("$state$length · $time", 14f, if (failed) Palette.accent else Palette.text, bold = true)), ui.fill())
        card.addView(head)
        if (sending) {
            head.addView(ui.pill("Stop", Palette.text, Palette.cardHi) { onStop(item) }, ui.wrap(start = 8))
        } else {
            card.addView(ui.text(item.error ?: "Waiting to transcribe", 13f, Palette.textDim).apply { setPadding(0, ui.dp(2), 0, 0) })
            val actions = ui.row()
            fun action(label: String, color: Int, fill: Int, run: (QueueItem) -> Unit) =
                actions.addView(ui.pill(label, color, fill) { run(item) }, ui.wrap(end = 8))
            action(if (isPlaying(item)) "Stop" else "Play", Palette.text, Palette.cardHi, onPlay)
            action("Send again", Palette.bg, Palette.accent, onSendAgain)
            action("Discard", Palette.red, Palette.cardHi, onDiscard)
            card.addView(actions, ui.full(top = 9))
        }
        return card
    }
}

/** Dictations and unsent recordings, with the Mac Inbox's chips. */
@SuppressLint("ViewConstructor")
class HistoryPage(
    context: Context,
    private val cards: RecordingCards,
    private val onCopy: (String) -> Unit,
    private val onSpeak: (DictationEntry) -> Unit,
    private val onContinue: (DictationEntry) -> Unit,
    private val keptActions: KeptActions,
) : LinearLayout(context) {
    private val ui = Ui(context)
    private val chips = ui.row()
    private val list = ui.column()
    private var filter = HistoryFilter.ALL
    private var entries = emptyList<DictationEntry>()
    private var recordings = emptyList<QueueItem>()
    private var speaking: String? = null
    private var audio = KeptAudio()
    private var rowsShown = ROWS
    private val scroll = ScrollView(context)

    init {
        orientation = VERTICAL
        addView(ui.text("History", 24f, bold = true), ui.full(top = 8, bottom = 8, side = 18))
        addView(HorizontalScrollView(context).apply {
            isHorizontalScrollBarEnabled = false
            clipToPadding = false
            setPadding(ui.dp(16), 0, ui.dp(8), 0)
            addView(chips)
        }, ui.full(bottom = 8))
        addView(scroll.apply {
            isVerticalScrollBarEnabled = false
            setOnScrollChangeListener { _, _, y, _, _ -> if (y + height * 2 > list.height) showMoreRows() }
            addView(list.apply { setPadding(ui.dp(16), 0, ui.dp(16), ui.dp(16)) })
        }, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
    }

    fun show(entries: List<DictationEntry>, speaking: String?, audio: KeptAudio) {
        if (entries == this.entries && speaking == this.speaking && audio == this.audio && list.childCount > 0) return
        this.entries = entries
        this.speaking = speaking
        this.audio = audio
        refresh()
    }

    fun show(recordings: List<QueueItem>) {
        if (recordings.isEmpty() && this.recordings.isEmpty()) return
        this.recordings = recordings
        refresh()
    }

    private fun refresh() {
        showChips()
        list.removeAllViews()
        if (scroll.scrollY == 0) rowsShown = ROWS
        val shown = filter.pick(entries).take(rowsShown)
        val waiting = when (filter) {
            HistoryFilter.ALL -> recordings
            HistoryFilter.KEPT, HistoryFilter.WORDLESS -> emptyList()
            HistoryFilter.FAILED -> notSent()
        }
        val wordless = if (filter == HistoryFilter.WORDLESS) audio.wordless.take(rowsShown) else emptyList()
        if (shown.isEmpty() && waiting.isEmpty() && wordless.isEmpty()) {
            list.addView(ui.text(filter.emptyTitle, 15f).apply { gravity = Gravity.CENTER }, ui.full(top = 72))
            list.addView(ui.text(filter.emptyHint, 13f, Palette.textDim).apply { gravity = Gravity.CENTER }, ui.full(top = 4))
            return
        }
        waiting.forEach { list.addView(cards.card(it), ui.full(bottom = 8)) }
        wordless.forEach { list.addView(cards.card(it, audio), ui.full(bottom = 8)) }
        shown.forEach { list.addView(row(it), ui.full(bottom = 4)) }
    }

    private fun showMoreRows() {
        if (filter == HistoryFilter.WORDLESS) {
            audio.wordless.drop(rowsShown).take(ROWS).forEach { list.addView(cards.card(it, audio), ui.full(bottom = 8)) }
        } else {
            filter.pick(entries).drop(rowsShown).take(ROWS).forEach { list.addView(row(it), ui.full(bottom = 4)) }
        }
        rowsShown = minOf(rowsShown, maxOf(entries.size, audio.wordless.size)) + ROWS
    }

    private fun notSent() = recordings.filterNot { Store.claims.isClaimed(it.id) }

    private fun showChips() {
        chips.removeAllViews()
        val unsent = notSent().size
        for (option in HistoryFilter.entries) {
            val on = option == filter
            val count = if (option == HistoryFilter.FAILED && unsent > 0) "  $unsent" else ""
            val color = if (on) Palette.bg else if (count.isNotEmpty()) Palette.accent else Palette.textDim
            chips.addView(ui.text(option.label + count, 13.5f, color, bold = on).apply {
                gravity = Gravity.CENTER
                minHeight = ui.dp(36)
                minWidth = ui.dp(56)
                setPadding(ui.dp(15), 0, ui.dp(15), 0)
                background = ui.ripple(ui.round(if (on) Palette.text else Palette.card, 18))
                isSelected = on
                contentDescription = "Show ${option.label}$count"
                setOnClickListener {
                    filter = option
                    scroll.scrollTo(0, 0)
                    refresh()
                }
            }, ui.wrap(end = 8))
        }
    }

    private fun row(entry: DictationEntry): View {
        val reading = speaking == speechId(entry)
        val row = ui.row().apply {
            background = ui.ripple(ui.round(Palette.card, 12))
            minimumHeight = ui.dp(48)
            setPadding(ui.dp(14), 0, ui.dp(4), 0)
        }
        val kept = audio.rows[entry.id]
        val files = kept?.files.orEmpty()
        val time = (if (entry.synced) "" else "not synced · ") + entry.time.take(5).ifBlank { entry.date }
        val stamp = ui.text(time, 12f, Palette.textDim)
        if (kept?.sentAgain == true) row.addView(ui.text("Sent again", 12f, Palette.accent, bold = true), ui.wrap(end = 8))
        row.addView(ui.oneLine(ui.text(entry.text.replace('\n', ' '), 14.5f)), ui.fill())
        row.addView(stamp, ui.wrap(start = 10))
        if (files.isNotEmpty()) row.addView(audioButton(entry, files), LayoutParams(ui.dp(40), ui.dp(44)))
        row.addView(ImageView(context).apply {
            setImageResource(if (reading) R.drawable.ic_stop else R.drawable.ic_play)
            imageTintList = android.content.res.ColorStateList.valueOf(if (reading) Palette.accent else Palette.textDim)
            contentDescription = if (reading) "Stop reading" else "Read aloud"
            background = ui.ripple(null)
            setPadding(ui.dp(12), ui.dp(12), ui.dp(12), ui.dp(12))
            setOnClickListener { onSpeak(entry) }
        }, LayoutParams(ui.dp(44), ui.dp(44)))
        row.setOnClickListener {
            onCopy(entry.text)
            stamp.text = "Copied"
            stamp.setTextColor(Palette.accent)
            stamp.postDelayed({
                stamp.text = time
                stamp.setTextColor(Palette.textDim)
            }, 1_400)
        }
        row.setOnLongClickListener { showActions(entry, reading); true }
        return row
    }

    /** The wave says that the recording is still here. It opens Play and Send again, and stops either. */
    private fun audioButton(entry: DictationEntry, files: List<File>): View {
        val playing = audio.isPlaying(files)
        val sending = audio.isSending(files)
        return ImageView(context).apply {
            setImageResource(if (playing || sending) R.drawable.ic_stop else R.drawable.ic_audio)
            imageTintList = android.content.res.ColorStateList.valueOf(if (playing || sending) Palette.accent else Palette.textDim)
            contentDescription = if (playing) "Stop playing" else if (sending) "Stop sending" else "Recording"
            background = ui.ripple(null)
            setPadding(ui.dp(10), ui.dp(12), ui.dp(10), ui.dp(12))
            setOnClickListener {
                if (playing) keptActions.play(files)
                else if (sending) keptActions.stopSending(files)
                else choose(audioActions(entry, files))
            }
        }
    }

    private fun audioActions(entry: DictationEntry, files: List<File>) = listOf<Pair<String, () -> Unit>>(
        (if (audio.isPlaying(files)) "Stop playing" else "Play recording") to { keptActions.play(files) },
        if (audio.isSending(files)) "Stop sending" to { keptActions.stopSending(files) }
        else "Send again" to { keptActions.sendAgain(files, entry) },
    )

    private fun showActions(entry: DictationEntry, reading: Boolean) {
        val files = audio.rows[entry.id]?.files.orEmpty()
        val actions = listOf<Pair<String, () -> Unit>>(
            "View full text" to {
                AlertDialog.Builder(context).setMessage(entry.text)
                    .setPositiveButton("Copy") { _, _ -> onCopy(entry.text) }
                    .setNegativeButton("Close", null).show()
            },
            (if (reading) "Stop reading" else "Read aloud") to { onSpeak(entry) },
            "Continue dictation" to { onContinue(entry) },
            "Share" to {
                val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, entry.text)
                context.startActivity(Intent.createChooser(send, "Share dictation"))
            },
        )
        choose(
            actions.take(1) + (if (files.isEmpty()) emptyList() else audioActions(entry, files)) + actions.drop(1) +
                ("Delete" to { keptActions.delete(entry) }),
        )
    }

    private fun choose(actions: List<Pair<String, () -> Unit>>) {
        AlertDialog.Builder(context)
            .setItems(actions.map { it.first }.toTypedArray()) { _, which -> actions[which].second() }
            .show()
    }

    companion object {
        private const val ROWS = 100
        fun speechId(entry: DictationEntry) = "hist:${entry.id}"
    }
}
