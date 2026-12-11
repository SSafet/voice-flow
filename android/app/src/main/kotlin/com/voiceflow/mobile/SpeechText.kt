package com.voiceflow.mobile

/** Splits text into the sentences that are read one by one (`SpeechSentencer` in swift/Player.swift). */
object SpeechSentencer {
    private const val SHORTEST = 25
    private const val LONGEST = 360

    fun sentences(text: String): List<String> {
        val result = mutableListOf<String>()
        val current = StringBuilder()
        fun flush() {
            current.toString().trim().takeIf { it.isNotEmpty() }?.let(result::add)
            current.clear()
        }
        var previous = ' '
        for (char in text) {
            if (char == '\n') {
                if (current.length >= SHORTEST) flush() else if (current.isNotEmpty()) current.append(' ')
                previous = ' '
                continue
            }
            current.append(char)
            val sentenceEnds = current.length >= SHORTEST && previous in ".!?"
            if (char == ' ' && (sentenceEnds || current.length >= LONGEST)) flush()
            previous = char
        }
        flush()
        return result
    }
}

/**
 * Makes written text fit to be spoken: no markdown, code, links or hashes
 * (`SpeechSanitizer` in swift/SpeechSanitizer.swift). History and chat keep the original text.
 */
object SpeechText {
    /** Paragraphs of sentences, ready to be read. */
    fun paragraphs(text: String): List<List<String>> {
        val cleaner = Cleaner()
        return text.replace("\r\n", "\n").split(BLANK_LINES)
            .map { SpeechSentencer.sentences(cleaner.clean(it)) }
            .filter { it.isNotEmpty() }
    }

    fun isSpeakable(text: String): Boolean = text.any { it.isLetterOrDigit() }

    private val BLANK_LINES = Regex("""\n[ \t]*\n\s*""")

    /** Remembers an open code block from one paragraph to the next. */
    private class Cleaner {
        private var inCode = false

        fun clean(paragraph: String): String {
            val lines = mutableListOf<String>()
            for (raw in paragraph.split("\n")) {
                val line = raw.trim()
                if (line.startsWith("```")) {
                    inCode = !inCode
                    if (inCode) {
                        val language = line.drop(3).trim()
                        lines.add(if (language.isEmpty()) "There's a code block." else "There's a $language code block.")
                    }
                } else if (!inCode) {
                    cleanLine(line)?.let(lines::add)
                }
            }
            return cleanInline(lines.joinToString("\n"))
        }
    }

    private fun cleanLine(line: String): String? {
        if (line.isNotEmpty() && line.all { it in "-*_|: " } && line.any { it in "-*_" }) return null
        if (line.count { it == '|' } >= 2) {
            return line.split('|').map { it.trim() }.filter { it.isNotEmpty() }.joinToString(", ").ifEmpty { null }
        }
        return line
            .replace(Regex("""^#{1,6}\s+"""), "")
            .replace(Regex("""^>\s?"""), "")
            .replace(Regex("""^[-*+]\s+"""), "")
            .replace(Regex("""^\d{1,3}[.)]\s+"""), "")
    }

    private const val HASH = """\b(?=[0-9a-f]*[a-f])(?=[0-9a-f]*[0-9])[0-9a-f]{7,40}\b"""
    private val IMAGE = Regex("""!\[([^\]]*)]\(([^)]*)\)""")
    private val LINK = Regex("""\[([^\]]+)]\(([^)]*)\)""")
    private val URL = Regex("""https?://[^\s)\]>,"']+""")
    private val CODE = Regex("""`([^`\n]+)`""")
    private val UUID = Regex("""\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b""")
    private val COMMIT_FIRST = Regex("""(?im)(^|(?<=[.!?]\s))commit\s+$HASH""")
    private val COMMIT = Regex("""(?i)\bcommit\s+$HASH""")
    private val ANY_HASH = Regex(HASH)
    private val PATH = Regex("""(?:~|\.)?(?:/[\w.@+-]+){2,}|[\w.@+-]+(?:/[\w.@+-]+){2,}""")
    private const val REMOVED = "\u0000"
    private val LEAD_IN = Regex("""(?i)^[\w\s,'’-]{0,60}\b(?:is|are|was|were|at|to|from|of|see|via)\s*\.?$""")

    private fun cleanInline(input: String): String {
        val text = input
            .replace(IMAGE, "$1")
            .replace(LINK, "$1")
            .replace(URL) { "a link to ${host(it.value)}" }
            .replace(CODE) { match -> match.groupValues[1].let { if (it.length <= 60) it else "a code snippet" } }
            .replace("**", "").replace("__", "").replace("~~", "")
            .replace(UUID, REMOVED)
            .replace(COMMIT_FIRST, "A commit")
            .replace(COMMIT, "a commit")
            .replace(ANY_HASH, "a commit hash")
            .replace(PATH) { match -> match.value.split('/').last { it.isNotEmpty() } }
        return text.split("\n").map(::closeGaps).filter { it.isNotEmpty() }.joinToString("\n")
    }

    private fun closeGaps(line: String): String =
        line.split(Regex("""(?<=[.!?])\s+""")).mapNotNull { sentence ->
            val whole = sentence.replace(REMOVED, "")
                .replace(Regex("""[ \t]+([.,!?;:])"""), "$1").replace(Regex("""[ \t]{2,}"""), " ").trim()
            // "The session id is <uuid>." would leave "The session id is." behind, so the whole sentence goes.
            whole.takeUnless { it.isEmpty() || (REMOVED in sentence && LEAD_IN.containsMatchIn(it)) }
        }.joinToString(" ")

    private fun host(url: String): String =
        url.substringAfter("://").takeWhile { it !in "/?#" }.removePrefix("www.").ifEmpty { "a page" }
}
