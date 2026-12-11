package com.voiceflow.mobile

import android.app.Activity
import android.app.AlertDialog
import android.os.Build
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView
import org.json.JSONArray
import java.text.DateFormat
import java.util.Date
import java.util.concurrent.Executors
import kotlin.concurrent.thread

class CloudSettingsActivity : Activity() {
    private val executor = Executors.newSingleThreadExecutor()
    private lateinit var root: LinearLayout
    private lateinit var status: TextView
    private lateinit var cloud: CloudSync
    private var challenge: CloudChallenge? = null
    private var loginClient: CloudHTTP? = null
    private var busy = false
    private val ui by lazy { Ui(this) }
    private val primary = Palette.text
    private val accent = Palette.accent
    private var tab = VOICE
    private var voice: VoiceSettings? = null

    private fun dp(n: Int) = ui.dp(n)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        cloud = CloudSync(applicationContext)
        tab = savedInstanceState?.getInt(TAB) ?: VOICE
        render()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putInt(TAB, tab)
    }

    override fun onDestroy() {
        closeVoice()
        executor.shutdownNow()
        super.onDestroy()
    }

    private fun label(text: String, size: Float = 14f, strong: Boolean = false): TextView =
        ui.text(text, size, if (strong) primary else Palette.textDim, bold = strong).apply {
            setPadding(0, dp(8), 0, dp(8))
            setTextIsSelectable(true)
        }

    private fun action(title: String, body: () -> Unit): TextView = ui.text(title, 15f, accent, bold = true).apply {
        minHeight = dp(48)
        gravity = Gravity.CENTER_VERTICAL
        background = ui.ripple(ui.round(Palette.card, 14))
        setPadding(dp(14), dp(6), dp(14), dp(6))
        setOnClickListener { if (!busy) body() }
        root.addView(this, ui.full(top = 4, bottom = 4))
    }

    private fun field(hint: String, value: String = "", kind: Int = InputType.TYPE_CLASS_TEXT): EditText = EditText(this).apply {
        this.hint = hint
        setText(value)
        inputType = kind
        setTextColor(primary)
        setHintTextColor(Palette.textDim)
        textSize = 15f
        root.addView(this, LinearLayout.LayoutParams(-1, -2))
    }

    private fun section(title: String) {
        root.addView(label(title, 17f, true), ui.full(top = 12))
    }

    private fun work(message: String, body: () -> String?) {
        if (busy) return
        busy = true
        say(message)
        executor.execute {
            val result = runCatching(body)
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                busy = false
                if (result.isSuccess) {
                    render()
                    result.getOrNull()?.let(::say)
                } else {
                    say((result.exceptionOrNull() as? CloudFailure)?.message
                        ?: "Could not finish. Your data remains saved on this phone.")
                }
            }
        }
    }

    private fun render() {
        closeVoice()
        val page = ui.column().apply {
            setPadding(dp(16), dp(10), dp(16), 0)
            setBackgroundColor(Palette.bg)
        }
        val head = ui.row()
        head.addView(ui.text("‹", 30f, accent).apply {
            contentDescription = "Back"
            gravity = Gravity.CENTER
            setOnClickListener { finish() }
        }, LinearLayout.LayoutParams(dp(44), dp(48)))
        head.addView(ui.text("Settings", 24f, bold = true))
        page.addView(head)
        page.addView(ui.segments(TABS, tab) { if (it != tab) { tab = it; render() } }, ui.full(top = 4, bottom = 6))
        status = label("", 14f)
        root = ui.column().apply { setPadding(0, 0, 0, dp(30)) }
        page.addView(status, ui.full(side = 4))
        page.addView(ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            addView(root)
        }, LinearLayout.LayoutParams(-1, 0, 1f))
        setContentView(page)
        say(null)
        when (tab) {
            VOICE -> buildVoice()
            CHAT -> buildChat()
            SYNC -> buildSync()
            else -> buildKeys()
        }
        root.addView(ui.text("Voice Flow ${version()}", 12f, Palette.textDim).apply { gravity = Gravity.CENTER }, ui.full(top = 26))
    }

    private fun say(message: String?) {
        status.text = message.orEmpty()
        status.visibility = if (message.isNullOrEmpty()) View.GONE else View.VISIBLE
    }

    private fun version(): String = runCatching { packageManager.getPackageInfo(packageName, 0).versionName }.getOrNull().orEmpty()

    private fun closeVoice() {
        voice?.let {
            ReadAloud.listeners.remove(it)
            it.close()
        }
        voice = null
    }

    private fun buildVoice() {
        val prefs = cloud.preferences.prefs
        val words = runCatching {
            val values = JSONArray(prefs.getString("vocabulary", "[]"))
            List(values.length()) { values.getString(it) }
        }.getOrDefault(emptyList())
        val settings = VoiceSettings(this, words, ::saveVocabulary)
        voice = settings
        ReadAloud.listeners.add(settings)
        root.addView(settings.view)
    }

    private fun saveVocabulary(words: List<String>) = work("Saving…") {
        capturePreference(CloudEdit(CloudCollection.PREFERENCES, "vocabulary", CloudPayload.Vocabulary(words)))
        if (!cloud.preferences.prefs.edit().putString("vocabulary", JSONArray(words).toString()).commit()) throw CloudFailure.Storage()
        SyncJob.request(this)
        null
    }

    private fun capturePreference(edit: CloudEdit) {
        edit.payload?.validate(edit.collection, edit.recordId)
        cloud.capture(listOf(edit))
    }

    private fun buildChat() {
        val model = cloud.preferences.prefs.getString("agent_model", null)?.ifBlank { null } ?: Assistant.DEFAULT_MODEL
        val value = ui.value(model.substringAfter('/'))
        root.addView(ui.group("Chat", listOf(
            ui.setting("Model", value) {
                SearchableList(this, "Chat model", "Search models or paste an id…", ChatModels.including(model), model, VoiceSettings::typedModel) {
                    saveChatModel(it)
                }.show()
            },
            ui.note("Answers in Chat come from OpenRouter with this phone's key."),
        )))
        fun name() = ChatModels.choices.firstOrNull { it.id == model }?.let { value.text = "${it.title}  ›" }
        name()
        val base = OpenRouterEndpoint.base(this)
        thread(isDaemon = true, name = "chat-models") {
            ChatModels.refresh(base)
            runOnUiThread { if (!isDestroyed) name() }
        }
    }

    private fun saveChatModel(model: String) = work("Saving…") {
        capturePreference(CloudEdit(CloudCollection.PREFERENCES, "agent_model", CloudPayload.Model(model)))
        if (!cloud.preferences.prefs.edit().putString("agent_model", model).commit()) throw CloudFailure.Storage()
        SyncJob.request(this)
        null
    }

    private fun syncStatus(): String {
        val prefs = cloud.preferences.prefs
        if (cloud.preferences.transport != SyncTransport.LOCAL) {
            return runCatching { cloud.status() }.getOrDefault("Local data is retained. Review sync settings.")
        }
        if (!prefs.getBoolean("paired", false)) return "Not paired with a Mac"
        val last = prefs.getLong("sync_last_success", 0)
        return if (last == 0L) "Paired, not synced yet"
        else "Synced with your Mac · " + DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(last))
    }

    private fun buildSync() {
        say(syncStatus())
        val group = RadioGroup(this)
        val choices = listOf(
            SyncTransport.OFF to "Local only",
            SyncTransport.CLOUD to "Atika cloud",
            SyncTransport.LOCAL to "Paired Mac · local Wi-Fi",
        )
        choices.forEachIndexed { index, (_, title) ->
            group.addView(RadioButton(this).apply {
                id = index + 100
                text = title
                textSize = 15f
                minHeight = dp(48)
                setTextColor(primary)
            })
        }
        group.check(choices.indexOfFirst { it.first == cloud.preferences.transport } + 100)
        root.addView(group)
        group.setOnCheckedChangeListener { _, selected ->
            val mode = choices.getOrNull(selected - 100)?.first ?: return@setOnCheckedChangeListener
            work("Changing sync transport…") {
                synchronized(SyncClient.syncLock) {
                    cloud.preferences.transport = mode
                    if (mode == SyncTransport.CLOUD && cloud.credentials() != null) cloud.importLegacy(refresh = true)
                }
                SyncJob.schedule(this)
                if (mode == SyncTransport.CLOUD) SyncJob.request(this)
                if (mode == SyncTransport.LOCAL && !cloud.preferences.prefs.getBoolean("paired", false)) {
                    "Return to Voice Flow to pair this phone with your Mac."
                } else {
                    null
                }
            }
        }
        if (cloud.preferences.transport == SyncTransport.CLOUD) {
            buildCloud()
        } else if (cloud.preferences.transport == SyncTransport.LOCAL) {
            root.addView(label("Your existing pairing stays saved. Only the selected transport delivers changes."))
            action("Sync with paired Mac") {
                work("Connecting to Mac…") { SyncClient(this, Store(this), Keys(this)).sync("settings") }
            }
        }
        root.addView(label("Dictation text, finished conversations, special words, your model choice and the cleanup switch sync. Recordings and attachments stay on the device that made them.", 12.5f))
    }

    private fun buildCloud() {
        section("Atika account")
        val credentials = runCatching { cloud.credentials() }.getOrNull()
        val selectionPartition = credentials?.takeIf { cloud.configured() }?.partition
        root.addView(label("Choose what this phone uploads. Unselected data and queued edits remain local. Cloud history stays available to read."))
        listOf(
            "Dictation text" to setOf(CloudCollection.DICTATIONS),
            "Completed conversations" to setOf(CloudCollection.THREADS, CloudCollection.MESSAGES),
            "Vocabulary, model & cleanup" to setOf(CloudCollection.PREFERENCES),
        ).forEach { (title, collections) ->
            root.addView(android.widget.CheckBox(this).apply {
                text = title
                setTextColor(primary)
                isChecked = cloud.preferences.included(selectionPartition).containsAll(collections)
                setOnCheckedChangeListener { _, checked ->
                    work("Saving upload selection…") {
                        synchronized(SyncClient.syncLock) {
                            val selected = cloud.preferences.included(selectionPartition).toMutableSet()
                            if (checked) selected.addAll(collections) else selected.removeAll(collections)
                            cloud.preferences.setIncluded(selected, selectionPartition)
                        }
                        if (selectionPartition != null) SyncJob.request(this@CloudSettingsActivity)
                        "Upload selection saved."
                    }
                }
            })
        }
        if (credentials != null && cloud.configured()) {
            root.addView(label(credentials.email, 16f, true))
            root.addView(label("${credentials.origin}\nThis Android device: ${credentials.deviceId}"))
            action("Sync now") {
                work("Syncing…") {
                    val result = cloud.sync("settings")
                    if (cloud.hasDelivery()) SyncJob.request(this)
                    result
                }
            }
            action("Sign out · keep local data") {
                work("Signing out…") {
                    synchronized(SyncClient.syncLock) { cloud.client().logout() }
                    cloud.preferences.prefs.edit().putBoolean(cloud.preferences.statusKey("auth_required"), true).commit()
                    "Signed out. This account’s local data and queued changes are retained."
                }
            }
        } else {
            val pending = challenge
            if (pending == null) {
                val origin = field("Atika address", cloud.preferences.origin, InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI)
                val email = field("Email", cloud.preferences.prefs.getString("cloud_email", "") ?: "", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS)
                action("Send sign-in code") {
                    val address = origin.text.toString()
                    val mail = email.text.toString().trim()
                    work("Requesting your sign-in code…") {
                        val api = CloudHTTP(address, cloud.vault)
                        val next = api.start(mail)
                        loginClient = api
                        challenge = next
                        "Enter the code sent to ${next.email}."
                    }
                }
            } else {
                root.addView(label("Enter the code sent to ${pending.email}."))
                val code = field("Sign-in code", kind = InputType.TYPE_CLASS_NUMBER)
                action("Sign in and sync") {
                    val value = code.text.toString().trim()
                    work("Signing in…") {
                        val next = (loginClient ?: throw CloudFailure.SignIn()).complete(pending, value, "${Build.MANUFACTURER} ${Build.MODEL}")
                        synchronized(SyncClient.syncLock) {
                            cloud.preferences.use(next)
                            cloud.importLegacy()
                        }
                        challenge = null
                        loginClient = null
                        SyncJob.schedule(this)
                        SyncJob.request(this)
                        "Signed in. Local edits are saved and queued for cloud sync."
                    }
                }
                action("Use another email or request a new code") {
                    challenge = null
                    loginClient = null
                    render()
                }
            }
        }
        val state = runCatching { cloud.state() }.getOrNull() ?: return
        root.addView(label("${state.records.size} retained records · ${state.pendingCount} queued edits · ${state.conflicts.size} conflicts"))
        if (state.reviewCopies.any { !it.corrected }) section("Saved on this phone · needs review")
        state.reviewCopies.filter { !it.corrected }.forEach { review ->
            action("Review ${review.collection.wire} · ${review.recordId.take(18)}") {
                val value = org.json.JSONObject(review.portableJSON)
                val content = label(
                    "This copy exceeds the portable record limits or has unsupported fields. It stays saved here while other records sync. A valid edit replaces it for delivery; this original is retained.\n\n" +
                        value.optString("text", review.portableJSON),
                    14f,
                    true,
                )
                val dialog = AlertDialog.Builder(this)
                    .setTitle("Local review copy")
                    .setView(ScrollView(this).apply { setPadding(dp(20), 0, dp(20), 0); addView(content) })
                    .setPositiveButton("Close", null)
                if (value.has("text")) {
                    dialog.setNegativeButton("Edit text") { _, _ ->
                        val editor = EditText(this).apply {
                            setText(value.optString("text", ""))
                            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
                        }
                        AlertDialog.Builder(this)
                            .setTitle("Correct retained text")
                            .setView(editor)
                            .setNegativeButton("Cancel", null)
                            .setPositiveButton("Save") { _, _ ->
                                val corrected = editor.text.toString()
                                work("Saving corrected copy…") {
                                    value.put("text", corrected)
                                    cloud.capture(listOf(CloudEdit(review.collection, review.recordId, CloudPayload.local(review.collection, review.recordId, value))))
                                    SyncJob.request(this)
                                    "Saved. The original copy is retained."
                                }
                            }.show()
                    }
                }
                dialog.show()
            }
        }
        if (state.requiresBaselineReview) {
            root.addView(label("The cloud history was restored or replaced. Reloading starts its cursor again while retaining your local values, queued edits and conflict copies."))
            action("Review and reload cloud baseline") {
                AlertDialog.Builder(this)
                    .setTitle("Reload cloud baseline?")
                    .setMessage("Your local changes remain saved. Conflicting cloud revisions will need review.")
                    .setNegativeButton("Cancel", null)
                    .setPositiveButton("Reload") { _, _ ->
                        work("Reloading cloud history…") {
                            val partition = cloud.preferences.partition ?: throw CloudFailure.SignIn()
                            cloud.engine.resetBaseline(partition)
                            SyncJob.request(this)
                            null
                        }
                    }.show()
            }
        }
        if (state.conflicts.isNotEmpty()) section("Conflicts")
        state.conflicts.forEach { conflict ->
            action("Review ${conflict.collection.wire} · ${conflict.recordId.take(18)}") { inspectConflict(conflict) }
        }
        val deleted = state.records.values.filter { it.payload == null && it.remote?.deletedAt != null && it.lastLivePayload != null }
        if (deleted.isNotEmpty()) section("Deleted records")
        deleted.forEach { row ->
            action("Restore ${row.collection.wire} · ${row.recordId.take(18)}") {
                AlertDialog.Builder(this)
                    .setTitle("Restore this cloud record?")
                    .setMessage(preview(row.lastLivePayload))
                    .setNegativeButton("Cancel", null)
                    .setPositiveButton("Restore") { _, _ ->
                        work("Saving restore…") {
                            cloud.capture(listOf(CloudEdit(row.collection, row.recordId, row.lastLivePayload, restore = true)))
                            SyncJob.request(this)
                            "Restore queued."
                        }
                    }.show()
            }
        }
        val threads = state.records.values.filter { it.collection == CloudCollection.THREADS && it.payload is CloudPayload.Thread }
        if (threads.isNotEmpty()) section("Cloud threads")
        root.addView(label("Cloud conversations are available to read here. They do not silently replace the phone assistant’s current conversation."))
        threads.sortedBy { (it.payload as CloudPayload.Thread).title }.forEach { row ->
            action((row.payload as CloudPayload.Thread).title) { showThread(row.recordId) }
        }
    }

    private fun inspectConflict(conflict: CloudConflict) {
        work("Loading the latest cloud copy…") {
            val remote = cloud.client().record(conflict.collection, conflict.recordId)
            val local = cloud.state()?.records?.get(CloudEngine.key(conflict.collection, conflict.recordId))?.payload
            runOnUiThread {
                val text = "THIS DEVICE\n${preview(local)}\n\nCLOUD\n${preview(remote.payload)}\n\nRETAINED PROPOSAL\n${preview(conflict.proposed.payload)}"
                AlertDialog.Builder(this)
                    .setTitle("Choose the version to keep")
                    .setMessage(text)
                    .setNeutralButton("Use this device") { _, _ -> resolve(conflict, remote, CloudResolution.THIS_DEVICE) }
                    .setNegativeButton("Use cloud") { _, _ -> resolve(conflict, remote, CloudResolution.CLOUD) }
                    .setPositiveButton("Use proposal") { _, _ -> resolve(conflict, remote, CloudResolution.PROPOSAL) }
                    .show()
            }
            null
        }
    }

    private fun resolve(conflict: CloudConflict, remote: CloudRecord, choice: CloudResolution) = work("Saving conflict resolution…") {
        val partition = cloud.preferences.partition ?: throw CloudFailure.SignIn()
        cloud.engine.resolve(conflict, remote, choice, partition)
        SyncJob.request(this)
        "Resolution queued. Concurrent changes remain protected."
    }

    private fun preview(payload: CloudPayload?): String = when (payload) {
        null -> "Deleted"
        is CloudPayload.Dictation -> payload.text
        is CloudPayload.Message -> payload.text
        is CloudPayload.Thread -> payload.title
        else -> payload.json().toString()
    }.take(10_000)

    private fun showThread(id: String) {
        val state = cloud.state() ?: return
        val messages = state.records.values.filter { (it.payload as? CloudPayload.Message)?.threadId == id }
            .sortedBy { (it.payload as CloudPayload.Message).createdAt }
        val text = messages.joinToString("\n\n") { row ->
            val value = row.payload as CloudPayload.Message
            "${value.role.uppercase()} · ${row.recordId}\n${value.parentMessageId?.let { "Replies to $it\n" } ?: ""}${value.text}"
        }.ifBlank { "No completed messages have synced yet." }
        val content = label(text, 14f, true)
        AlertDialog.Builder(this)
            .setTitle((state.records["threads:$id"]?.payload as? CloudPayload.Thread)?.title ?: "Cloud thread")
            .setView(ScrollView(this).apply { setPadding(dp(20), 0, dp(20), 0); addView(content) })
            .setPositiveButton("Close", null)
            .show()
    }

    private fun buildKeys() {
        val keys = Keys(this)
        fun saved(name: String) = !keys.load(name).isNullOrBlank()
        val hidden = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        fun key(title: String, note: String, name: String) {
            root.addView(label(if (saved(name)) "$title · saved" else "$title · missing", 15f, true), ui.full(top = 8))
            root.addView(label(note, 12.5f))
            val entry = field(if (saved(name)) "Paste a new key to replace it" else "Paste the key", kind = hidden)
            action("Save") {
                val value = entry.text.toString().trim()
                if (value.isBlank()) return@action
                work("Saving the key…") {
                    keys.saveDurable(name, value)
                    "$title key saved on this phone."
                }
            }
        }
        key("OpenRouter", "Dictation, chat and read aloud.", Keys.AGENT)
        key("OpenAI", "Only for dictation with OpenAI.", Keys.OPENAI)
        root.addView(label("Keys stay in Android secure storage and never go to the cloud. A paired Mac fills them in.", 12.5f), ui.full(top = 10))
    }

    private companion object {
        const val TAB = "settings_tab"
        const val VOICE = 0
        const val CHAT = 1
        const val SYNC = 2
        val TABS = listOf("Voice", "Chat", "Sync", "Keys")
    }
}
