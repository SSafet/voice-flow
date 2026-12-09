package com.voiceflow.mobile

import android.accessibilityservice.AccessibilityService
import android.content.ClipData
import android.content.ClipboardManager
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

object InsertionText {
    private const val NO_SPACE_BEFORE = ",.!?:;)]}\"'”’"
    private const val NO_SPACE_AFTER = "([{\"'“‘"

    data class Composition(val fullText: String, val cursor: Int, val pastedChunk: String)

    fun compose(existing: String, selectionStart: Int, selectionEnd: Int, inserted: String): Composition {
        val start = if (selectionStart < 0 || selectionStart > existing.length) existing.length else selectionStart
        val end = if (selectionEnd < start || selectionEnd > existing.length) start else selectionEnd
        val before = existing.substring(0, start)
        val after = existing.substring(end)
        val needsSpace = before.isNotEmpty() &&
            !before.last().isWhitespace() &&
            before.last() !in NO_SPACE_AFTER &&
            inserted.isNotEmpty() &&
            inserted.first() !in NO_SPACE_BEFORE
        val glue = if (needsSpace) " " else ""
        val chunk = glue + inserted
        return Composition(before + chunk + after, start + chunk.length, chunk)
    }

    fun isComponentEnabled(enabledServices: String?, packageName: String, serviceClassName: String): Boolean {
        if (enabledServices.isNullOrBlank()) return false
        for (entry in enabledServices.split(':')) {
            val trimmed = entry.trim()
            val slash = trimmed.indexOf('/')
            if (slash <= 0 || slash >= trimmed.lastIndex) continue
            val pkg = trimmed.substring(0, slash)
            if (pkg != packageName) continue
            val rawCls = trimmed.substring(slash + 1)
            val fullCls = if (rawCls.startsWith(".")) "$pkg$rawCls" else rawCls
            if (fullCls == serviceClassName) return true
        }
        return false
    }
}

class InsertionService : AccessibilityService() {

    override fun onServiceConnected() {
        instance = this
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    fun insert(text: String): Boolean {
        val node = focusedEditable() ?: return false
        if (node.isPassword) return false
        val existing = if (node.isShowingHintText) "" else (node.text?.toString() ?: "")
        val composition = InsertionText.compose(existing, node.textSelectionStart, node.textSelectionEnd, text)
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, composition.fullText)
        }
        if (node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) {
            val sel = Bundle().apply {
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, composition.cursor)
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, composition.cursor)
            }
            node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, sel)
            return true
        }
        return pasteFallback(node, composition.pastedChunk)
    }

    private fun pasteFallback(node: AccessibilityNodeInfo, chunk: String): Boolean {
        return try {
            val cm = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("dictation", chunk))
            node.performAction(AccessibilityNodeInfo.ACTION_PASTE)
        } catch (_: Exception) {
            false
        }
    }

    private fun focusedEditable(): AccessibilityNodeInfo? {
        rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            ?.let { if (it.isEditable) return it }
        for (w in windows) {
            val f = w.root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: continue
            if (f.isEditable) return f
        }
        return null
    }

    companion object {
        @Volatile var instance: InsertionService? = null
            private set
    }
}
