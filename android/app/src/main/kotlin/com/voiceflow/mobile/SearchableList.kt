package com.voiceflow.mobile

import android.app.Dialog
import android.content.Context
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.widget.BaseAdapter
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.TextView

data class Choice(val id: String, val title: String, val detail: String = "", val tag: String? = null) {
    /** Every word of the query must appear somewhere in the row. */
    fun matches(query: String): Boolean {
        val row = listOf(title, id, detail, tag.orEmpty()).joinToString(" ")
        return query.split(Regex("\\s+")).filter { it.isNotEmpty() }.all { row.contains(it, ignoreCase = true) }
    }

    companion object {
        fun filter(choices: List<Choice>, query: String): List<Choice> = choices.filter { it.matches(query) }
    }
}

/** Picks one of many: a fixed-size sheet with a search field on top and a scrolling list below. */
class SearchableList(
    private val context: Context,
    private val title: String,
    private val prompt: String,
    private val choices: List<Choice>,
    private val selected: String,
    /** Offers what was typed as a choice when nothing matches it, such as an unlisted model id. */
    private val typedChoice: ((String) -> Choice?)? = null,
    private val onPick: (String) -> Unit,
) {
    private val ui = Ui(context)
    private var shown = choices
    private val dialog = Dialog(context, android.R.style.Theme_Material_NoActionBar)
    private val count = ui.text("", 12f, Palette.textDim)

    private val rows = object : BaseAdapter() {
        override fun getCount() = shown.size
        override fun getItem(position: Int) = shown[position]
        override fun getItemId(position: Int) = position.toLong()
        override fun getView(position: Int, recycled: View?, parent: ViewGroup): View = row(shown[position])
    }

    fun show() {
        val searchable = choices.size > SEARCH_ABOVE || typedChoice != null
        val page = ui.column().apply {
            background = ui.round(Palette.card, 20)
            setPadding(0, ui.dp(8), 0, ui.dp(10))
        }
        val head = ui.row().apply { setPadding(ui.dp(18), ui.dp(4), ui.dp(8), ui.dp(4)) }
        head.addView(ui.text(title, 17f, bold = true), ui.fill())
        head.addView(ui.text("Close", 14f, Palette.accent).apply {
            gravity = Gravity.CENTER
            minHeight = ui.dp(44)
            setPadding(ui.dp(12), 0, ui.dp(12), 0)
            setOnClickListener { dialog.dismiss() }
        })
        page.addView(head)
        if (searchable) page.addView(searchField(), ui.full(bottom = 6, side = 14))
        page.addView(ListView(context).apply {
            adapter = rows
            divider = null
            isVerticalScrollBarEnabled = true
            setOnItemClickListener { _, _, position, _ ->
                onPick(shown[position].id)
                dialog.dismiss()
            }
            setSelection(maxOf(0, choices.indexOfFirst { it.id == selected } - 2))
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, if (searchable) 0 else ViewGroup.LayoutParams.WRAP_CONTENT, if (searchable) 1f else 0f))
        if (searchable) page.addView(count, ui.full(top = 8, side = 18))
        refresh("")

        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE)
        dialog.setContentView(page)
        dialog.setCanceledOnTouchOutside(true)
        dialog.window?.apply {
            setBackgroundDrawableResource(android.R.color.transparent)
            setGravity(if (searchable) Gravity.TOP else Gravity.CENTER)
            val screen = context.resources.displayMetrics
            attributes = attributes.apply { y = if (searchable) ui.dp(40) else 0 }
            setLayout(
                screen.widthPixels - ui.dp(24),
                if (searchable) (screen.heightPixels * 0.8f).toInt() else ViewGroup.LayoutParams.WRAP_CONTENT,
            )
            addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            setDimAmount(0.6f)
            setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE or WindowManager.LayoutParams.SOFT_INPUT_STATE_HIDDEN)
        }
        dialog.show()
    }

    private fun searchField() = EditText(context).apply {
        hint = prompt
        setHintTextColor(Palette.textDim)
        setTextColor(Palette.text)
        textSize = 15f
        isSingleLine = true
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        background = ui.round(Palette.cardHi, 12)
        setPadding(ui.dp(14), ui.dp(10), ui.dp(14), ui.dp(10))
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(s: Editable?) = refresh(s?.toString().orEmpty())
        })
    }

    private fun refresh(query: String) {
        shown = Choice.filter(choices, query).ifEmpty { listOfNotNull(typedChoice?.invoke(query.trim())) }
        count.text = when {
            shown.isEmpty() -> "No match for “${query.trim()}”"
            shown.size == choices.size -> "${choices.size} choices"
            else -> "${shown.size} of ${choices.size}"
        }
        rows.notifyDataSetChanged()
    }

    private fun row(choice: Choice): View {
        val chosen = choice.id == selected
        val row = ui.row().apply {
            minimumHeight = ui.dp(52)
            setPadding(ui.dp(18), ui.dp(6), ui.dp(18), ui.dp(6))
        }
        val words = ui.column()
        words.addView(ui.text(choice.title, 15f, bold = chosen).apply { maxLines = 2 })
        val detail = listOfNotNull(choice.detail.ifEmpty { null }, choice.tag).joinToString(" · ")
        if (detail.isNotEmpty()) words.addView(ui.text(detail, 12.5f, Palette.textDim))
        row.addView(words, ui.fill())
        if (chosen) row.addView(TextView(context).apply {
            text = "✓"
            textSize = 16f
            setTextColor(Palette.accent)
            contentDescription = "Chosen"
        }, ui.wrap(start = 12))
        return row
    }

    private companion object { const val SEARCH_ABOVE = 10 }
}
