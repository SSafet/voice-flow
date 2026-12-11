package com.voiceflow.mobile

/**
 * What the reader shows and whether it follows the voice (`ReaderModel` in swift/Reader.swift).
 * It follows until the user scrolls by hand, and again after a tap on a sentence or on Current.
 */
class ReaderModel(val paragraphs: List<List<String>>) {
    val text: String
    /** Where each sentence sits in `text`. */
    val ranges: List<IntRange>
    var current: Int? = null
        private set
    var following = true
        private set

    init {
        val built = StringBuilder()
        val found = mutableListOf<IntRange>()
        paragraphs.filter { it.isNotEmpty() }.forEachIndexed { index, paragraph ->
            if (index > 0) built.append("\n\n")
            paragraph.forEachIndexed { place, sentence ->
                if (place > 0) built.append(' ')
                found.add(built.length until built.length + sentence.length)
                built.append(sentence)
            }
        }
        text = built.toString()
        ranges = found
    }

    /** A fingertip is coarse: a tap in the gap after a sentence still means that sentence. */
    fun sentenceAt(character: Int): Int? = ranges.indexOfLast { it.first <= character }.takeIf { it >= 0 }

    /** True when the view has to bring the sentence into sight. */
    fun voiceMovedTo(sentence: Int): Boolean {
        if (sentence !in ranges.indices) return false
        current = sentence
        return following
    }

    fun scrolledByHand() {
        following = false
    }

    /** The sentence to skip to, if the tap hit one. */
    fun tapped(character: Int): Int? = sentenceAt(character)?.also { following = true }

    fun returnToCurrent() {
        following = true
    }

    fun offersCurrent(currentVisible: Boolean): Boolean = !following && current != null && !currentVisible
}
