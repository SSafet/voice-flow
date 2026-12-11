package com.voiceflow.mobile

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.Shader
import android.os.SystemClock
import android.view.View
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

enum class WaveDotsMode { REST, LISTENING, THINKING, SPEAKING, PAUSED }

/** Sizes in dp. */
data class WaveDotsStyle(
    val width: Float,
    val height: Float,
    val spacing: Float,
    val dotRadius: Float,
    val amplitude: Float,
    val lineWidth: Float,
) {
    fun blended(other: WaveDotsStyle, amount: Float): WaveDotsStyle {
        fun mix(a: Float, b: Float) = a + (b - a) * amount.coerceIn(0f, 1f)
        return WaveDotsStyle(
            mix(width, other.width), mix(height, other.height), mix(spacing, other.spacing),
            mix(dotRadius, other.dotRadius), mix(amplitude, other.amplitude), mix(lineWidth, other.lineWidth),
        )
    }

    companion object {
        val pillRest = WaveDotsStyle(44f, 16f, 9.5f, 2.5f, 5f, 1.4f)
        val pillActive = WaveDotsStyle(64f, 24f, 15f, 3.2f, 8.2f, 2.1f)
        val strip = WaveDotsStyle(48f, 24f, 12f, 2.8f, 7.5f, 1.9f)
        val recordButton = WaveDotsStyle(132f, 132f, 29f, 6.2f, 18f, 4.2f)
    }
}

/** How loud the voice looks, from 0 to 1. */
object VoiceLevel {
    private const val GATE = 0.008f
    private const val FULL = 0.25f

    /** Speech at arm's length peaks at only 0.1 to 0.25 of full scale on a phone, so the curve is logarithmic. */
    fun fromMicrophone(peak: Float): Float =
        if (peak <= GATE) 0f else min(1f, ln(peak / GATE) / ln(FULL / GATE))

    fun fromSpeech(mean: Float): Float = sqrt(mean.coerceIn(0f, 1f))
}

/** The Mac pill's motion (`WaveDotsModel` in swift/WaveDots.swift). */
class WaveDotsModel {
    var mode = WaveDotsMode.REST
    var envelope = 0f
        private set
    var growth = 0f
        private set
    var phase = 0.0
        private set

    val isActive: Boolean get() = mode != WaveDotsMode.REST && mode != WaveDotsMode.PAUSED
    val animates: Boolean get() = isActive || envelope > 0.001f || growth > 0.001f

    fun flash() {
        envelope = 1f
    }

    private fun target(voice: Float): Float = when (mode) {
        WaveDotsMode.REST, WaveDotsMode.PAUSED -> 0f
        WaveDotsMode.LISTENING -> 0.28f + 0.72f * voice
        WaveDotsMode.SPEAKING -> 0.34f + 0.6f * voice
        WaveDotsMode.THINKING -> 0.5f
    }

    private val driftSpeed: Double
        get() {
            val lively = 0.75 + 0.9 * envelope
            return when (mode) {
                WaveDotsMode.REST, WaveDotsMode.PAUSED -> 0.0
                WaveDotsMode.LISTENING -> 2.6 * lively
                WaveDotsMode.SPEAKING -> 2.2 * lively
                WaveDotsMode.THINKING -> 1.3
            }
        }

    fun step(dt: Double, voice: Float) {
        val frames = (maxOf(0.0, dt) * 60).toFloat()
        val goal = target(voice.coerceIn(0f, 1f))
        envelope = eased(envelope, goal, if (goal > envelope) ATTACK else RELEASE, frames, 0.0005f)
        growth = eased(growth, if (isActive) 1f else 0f, GROW, frames, 0.001f)
        phase = (phase + driftSpeed * maxOf(0.0, dt)) % (2 * PI * 64)
    }

    private fun eased(from: Float, to: Float, rate: Float, frames: Float, snap: Float): Float {
        val next = to + (from - to) * (1 - rate).pow(frames)
        return if (abs(next - to) < snap) to else next
    }

