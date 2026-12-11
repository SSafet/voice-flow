package com.voiceflow.mobile

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.Switch
import android.widget.TextView

object Palette {
    val bg = Color.parseColor("#0D0E11")
    val tabBg = Color.parseColor("#121419")
    val card = Color.parseColor("#17191F")
    val cardHi = Color.parseColor("#23262F")
    val line = Color.parseColor("#14FFFFFF")
    val accent = Color.parseColor("#F0A83C")
    val accentDim = Color.parseColor("#33F0A83C")
    val accentSoft = Color.parseColor("#1FF0A83C")
    val coral = Color.parseColor("#F2735A")
    val coralDim = Color.parseColor("#2EF2735A")
    val text = Color.parseColor("#F2F2F4")
    val textDim = Color.parseColor("#8E929E")
    val red = Color.parseColor("#E25B55")
}

/** The few shapes every screen is built from. */
class Ui(val context: Context) {
    private val density = context.resources.displayMetrics.density

    fun dp(v: Int): Int = (v * density).toInt()

    fun round(color: Int, radius: Int): GradientDrawable =
        GradientDrawable().apply { setColor(color); cornerRadius = dp(radius).toFloat() }

    fun ripple(content: GradientDrawable?): RippleDrawable =
        RippleDrawable(ColorStateList.valueOf(Palette.accentDim), content, if (content == null) round(Color.WHITE, 10) else null)

    fun column(): LinearLayout = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }

    fun row(): LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
    }

    fun text(value: String, size: Float, color: Int = Palette.text, bold: Boolean = false): TextView =
        TextView(context).apply {
            text = value
            textSize = size
            setTextColor(color)
            if (bold) setTypeface(null, Typeface.BOLD)
        }

    fun oneLine(view: TextView): TextView = view.apply {
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
    }

    fun pill(label: String, textColor: Int, fill: Int, onClick: () -> Unit): TextView =
        text(label, 13f, textColor, bold = true).apply {
            gravity = Gravity.CENTER
            minHeight = dp(36)
            background = ripple(round(fill, 10))
            setPadding(dp(13), dp(6), dp(13), dp(6))
            setOnClickListener { onClick() }
        }

    /** A row of choices that swaps what is shown below it. */
    fun segments(labels: List<String>, selected: Int, onPick: (Int) -> Unit): LinearLayout {
        val bar = row().apply {
            background = round(Palette.card, 14)
            setPadding(dp(3), dp(3), dp(3), dp(3))
        }
        fun style(chosen: Int) {
            for (i in 0 until bar.childCount) {
                val on = i == chosen
                (bar.getChildAt(i) as TextView).apply {
                    background = if (on) round(Palette.accent, 11) else null
                    setTextColor(if (on) Palette.bg else Palette.textDim)
                    setTypeface(null, if (on) Typeface.BOLD else Typeface.NORMAL)
                    isSelected = on
                }
            }
        }
        labels.forEachIndexed { i, label ->
            bar.addView(text(label, 14f).apply {
                gravity = Gravity.CENTER
                minHeight = dp(38)
                setPadding(dp(8), 0, dp(8), 0)
                setOnClickListener { style(i); onPick(i) }
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        }
        style(selected)
        return bar
    }

    fun full(top: Int = 0, bottom: Int = 0, side: Int = 0): LinearLayout.LayoutParams = LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT,
    ).apply { setMargins(dp(side), dp(top), dp(side), dp(bottom)) }

    fun wrap(start: Int = 0, end: Int = 0): LinearLayout.LayoutParams = LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
    ).apply { marginStart = dp(start); marginEnd = dp(end) }

    fun fill(): LinearLayout.LayoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)

    /** A titled group of one-line rows. */
    fun group(title: String, rows: List<View>): LinearLayout = column().apply {
        addView(text(title, 13f, Palette.textDim, bold = true), full(top = 18, bottom = 8, side = 4))
        addView(column().apply {
            background = round(Palette.card, 16)
            rows.forEachIndexed { i, row ->
                if (i > 0) addView(divider())
                addView(row)
            }
        }, full())
    }

    fun setting(title: String, control: View? = null, onClick: (() -> Unit)? = null): LinearLayout = row().apply {
        minimumHeight = dp(52)
        setPadding(dp(14), dp(4), dp(14), dp(4))
        addView(text(title, 15f))
        addView(View(context), fill())
        control?.let { addView(it, wrap(start = 14)) }
        onClick?.let { tap ->
            background = ripple(null)
            setOnClickListener { tap() }
        }
    }

    /** The chosen value of a row that opens a list. */
    fun value(text: String): TextView = oneLine(text("$text  ›", 14f, Palette.accent)).apply {
        maxWidth = dp(220)
        ellipsize = TextUtils.TruncateAt.MIDDLE
        gravity = Gravity.END
    }

    fun note(text: String): TextView = text(text, 12.5f, Palette.textDim).apply { setPadding(dp(14), dp(10), dp(14), dp(12)) }

    fun switch(title: String, on: Boolean, onChange: (Boolean) -> Unit): LinearLayout {
        val toggle = Switch(context).apply {
            isChecked = on
            contentDescription = title
            setOnCheckedChangeListener { _, checked -> onChange(checked) }
        }
        return setting(title, toggle) { toggle.toggle() }
    }

    fun divider(): View = View(context).apply {
        setBackgroundColor(Palette.line)
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1).apply { marginStart = dp(14) }
    }
}
