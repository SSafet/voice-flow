package com.voiceflow.mobile

import android.content.SharedPreferences
import kotlin.math.roundToInt

data class SpeechVoice(val id: String, val character: String)

data class SpeechModel(val id: String, val name: String, val dollarsPerMinute: Double?) {
    val priceLabel: String get() = priceLabel(dollarsPerMinute)
}

data class SpeechStyle(val title: String, val instructions: String)

/** How a text is read. The names match the Mac's settings, which local sync brings over. */
data class SpeechSettings(
    val model: String = OpenRouterTts.DEFAULT_MODEL,
    val voice: String = OpenRouterTts.DEFAULT_VOICE,
    val speed: Float = 1f,
    val instructions: String = DEFAULT_INSTRUCTIONS,
) {
    companion object {
        const val MODEL = "gemini_speech_model"
        const val VOICE = "gemini_speech_voice"
        const val SPEED = "tts_speed"
        const val INSTRUCTIONS = "tts_instructions"

        const val DEFAULT_INSTRUCTIONS =
            "Speak with bright, alert energy. Conversational and crisp. Keep a steady forward pace, clear emphasis, " +
                "and short pauses. Avoid sleepy or drawn-out delivery."

        val styles = listOf(
            SpeechStyle("Bright Narrator", DEFAULT_INSTRUCTIONS),
            SpeechStyle(
                "Crisp Explainer",
                "Speak like a sharp explainer. Clean diction, brisk pace, light emphasis on key words, and no sleepy trailing off.",
            ),
            SpeechStyle(
                "Confident Presenter",
                "Sound like a confident presenter. Energetic, clear, and engaged. Use assertive phrasing, firm cadence, and short pauses.",
            ),
            SpeechStyle(
                "Punchy Demo",
                "Deliver this like a product demo. Upbeat, focused, and easy to follow. Keep sentences moving and land each point cleanly.",
            ),
            SpeechStyle(
                "Warm But Awake",
                "Keep a warm tone, but stay alert and lively. Natural rhythm, clear emphasis, and no slow or dreamy pacing.",
            ),
        )

        val models = listOf(
            SpeechModel("google/gemini-3.8-flash-tts", "3.8 Flash TTS", 0.0135),
            SpeechModel("google/gemini-3.8-flash-lite-tts", "3.8 Flash-Lite TTS", 0.009),
        )

        val voices = listOf(
            "Zephyr" to "Bright", "Puck" to "Upbeat", "Charon" to "Informative", "Kore" to "Firm",
            "Fenrir" to "Excitable", "Leda" to "Youthful", "Orus" to "Firm", "Aoede" to "Breezy",
            "Callirrhoe" to "Easy-going", "Autonoe" to "Bright", "Enceladus" to "Breathy", "Iapetus" to "Clear",
            "Umbriel" to "Easy-going", "Algieba" to "Smooth", "Despina" to "Smooth", "Erinome" to "Clear",
            "Algenib" to "Gravelly", "Rasalgethi" to "Informative", "Laomedeia" to "Upbeat", "Achernar" to "Soft",
            "Alnilam" to "Firm", "Schedar" to "Even", "Gacrux" to "Mature", "Pulcherrima" to "Forward",
            "Achird" to "Friendly", "Zubenelgenubi" to "Casual", "Vindemiatrix" to "Gentle", "Sadachbia" to "Lively",
            "Sadaltager" to "Knowledgeable", "Sulafat" to "Warm",
        ).map { SpeechVoice(it.first, it.second) }

        fun load(prefs: SharedPreferences) = SpeechSettings(
            model = prefs.getString(MODEL, null)?.ifBlank { null } ?: OpenRouterTts.DEFAULT_MODEL,
            voice = prefs.getString(VOICE, null)?.ifBlank { null } ?: OpenRouterTts.DEFAULT_VOICE,
            speed = clampSpeed(prefs.getFloat(SPEED, 1f)),
            instructions = prefs.getString(INSTRUCTIONS, null)?.ifBlank { null } ?: DEFAULT_INSTRUCTIONS,
        )

        fun clampSpeed(speed: Float): Float = speed.coerceIn(0.25f, 4f)

        /** One tap on − or +: the next tenth, within the Mac's range. */
        fun step(speed: Float, steps: Int): Float = clampSpeed(((speed + steps * 0.1f) * 10).roundToInt() / 10f)

        fun speedLabel(speed: Float): String = String.format(java.util.Locale.US, "%.1fx", speed)

        /** "Bright Narrator", or "Your own" for a style written on the Mac. */
        fun styleTitle(instructions: String): String =
            styles.firstOrNull { it.instructions == instructions }?.title ?: "Your own"
    }
}