    /** Height of each wave line at `t` (0 at the first dot, 1 at the last), from -1 to 1. */
    fun lines(t: Float): Pair<Float, Float> {
        val u = t * (DOTS - 1.0)
        val primary = sin(PI * u)
        val harmonic = sin(2 * PI * u)
        val a = primary * cos(phase) * 0.85 + harmonic * sin(phase * 0.7) * 0.35
        val b = -primary * cos(phase + 0.9) * 0.85 + harmonic * cos(phase * 0.6) * 0.35
        return (a * envelope).toFloat() to (b * envelope).toFloat()
    }

    companion object {
        const val DOTS = 3
        private const val ATTACK = 0.45f
        private const val RELEASE = 0.09f
        private const val GROW = 0.2f
    }
}

/** A light spot that is drawn once as a gradient and scaled to size. */
private class Spot(vararg stops: Pair<Float, Int>) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(
            0f, 0f, UNIT,
            stops.map { it.second }.toIntArray(), stops.map { it.first }.toFloatArray(), Shader.TileMode.CLAMP,
        )
    }

    fun draw(canvas: Canvas, x: Float, y: Float, radius: Float, opacity: Float) {
        paint.alpha = (opacity.coerceIn(0f, 1f) * 255).toInt()
        canvas.save()
        canvas.translate(x, y)
        canvas.scale(radius / UNIT, radius / UNIT)
        canvas.drawCircle(0f, 0f, UNIT, paint)
        canvas.restore()
    }

    private companion object { const val UNIT = 64f }
}

private fun Int.alpha(opacity: Float): Int =
    Color.argb((opacity.coerceIn(0f, 1f) * 255).toInt(), Color.red(this), Color.green(this), Color.blue(this))

