package com.voiceflow.mobile

import android.annotation.SuppressLint
import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import java.text.DateFormat
import java.util.Date
import java.util.Locale

enum class HistoryFilter(val label: String, val emptyTitle: String, val emptyHint: String) {
    ALL("All", "No dictations yet", "Your dictations will appear here"),
    KEPT("Kept", "Nothing kept yet", "Ideas and quick captures stay here"),
    FAILED("Failed", "No failed recordings", "A recording that was not sent waits here");

    fun pick(all: List<DictationEntry>): List<DictationEntry> = when (this) {
        ALL -> all
        KEPT -> all.filter { it.kind == "kept" }
        FAILED -> emptyList()
    }
}

/** A recording whose words have not arrived: Play, Send again and Discard, or Stop while it is being sent. */
class RecordingCards(
    private val context: Context,
    private val isPlaying: (QueueItem) -> Boolean,
    private val onStop: (QueueItem) -> Unit,
    private val onPlay: (QueueItem) -> Unit,
    private val onSendAgain: (QueueItem) -> Unit,
    private val onDiscard: (QueueItem) -> Unit,
) {
    private val ui = Ui(context)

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

/** Dictations and unsent recordings, with the Mac Inbox's All, Kept and Failed chips. */
@SuppressLint("ViewConstructor")
class HistoryPage(
    context: Context,
    private val cards: RecordingCards,
    private val onCopy: (String) -> Unit,
    private val onSpeak: (DictationEntry) -> Unit,
    private val onContinue: (DictationEntry) -> Unit,
) : LinearLayout(context) {
    private val ui = Ui(context)
    private val chips = ui.row()
    private val list = ui.column()
    private var filter = HistoryFilter.ALL
    private var entries = emptyList<DictationEntry>()
    private var recordings = emptyList<QueueItem>()
    private var speaking: String? = null

    init {
        orientation = VERTICAL
        addView(ui.text("History", 24f, bold = true), ui.full(top = 8, bottom = 8, side = 18))
        addView(chips, ui.full(bottom = 8, side = 16))
        addView(ScrollView(context).apply {
            isVerticalScrollBarEnabled = false
            addView(list.apply { setPadding(ui.dp(16), 0, ui.dp(16), ui.dp(16)) })
        }, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
    }

    fun show(entries: List<DictationEntry>, speaking: String?) {
        this.entries = entries
        this.speaking = speaking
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
        val shown = filter.pick(entries).take(ROWS)
        val waiting = when (filter) {
            HistoryFilter.ALL -> recordings
            HistoryFilter.KEPT -> emptyList()
            HistoryFilter.FAILED -> notSent()
        }
        if (shown.isEmpty() && waiting.isEmpty()) {
            list.addView(ui.text(filter.emptyTitle, 15f).apply { gravity = Gravity.CENTER }, ui.full(top = 72))
            list.addView(ui.text(filter.emptyHint, 13f, Palette.textDim).apply { gravity = Gravity.CENTER }, ui.full(top = 4))
            return
        }
        waiting.forEach { list.addView(cards.card(it), ui.full(bottom = 8)) }
        shown.forEach { list.addView(row(it), ui.full(bottom = 4)) }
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
        val time = (if (entry.synced) "" else "not synced · ") + entry.time.take(5).ifBlank { entry.date }
        val stamp = ui.text(time, 12f, Palette.textDim)
        row.addView(ui.oneLine(ui.text(entry.text.replace('\n', ' '), 14.5f)), ui.fill())
        row.addView(stamp, ui.wrap(start = 10))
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

    private fun showActions(entry: DictationEntry, reading: Boolean) {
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
        AlertDialog.Builder(context)
            .setItems(actions.map { it.first }.toTypedArray()) { _, which -> actions[which].second() }
            .show()
    }

    companion object {
        private const val ROWS = 100
        fun speechId(entry: DictationEntry) = "hist:${entry.id}"
    }
}
