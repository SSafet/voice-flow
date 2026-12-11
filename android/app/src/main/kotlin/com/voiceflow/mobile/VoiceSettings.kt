package com.voiceflow.mobile

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.text.InputType
import android.text.format.Formatter
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.Toast
import java.util.Locale
import kotlin.concurrent.thread

/** Dictation and read aloud. Every choice is saved when it is made. */
class VoiceSettings(
    private val activity: Activity,
    private val vocabulary: List<String>,
    private val onVocabulary: (List<String>) -> Unit,
) : ReadAloud.Listener {
    private val ui = Ui(activity)
    private val prefs = activity.getSharedPreferences("app", Context.MODE_PRIVATE)
    private val keys = Keys(activity)
    private val store = Store(activity)
    private val catalog = OpenRouterTranscriptionCatalog.shared(activity)
    private val preview = ui.text("", 14f, Palette.accent, bold = true)
    val view: LinearLayout = ui.column()

    init {
        build()
        thread(isDaemon = true, name = "transcription-models") {
            if (catalog.refreshIfStale()) activity.runOnUiThread { if (!activity.isDestroyed) build() }
        }
    }

    private fun build() {
        view.removeAllViews()
        view.addView(dictation())
        view.addView(readAloud())
    }

    private fun save(name: String, value: String) {
        prefs.edit().putString(name, value).apply()
        build()
    }

    // ── Dictation ──

    private val provider get() = DictationProvider.parse(prefs.getString("dictation_provider", null))

    private fun dictation(): View {
        val providers = DictationProvider.entries
        val model = Transcriber.sanitizeModel(provider, prefs.getString("dictation_model", null))
        val choices = modelChoices(model)
        val rows = mutableListOf<View>()
        rows += ui.column().apply {
            setPadding(ui.dp(8), ui.dp(8), ui.dp(8), ui.dp(8))
            addView(ui.segments(providers.map { it.label }, providers.indexOf(provider)) { pickProvider(providers[it]) }.apply {
                background = ui.round(Palette.cardHi, 14)
            })
        }
        rows += ui.setting("Model", ui.value(choices.first { it.id == model }.title)) { pickModel(choices, model) }
        rows += ui.setting("Special words", ui.value(if (vocabulary.isEmpty()) "Add" else "${vocabulary.size}")) { editVocabulary() }
        rows += ui.switch("Drop fillers (um, uh)", prefs.getBoolean("dictation_drop_fillers", true)) {
            prefs.edit().putBoolean("dictation_drop_fillers", it).apply()
        }
        rows += ui.switch("Polish with AI, slower", prefs.getBoolean("llm_cleanup_enabled", false)) {
            prefs.edit().putBoolean("llm_cleanup_enabled", it).apply()
        }
        rows += ui.setting("Keep audio", ui.value(daysLabel(store.keepAudioDays))) { pickDays() }
        val kept = store.recordings.kept()
        if (kept.isNotEmpty()) {
            val size = Formatter.formatShortFileSize(activity, kept.sumOf { it.file.length() })
            rows += ui.setting("${count(kept)} · $size", ui.pill("Delete all", Palette.red, Palette.cardHi) {
                confirmDelete(kept) { store.recordings.delete(it) }
            })
        }
        rows += ui.note(listOfNotNull(macNote(), delivery()).joinToString("\n"))
        return ui.group("Dictation", rows)
    }

    private fun daysLabel(days: Int) = if (days == 0) "Don't keep" else "$days days"

    private fun count(kept: List<KeptRecording>) = if (kept.size == 1) "1 recording" else "${kept.size} recordings"

    /** Audio whose words are saved. What was not sent is never deleted by a setting. */
    private fun pickDays() {
        val choices = listOf(0, 7, 30, 90).map { Choice("$it", daysLabel(it)) }
        SearchableList(activity, "Keep audio after the words are saved", "", choices, "${store.keepAudioDays}") { picked ->
            val days = picked.toInt()
            val tooOld = store.recordings.tooOld(days)
            fun use() {
                store.keepAudioDays = days
                build()
            }
            if (tooOld.isEmpty()) use()
            else confirmDelete(tooOld) {
                store.recordings.delete(it)
                use()
            }
        }.show()
    }

    private fun confirmDelete(kept: List<KeptRecording>, delete: (List<String>) -> Unit) {
        AlertDialog.Builder(activity).setTitle("Delete ${count(kept)}?").setMessage("The words stay.")
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Delete") { _, _ ->
                delete(kept.map { it.file.name })
                build()
            }.show()
    }

    private fun modelChoices(current: String): List<Choice> = when (provider) {
        DictationProvider.OPENROUTER -> catalog.choices(current).map {
            Choice(it.id, it.name, it.priceLabel, if (it.keyterms) null else "no special words")
        }
        DictationProvider.OPENAI -> (openAi + Choice(current, current)).distinctBy { it.id }
    }

    private fun pickProvider(chosen: DictationProvider) {
        if (chosen == provider) return
        val edit = prefs.edit()
        prefs.getString("dictation_model", null)?.let { edit.putString("dictation_model.${provider.wire}", it) }
        val model = Transcriber.sanitizeModel(chosen, prefs.getString("dictation_model.${chosen.wire}", null))
        edit.putString("dictation_provider", chosen.wire).putString("dictation_model", model).apply()
        build()
    }

    private fun pickModel(choices: List<Choice>, current: String) = SearchableList(
        activity, "Dictation model", "Search models or paste an id…", choices, current, ::typedModel,
    ) { save("dictation_model", it) }.show()

    private fun delivery(): String {
        val usesOpenRouter = provider == DictationProvider.OPENROUTER
        return if (usesOpenRouter) "Sends the recording in pieces when you stop · ${catalog.models.size} models"
        else "Uploads the whole recording when you stop"
    }

    /** Says why the phone dictates with something else than the Mac, or than the provider chosen here. */
    private fun macNote(): String? {
        val mac = prefs.getString(SyncSettingsApplicator.MAC_DICTATION_PROVIDER, null)
        val resolved = dictationProviderInUse() ?: return "Add a key under Keys to dictate."
        return when {
            resolved != provider -> "${provider.label} has no key here, so dictation uses ${resolved.label}."
            mac != null && DictationProvider.onPhone(mac) == null ->
                "Your Mac uses ${DictationProvider.macLabel(mac)}, which this phone doesn't have. Dictation here uses ${provider.label}."
            else -> null
        }
    }

    private fun dictationProviderInUse(): DictationProvider? = Transcriber.resolveConfig(
        preferredProvider = provider, preferredModel = null,
        openRouterKey = keys.load(Keys.AGENT), openAiKey = keys.load(Keys.OPENAI),
        vocabulary = emptyList(), dropFillers = true, llmCleanupEnabled = false, openRouterModels = emptyList(),
    )?.provider

    private fun editVocabulary() = edit("Special words", "One name or term per line", vocabulary.joinToString("\n")) { text ->
        onVocabulary(text.split('\n', ',').map { it.trim() }.filter { it.isNotEmpty() }.distinct())
    }

    // ── Read aloud ──

    private fun readAloud(): View {
        val settings = SpeechSettings.load(prefs)
        val models = SpeechSettings.models.map { Choice(it.id, it.name, it.priceLabel) }
            .let { if (it.any { model -> model.id == settings.model }) it else it + Choice(settings.model, settings.model) }
        val voices = SpeechSettings.voices.map { Choice(it.id, "${it.id} · ${it.character}") }
            .let { if (it.any { voice -> voice.id == settings.voice }) it else it + Choice(settings.voice, settings.voice) }
        val rows = mutableListOf<View>()
        rows += ui.setting("Voice", ui.row().apply {
            addView(ui.value(settings.voice))
            addView(detached(preview).apply {
                gravity = android.view.Gravity.CENTER
                minHeight = ui.dp(36)
                background = ui.ripple(ui.round(Palette.accentSoft, 10))
                setPadding(ui.dp(12), 0, ui.dp(12), 0)
                setOnClickListener { playPreview() }
            }, ui.wrap(start = 12))
        }) {
            SearchableList(activity, "Voice", "Search voices…", voices, settings.voice) { save(SpeechSettings.VOICE, it) }.show()
        }
        rows += ui.setting("Model", ui.value(models.first { it.id == settings.model }.let { "${it.title} · ${it.detail}" })) {
            SearchableList(activity, "Read-aloud model", "Search models…", models, settings.model) { save(SpeechSettings.MODEL, it) }.show()
        }
        rows += ui.setting("Speed", speedStepper(settings.speed))
        rows += ui.setting("Style", ui.value(SpeechSettings.styleTitle(settings.instructions))) { pickStyle(settings.instructions) }
        if (prefs.getString(SyncSettingsApplicator.MAC_SPEECH_PROVIDER, null) == "openai") {
            rows += ui.note("Your Mac reads with OpenAI. This phone reads with Gemini through OpenRouter.")
        }
        readingChanged(ReadAloud.reading)
        return ui.group("Read aloud", rows)
    }

    private fun <V : View> detached(view: V): V = view.also { (it.parent as? ViewGroup)?.removeView(it) }

    private fun speedStepper(speed: Float): View = ui.row().apply {
        val label = ui.text(SpeechSettings.speedLabel(speed), 14f, bold = true).apply {
            gravity = android.view.Gravity.CENTER
            minWidth = ui.dp(48)
        }
        fun step(sign: String, words: String, steps: Int) = ui.text(sign, 18f, Palette.accent, bold = true).apply {
            gravity = android.view.Gravity.CENTER
            contentDescription = words
            background = ui.ripple(ui.round(Palette.accentSoft, 10))
            setOnClickListener {
                ReadAloud.stepSpeed(activity, steps)
                label.text = SpeechSettings.speedLabel(SpeechSettings.load(prefs).speed)
            }
        }
        val size = LinearLayout.LayoutParams(ui.dp(44), ui.dp(36))
        addView(step("−", "Slower", -1), size)
        addView(label)
        addView(step("+", "Faster", 1), LinearLayout.LayoutParams(size))
    }

    private fun pickStyle(current: String) {
        val own = "own"
        val known = SpeechSettings.styles.firstOrNull { it.instructions == current }
        val choices = SpeechSettings.styles.map { Choice(it.title, it.title) } + Choice(own, "Your own…")
        SearchableList(activity, "Speaking style", "", choices, known?.title ?: own) { picked ->
            val style = SpeechSettings.styles.firstOrNull { it.title == picked }
            if (style != null) save(SpeechSettings.INSTRUCTIONS, style.instructions)
            else edit("Speaking style", "The tone and pace you want", current) {
                save(SpeechSettings.INSTRUCTIONS, it.trim().ifEmpty { SpeechSettings.DEFAULT_INSTRUCTIONS })
            }
        }.show()
    }

    private fun playPreview() {
        val sentence = if (Locale.getDefault().language == "bg") "Здравей! Така звучи гласът, който избра за четене на глас."
        else "Hi! This is how the voice you picked sounds when it reads aloud."
        ReadAloud.toggle(activity, PREVIEW, "Voice preview", sentence)?.let(::readingFailed)
    }

    override fun readingChanged(reading: Reading?) {
        preview.text = if (reading?.id == PREVIEW) "■ Stop" else "▶ Preview"
    }

    override fun readingFailed(message: String) = Toast.makeText(activity, message, Toast.LENGTH_LONG).show()

    /** The preview belongs to this screen. A reading that started elsewhere goes on. */
    fun close() {
        if (ReadAloud.reading?.id == PREVIEW) ReadAloud.stop()
    }

    private fun edit(title: String, hint: String, text: String, onSave: (String) -> Unit) {
        val field = EditText(activity).apply {
            this.hint = hint
            setText(text)
            setSelection(text.length)
            textSize = 15f
            setTextColor(Palette.text)
            setHintTextColor(Palette.textDim)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            maxLines = 10
        }
        val frame = FrameLayout(activity).apply {
            setPadding(ui.dp(20), ui.dp(8), ui.dp(20), 0)
            addView(field)
        }
        AlertDialog.Builder(activity).setTitle(title).setView(frame)
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Save") { _, _ -> onSave(field.text.toString()) }
            .show()
    }

    companion object {
        private const val PREVIEW = "preview"

        private val openAi = listOf(
            Choice("gpt-transcribe", "GPT Transcribe", priceLabel(0.0045)),
            Choice("gpt-4o-mini-transcribe", "GPT-4o mini Transcribe", priceLabel(0.003)),
        )

        /** A model id that the list does not have. */
        fun typedModel(query: String): Choice? =
            if ('/' in query && ' ' !in query) Choice(query, query, "Use this id") else null
    }
}