/** Three energy-orb dots with two wave lines weaving through them. It is the app's one activity animation. */
open class WaveDotsView(
    context: Context,
    private val rest: WaveDotsStyle,
    private val active: WaveDotsStyle = rest,
) : View(context) {
    private val model = WaveDotsModel()
    private val density = resources.displayMetrics.density
    private var lastFrame = 0L

    /** Read on every frame while the dots move. */
    var level: () -> Float = { 0f }

    var mode: WaveDotsMode
        get() = model.mode
        set(value) {
            if (model.mode == value) return
            model.mode = value
            wake()
        }

    fun flash() {
        model.flash()
        wake()
    }

    private fun wake() {
        lastFrame = 0L
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) = setMeasuredDimension(
        resolveSize((active.width * density).toInt(), widthMeasureSpec),
        resolveSize((active.height * density).toInt(), heightMeasureSpec),
    )

    protected open fun drawBehind(canvas: Canvas, look: WaveDotsStyle, density: Float) = Unit

    override fun onDraw(canvas: Canvas) {
        val now = SystemClock.uptimeMillis()
        val dt = if (lastFrame == 0L) 1.0 / 60 else min(0.1, (now - lastFrame) / 1000.0)
        lastFrame = now
        model.step(dt, level())
        val look = rest.blended(active, model.growth)
        drawBehind(canvas, look, density)
        drawWaves(canvas, look)
        if (model.animates) postInvalidateOnAnimation() else lastFrame = 0L
    }

    private fun drawWaves(canvas: Canvas, look: WaveDotsStyle) {
        val energy = model.envelope
        val midX = width / 2f
        val midY = height / 2f
        val spacing = look.spacing * density
        val radius = look.dotRadius * density * (1 + 0.1f * energy)
        val paused = model.mode == WaveDotsMode.PAUSED
        val resting = model.mode == WaveDotsMode.REST
        val body = if (resting) pearlBody else amberBody
        val corona = if (resting) pearlCorona else amberCorona
        val glow = if (resting) 0.22f else if (paused) 0.3f else 0.55f
        val line = if (model.mode == WaveDotsMode.LISTENING) Palette.coral else Palette.accent

        val visible = min(1f, energy * 5)
        if (visible > 0f) tracePaths(midX - spacing, midY, spacing * 2, look.amplitude * density)
        val thick = look.lineWidth * density
        stroke(canvas, thick + 1.5f * density, SHADE.alpha(0.45f * visible), visible)
        for (i in 0 until WaveDotsModel.DOTS) shade.draw(canvas, midX + (i - 1) * spacing, midY, radius * 1.65f, 1f)
        stroke(canvas, thick * 2.4f, line.alpha(0.2f * visible), visible)
        for (i in 0 until WaveDotsModel.DOTS) {
            corona.draw(canvas, midX + (i - 1) * spacing, midY, radius * (2.1f + 0.9f * energy), glow + 0.45f * energy)
        }
        stroke(canvas, thick, line.alpha(visible), visible)
        stroke(canvas, maxOf(0.6f * density, thick * 0.38f), CORE.alpha(0.85f * visible), visible)
        for (i in 0 until WaveDotsModel.DOTS) {
            body.draw(canvas, midX + (i - 1) * spacing, midY, radius, if (paused) 0.6f else if (resting) 0.85f else 1f)
        }
    }

    private fun tracePaths(left: Float, midY: Float, span: Float, amplitude: Float) {
        pathA.rewind()
        pathB.rewind()
        for (i in 0..SAMPLES) {
            val t = i / SAMPLES.toFloat()
            val (a, b) = model.lines(t)
            val x = left + t * span
            if (i == 0) {
                pathA.moveTo(x, midY - a * amplitude)
                pathB.moveTo(x, midY - b * amplitude)
            } else {
                pathA.lineTo(x, midY - a * amplitude)
                pathB.lineTo(x, midY - b * amplitude)
            }
        }
    }

    private fun stroke(canvas: Canvas, width: Float, color: Int, visible: Float) {
        if (visible <= 0f) return
        linePaint.strokeWidth = width
        linePaint.color = color
        canvas.drawPath(pathA, linePaint)
        linePaint.strokeWidth = width * 0.85f
        linePaint.color = color.alpha(Color.alpha(color) / 255f * 0.7f)
        canvas.drawPath(pathB, linePaint)
    }

    private val pathA = Path()
    private val pathB = Path()
    private val linePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    private companion object {
        const val SAMPLES = 48
        val CORE = Color.parseColor("#FFF8E8")
        val PEARL = Color.parseColor("#ECE6DC")
        val SHADE = Palette.bg

        /** A soft dark edge, so an orb keeps its outline over a white page. */
        val shade = Spot(0f to SHADE.alpha(0.6f), 0.5f to SHADE.alpha(0.6f), 0.72f to SHADE.alpha(0.28f), 1f to SHADE.alpha(0f))
        val pearlBody = body(PEARL)
        val amberBody = body(Palette.accent)
        val pearlCorona = corona(PEARL)
        val amberCorona = corona(Palette.accent)

        fun body(color: Int): Spot {
            fun toned(scale: Float, opacity: Float) = Color.argb(
                (opacity * 255).toInt(), (Color.red(color) * scale).toInt(),
                (Color.green(color) * scale).toInt(), (Color.blue(color) * scale).toInt(),
            )
            fun mix(a: Int, b: Int) = (a + (b - a) * 0.35f).toInt()
            val warm = Color.rgb(
                mix(Color.red(CORE), Color.red(color)), mix(Color.green(CORE), Color.green(color)),
                mix(Color.blue(CORE), Color.blue(color)),
            )
            return Spot(0f to CORE, 0.22f to warm, 0.58f to color, 0.86f to toned(0.82f, 0.96f), 1f to toned(0.7f, 0f))
        }

        fun corona(color: Int) =
            Spot(0f to color.alpha(0.75f), 0.3f to color.alpha(0.42f), 0.62f to color.alpha(0.12f), 1f to color.alpha(0f))
    }
}

/**
 * The floating pill: the same dots on clear dark glass with no outline. The view is larger than the glass,
 * so a small pill still has a comfortable touch area.
 */
class PillView(context: Context) : WaveDotsView(context, WaveDotsStyle.pillRest, WaveDotsStyle.pillActive) {
    private val glass = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = GLASS }

    override fun drawBehind(canvas: Canvas, look: WaveDotsStyle, density: Float) {
        val w = look.width * density
        val h = look.height * density
        val left = (width - w) / 2
        val top = (height - h) / 2
        canvas.drawRoundRect(left, top, left + w, top + h, h / 2, h / 2, glass)
    }

    companion object {
        const val TOUCH_WIDTH = 76
        const val TOUCH_HEIGHT = 48

        /** Obsidian at 40 percent: about 60 percent of the page's contrast comes through, as on the Mac. */
        val GLASS = Color.argb(102, 13, 14, 17)
    }
}
