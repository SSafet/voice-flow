package com.voiceflow.mobile

import android.annotation.SuppressLint
import android.content.Context
import android.text.Spannable
import android.text.style.ForegroundColorSpan
import android.view.GestureDetector
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/** Tells a hand on the text from a scroll the reader makes itself. */
@SuppressLint("ViewConstructor")
private class HandScrollView(
    context: Context,
    private val onHand: () -> Unit,
    private val onTap: (x: Float, y: Float) -> Unit,
    private val onMoved: () -> Unit,
) : ScrollView(context) {
    private val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(e: MotionEvent) = true
        override fun onScroll(e1: MotionEvent?, e2: MotionEvent, dx: Float, dy: Float): Boolean {
            onHand()
            return false
        }
        override fun onSingleTapUp(e: MotionEvent): Boolean {
            onTap(e.x, e.y + scrollY)
            return true
        }
    })

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        gestures.onTouchEvent(event)
        return super.onTouchEvent(event)
    }

    override fun onScrollChanged(l: Int, t: Int, oldl: Int, oldt: Int) {
        super.onScrollChanged(l, t, oldl, oldt)
        onMoved()
    }
}

/**
 * The text being read, four lines at a time, with the spoken sentence bright. It follows the voice until you scroll
 * by hand. A tap on a sentence skips to it.
 */
