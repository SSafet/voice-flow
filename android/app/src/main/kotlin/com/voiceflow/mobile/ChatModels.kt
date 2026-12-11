package com.voiceflow.mobile

import org.json.JSONObject

/** The chat models that OpenRouter offers, fetched once per app start. */
object ChatModels {
    @Volatile
    var choices: List<Choice> = emptyList()
        private set

    fun refresh(baseUrl: String) {
        if (choices.isNotEmpty()) return
        choices = parse(Net.getTextOrNull(baseUrl.trimEnd('/') + "/models", timeoutMs = 10_000))
    }

    fun including(model: String): List<Choice> =
        if (choices.any { it.id == model }) choices else listOf(Choice(model, model)) + choices

    fun parse(json: String?): List<Choice> {
        val rows = json?.let { runCatching { JSONObject(it).optJSONArray("data") }.getOrNull() } ?: return emptyList()
        return (0 until rows.length()).mapNotNull { rows.optJSONObject(it) }
            .filter { it.optString("id").isNotBlank() }
            .map { row ->
                val id = row.getString("id")
                val price = row.optJSONObject("pricing")
                Choice(
                    id = id,
                    title = row.optString("name").ifBlank { id },
                    detail = priceLabel(price?.optString("prompt"), price?.optString("completion")),
                )
            }
            .distinctBy { it.id }
            .sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.title })
    }

    fun priceLabel(prompt: String?, completion: String?): String {
        val sent = prompt?.toDoubleOrNull()
        val written = completion?.toDoubleOrNull()
        if (sent == null || written == null || sent < 0 || written < 0) return ""
        if (sent == 0.0 && written == 0.0) return "free"
        fun dollars(perToken: Double) = String.format(java.util.Locale.US, "$%.2f", perToken * 1_000_000)
        return "${dollars(sent)} in · ${dollars(written)} out per million tokens"
    }
}