@SuppressLint("ViewConstructor", "SetTextI18n")
class ReaderView(
    context: Context,
    level: () -> Float,
    onToggle: () -> Unit,
    onSpeed: (Int) -> Unit,
    private val onSkip: (Int) -> Unit,
    onStop: () -> Unit,
) : LinearLayout(context) {
    private val ui = Ui(context)
    private var model = ReaderModel(emptyList())
    private var shownId: String? = null
    private val bright = ForegroundColorSpan(Palette.text)

    private val body = ui.text("", 16f, Palette.textDim).apply { setLineSpacing(ui.dp(4).toFloat(), 1f) }
    private val scroll = HandScrollView(
        context,
        onHand = { model.scrolledByHand(); refreshCurrentButton() },
        onTap = ::tapped,
        onMoved = { refreshCurrentButton() },
    )
    private val currentButton = ui.pill("", Palette.text, Palette.cardHi) {
        model.returnToCurrent()
        follow(animated = true)
        refreshCurrentButton()
    }
    private val dots = WaveDotsView(context, WaveDotsStyle.strip).apply { this.level = level }
    private val title = ui.oneLine(ui.text("", 13f, Palette.textDim, bold = true))
    private val play = iconButton(Palette.accent, Palette.bg, onToggle)
    private val speed = ui.text("", 13f, Palette.accent, bold = true).apply { gravity = Gravity.CENTER }

    init {
        orientation = VERTICAL
        background = ui.round(Palette.card, 16)
        setPadding(0, ui.dp(12), 0, ui.dp(4))
        visibility = GONE

        scroll.apply {
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            isVerticalFadingEdgeEnabled = true
            setFadingEdgeLength(ui.dp(14))
            addView(body)
        }
        val viewport = FrameLayout(context).apply {
            addView(scroll, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            addView(currentButton, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.END or Gravity.BOTTOM))
        }
        addView(viewport, ui.full(side = 16))
        addView(View(context).apply { setBackgroundColor(Palette.line) }, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1).apply { topMargin = ui.dp(10) })

        val chip = ui.row().apply { background = ui.round(Palette.accentSoft, 12) }
        chip.addView(stepButton("−", "0.1 slower") { onSpeed(-1) })
        chip.addView(speed, LayoutParams(ui.dp(38), ViewGroup.LayoutParams.WRAP_CONTENT))
        chip.addView(stepButton("+", "0.1 faster") { onSpeed(1) })
        val strip = ui.row().apply { setPadding(ui.dp(10), ui.dp(4), ui.dp(8), ui.dp(4)) }
        strip.addView(dots)
        strip.addView(title, ui.fill().apply { marginStart = ui.dp(6); marginEnd = ui.dp(6) })
        strip.addView(play, LayoutParams(ui.dp(40), ui.dp(40)).apply { marginEnd = ui.dp(10) })
        strip.addView(chip)
        strip.addView(
            iconButton(0, Palette.textDim, onStop).apply {
                setImageResource(R.drawable.ic_close)
                contentDescription = "Stop reading"
            },
            LayoutParams(ui.dp(40), ui.dp(40)).apply { marginStart = ui.dp(4) },
        )
        addView(strip, ui.full())
    }

    private fun iconButton(fill: Int, tint: Int, onClick: () -> Unit) = ImageView(context).apply {
        background = ui.ripple(if (fill == 0) null else ui.round(fill, 20))
        setPadding(ui.dp(11), ui.dp(11), ui.dp(11), ui.dp(11))
        imageTintList = android.content.res.ColorStateList.valueOf(tint)
        setOnClickListener { onClick() }
    }

    private fun stepButton(label: String, spoken: String, onClick: () -> Unit): TextView =
        ui.text(label, 18f, Palette.accent, bold = true).apply {
            gravity = Gravity.CENTER
            contentDescription = spoken
            background = ui.ripple(null)
            layoutParams = LayoutParams(ui.dp(38), ui.dp(40))
            setOnClickListener { onClick() }
        }

    fun show(reading: Reading?) {
        if (reading == null) {
            shownId = null
            visibility = GONE
            return
        }
        val fresh = reading.id != shownId || reading.paragraphs !== model.paragraphs
        if (fresh) {
            shownId = reading.id
            model = ReaderModel(reading.paragraphs)
            body.setText(model.text, TextView.BufferType.SPANNABLE)
            scroll.scrollTo(0, 0)
        }
        visibility = VISIBLE
        title.text = if (reading.playback == WaveDotsMode.THINKING) "Preparing…" else reading.title
        dots.mode = reading.playback
        val paused = reading.playback == WaveDotsMode.PAUSED
        play.setImageResource(if (paused) R.drawable.ic_play else R.drawable.ic_pause)
        play.contentDescription = if (paused) "Resume" else "Pause"
        speed.text = SpeechSettings.speedLabel(reading.speed)
        val sentence = reading.sentence ?: return
        if (fresh || sentence != model.current) {
            val follows = model.voiceMovedTo(sentence)
            highlight()
            if (follows) body.post { follow(animated = !fresh) }
            refreshCurrentButton()
        }
    }

    private fun highlight() {
        val range = model.current?.let(model.ranges::get) ?: return
        (body.text as Spannable).setSpan(bright, range.first, range.last + 1, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        // Four lines at most, fewer for a short text.
        scroll.layoutParams.height = ViewGroup.LayoutParams.WRAP_CONTENT
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        val most = body.lineHeight * VISIBLE_LINES
        if (scroll.measuredHeight > most) {
            scroll.layoutParams.height = most
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        }
    }

    private fun tapped(x: Float, y: Float) {
        if (body.layout == null || model.text.isEmpty()) return
        val sentence = model.tapped(body.getOffsetForPosition(x, y)) ?: return
        onSkip(sentence)
        refreshCurrentButton()
    }

    /** Top and bottom of the spoken sentence inside the text. */
    private fun currentSpan(): IntRange? {
        val layout = body.layout ?: return null
        val range = model.current?.let(model.ranges::get) ?: return null
        return layout.getLineTop(layout.getLineForOffset(range.first))..layout.getLineBottom(layout.getLineForOffset(range.last))
    }

    private fun currentVisible(): Boolean {
        val span = currentSpan() ?: return true
        val top = scroll.scrollY
        val bottom = top + scroll.height
        if (span.last - span.first > scroll.height) return span.first < bottom && span.last > top
        return span.first >= top && span.last <= bottom + 1
    }

    private fun follow(animated: Boolean) {
        val span = currentSpan() ?: return
        if (!model.following || currentVisible()) return
        // One line of what came before stays in sight when the sentence leaves room for it.
        val lead = if (span.last - span.first + body.lineHeight <= scroll.height) body.lineHeight else 0
        val top = maxOf(0, span.first - lead)
        if (animated) scroll.smoothScrollTo(0, top) else scroll.scrollTo(0, top)
    }

    private fun refreshCurrentButton() {
        val offered = model.offersCurrent(currentVisible())
        currentButton.visibility = if (offered) VISIBLE else GONE
        if (!offered) return
        val below = (currentSpan()?.first ?: 0) >= scroll.scrollY
        currentButton.text = if (below) "Current ↓" else "Current ↑"
    }

    private companion object { const val VISIBLE_LINES = 4 }
}
