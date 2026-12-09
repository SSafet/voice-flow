package com.voiceflow.mobile

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.text.InputType
import android.text.TextUtils
import android.util.Base64
import android.view.Gravity
import android.view.View
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import java.io.ByteArrayOutputStream
import java.io.File
import java.text.DateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.ln
import kotlin.math.sin

class MainActivity : Activity() {
    private val bg = Color.parseColor("#0D0E11")
    private val tabBg = Color.parseColor("#121419")
    private val card = Color.parseColor("#17191F")
    private val cardHi = Color.parseColor("#23262F")
    private val accent = Color.parseColor("#F0A83C")
    private val accentDim = Color.parseColor("#33F0A83C")
    private val textPrimary = Color.parseColor("#F2F2F4")
    private val textDim = Color.parseColor("#8E929E")
    private val red = Color.parseColor("#E25B55")

    private lateinit var store: Store
    private lateinit var keys: Keys
    private lateinit var syncClient: SyncClient
    private lateinit var pairing: Pairing
    private val recorder = Recorder()
    private val dictationExecutor = Executors.newSingleThreadExecutor()
    private val syncExecutor = Executors.newSingleThreadExecutor()
    private val assistantExecutor = Executors.newSingleThreadExecutor()
    private val speechExecutor = Executors.newSingleThreadExecutor()
    private val speechPlayer = SpeechPlayer(speechExecutor)
    private val audioPlayer = LocalAudioPlayer()
    private val main = Handler(Looper.getMainLooper())
    private var netCallback: ConnectivityManager.NetworkCallback? = null

    private var syncVisible = false
    private var syncGeneration = 0
    private fun runBg(exec: java.util.concurrent.ExecutorService, block: () -> Unit) {
        if (!exec.isShutdown) runCatching { exec.execute(block) }
    }

    private val syncRefresh = object : Runnable {
        override fun run() {
            if (!syncVisible) return
            val generation = syncGeneration
            runBg(syncExecutor) {
                quietSync()
                main.post { if (syncVisible && generation == syncGeneration) main.postDelayed(this, 30_000) }
            }
        }
    }
    private val prefs by lazy { getSharedPreferences("app", Context.MODE_PRIVATE) }

    private lateinit var syncStatusPill: TextView
    private lateinit var pages: FrameLayout
    private lateinit var recordPage: LinearLayout
    private lateinit var historyPage: LinearLayout
    private lateinit var chatPage: LinearLayout
    private lateinit var pairPage: LinearLayout
    private lateinit var tabBar: LinearLayout
    private lateinit var tabViews: List<LinearLayout>

    private lateinit var recordButton: FrameLayout
    private lateinit var recordDot: View
    private lateinit var recordRing: View
    private lateinit var recordDotsRow: LinearLayout
    private lateinit var recordDots: List<View>
    private lateinit var micIcon: ImageView
    private lateinit var recordRecoveryContainer: LinearLayout
    private var levelEnv = 0f
    private val levelHist = FloatArray(6)
    private var dotPhase = 0.0

    private val levelTicker = object : Runnable {
        override fun run() {
            if (!recorder.isRecording) return
            val raw = recorder.level()
            val shaped = if (raw < 0.008f) 0f
            else minOf(1f, (ln(raw / 0.008f) / ln(31f)).toFloat())
            levelEnv = if (shaped > levelEnv) {
                levelEnv + (shaped - levelEnv) * 0.45f
            } else {
                levelEnv * 0.86f
            }
            for (i in levelHist.size - 1 downTo 1) levelHist[i] = levelHist[i - 1]
            levelHist[0] = levelEnv
            dotPhase += 0.05 / 2.4
            animateDots(recordDots, baseScale = 1f, ampScale = 0.72f)
            if (::chatRecordDots.isInitialized && chatRecordingBar.visibility == View.VISIBLE) {
                animateDots(chatRecordDots, baseScale = 0.92f, ampScale = 0.48f)
            }
            main.postDelayed(this, 50)
        }
    }

    private fun animateDots(views: List<View>, baseScale: Float, ampScale: Float) {
        views.forEachIndexed { i, dot ->
            val base = baseScale + 0.14f * sin(2.0 * Math.PI * (dotPhase - i / 3.0)).toFloat()
            val voice = levelHist[if (i == 1) 0 else 3]
            val s = base + ampScale * voice
            dot.scaleX = s
            dot.scaleY = s
            dot.alpha = 0.65f + 0.35f * voice
        }
    }

    private lateinit var modeDictate: TextView
    private lateinit var modeIdea: TextView
    private lateinit var recordStatus: TextView
    private lateinit var bubbleSwitch: Switch
    private lateinit var bubbleStatus: TextView
    private lateinit var lastCard: LinearLayout
    private lateinit var lastLabel: TextView
    private lateinit var lastTranscript: TextView
    private lateinit var offlineBanner: TextView
    private var ideaMode = false
    private var chatVoiceCapture = false
    private var quickCapture = false
    private var continueTargetId: String? = null

    private lateinit var historyRecoveryContainer: LinearLayout
    private lateinit var historyList: LinearLayout
    private lateinit var chatList: LinearLayout
    private lateinit var chatScroll: ScrollView
    private lateinit var chatInput: EditText
    private lateinit var chatMicButton: ImageView
    private lateinit var chatRecordingBar: LinearLayout
    private lateinit var chatRecordDots: List<View>
    private lateinit var attachLabel: TextView
    private var pendingImageBase64: String? = null

    private lateinit var pairStatus: TextView
    private var pairingLoopRunning = false

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()
    private fun dpf(v: Int): Float = dp(v).toFloat()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        store = Store(this)
        keys = Keys(this)
        syncClient = SyncClient(this, store, keys)
        pairing = Pairing(this, keys)
        buildUI()
        applyPairedState()
        if (savedInstanceState == null) handleIntent(intent)
        watchConnectivity()
        SyncJob.schedule(this)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        syncVisible = true
        syncGeneration++
        main.removeCallbacks(syncRefresh)
        main.postDelayed(syncRefresh, 30_000)
        applyPairedState()
        refreshRecoveryQueues()
        refreshHistory()
        refreshChat()
        if (prefs.getBoolean("bubble_enabled", false) && !BubbleService.running &&
            Settings.canDrawOverlays(this) &&
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        ) {
            try {
                startForegroundService(Intent(this, BubbleService::class.java))
                prefs.edit().remove("bubble_last_error").apply()
                main.postDelayed({ refreshBubbleRow() }, 400)
            } catch (_: Exception) {
                prefs.edit().putString("bubble_last_error", "Tap to restart floating bubble").apply()
            }
        }
        refreshBubbleRow()
        runBg(dictationExecutor) { processQueue() }
        runBg(syncExecutor) { quietSync() }
    }

    override fun onPause() {
        super.onPause()
        syncVisible = false
        syncGeneration++
        main.removeCallbacks(syncRefresh)
        pairing.stopDiscovery()
        pairingLoopRunning = false
    }

    override fun onStop() {
        super.onStop()
        if (recorder.isRecording && !isChangingConfigurations) {
            stopRecording()
        }
    }

    override fun onDestroy() {
        main.removeCallbacks(levelTicker)
        main.removeCallbacks(syncRefresh)
        pairing.stopDiscovery()
        pairingLoopRunning = false
        if (recorder.isRecording) recorder.stopQuietly()
        audioPlayer.stop()
        speechPlayer.stop()
        netCallback?.let { cb ->
            runCatching {
                (getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager)
                    .unregisterNetworkCallback(cb)
            }
        }
        netCallback = null
        dictationExecutor.shutdownNow()
        syncExecutor.shutdownNow()
        assistantExecutor.shutdownNow()
        speechExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun handleIntent(intent: Intent?) {
        intent ?: return
        val requestedTab = intent.getIntExtra("open_tab", -1)
        if (requestedTab in 0..2) {
            intent.removeExtra("open_tab")
            showTab(requestedTab)
            return
        }
        val viaDictateAlias = intent.component?.className == "com.voiceflow.mobile.Dictate" ||
            intent.action == Intent.ACTION_ASSIST || intent.action == "android.intent.action.VOICE_COMMAND"
        if (viaDictateAlias || intent.getBooleanExtra("start_recording", false)) {
            intent.removeExtra("start_recording")
            quickCapture = true
            showTab(0)
            if (!recorder.isRecording) toggleRecording()
            return
        }
        if (intent.action == Intent.ACTION_SEND) {
            showTab(2)
            intent.getStringExtra(Intent.EXTRA_TEXT)?.let { chatInput.setText(it) }
            @Suppress("DEPRECATION")
            (intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))?.let { attachImage(it) }
        }
    }

    private fun applyPairedState() {
        val cloud = CloudPreferences(this)
        val isPaired = if (cloud.transport == SyncTransport.LOCAL) pairing.paired else cloud.chosen
        if (cloud.transport != SyncTransport.LOCAL && cloud.chosen) {
            pairingLoopRunning = false
            pairing.stopDiscovery()
        }
        pairPage.visibility = if (isPaired) View.GONE else View.VISIBLE
        tabBar.visibility = if (isPaired) View.VISIBLE else View.GONE
        if (!isPaired) {
            listOf(recordPage, historyPage, chatPage).forEach { it.visibility = View.GONE }
            startPairingLoop()
        } else if (recordPage.visibility == View.GONE && historyPage.visibility == View.GONE &&
            chatPage.visibility == View.GONE
        ) {
            showTab(0)
        }
    }

    private fun startPairingLoop() {
        if (pairingLoopRunning) return
        pairingLoopRunning = true
        pairing.startDiscovery()
        pairStatus.text = "Looking for your Mac…"
        fun attempt() {
            if (!pairingLoopRunning) return
            runBg(syncExecutor) {
                val result = pairing.tryPair()
                main.post {
                    if (!pairingLoopRunning) return@post
                    when {
                        result?.startsWith("paired:") == true -> {
                            pairingLoopRunning = false
                            pairing.stopDiscovery()
                            pairStatus.text = "Connected to ${result.removePrefix("paired:")}"
                            Toast.makeText(this, "Paired with ${result.removePrefix("paired:")}", Toast.LENGTH_SHORT).show()
                            runBg(syncExecutor) { quietSync() }
                            applyPairedState()
                        }
                        result == "window-closed" -> {
                            pairStatus.text = "Mac found. Click “Pair Phone” in the\nVoice Flow menu bar to finish"
                            main.postDelayed({ attempt() }, 2500)
                        }
                        else -> {
                            pairStatus.text = "Looking for your Mac…\n(same Wi-Fi, Voice Flow running)"
                            main.postDelayed({ attempt() }, 3000)
                        }
                    }
                }
            }
        }
        attempt()
    }

    private fun roundBg(color: Int, radius: Int): GradientDrawable =
        GradientDrawable().apply { setColor(color); cornerRadius = dpf(radius) }

    private fun ripple(content: GradientDrawable): RippleDrawable =
        RippleDrawable(ColorStateList.valueOf(accentDim), content, null)

    private fun buildUI() {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(bg)
        }
        val topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(18), dp(12), dp(18), dp(8))
        }
        syncStatusPill = TextView(this).apply {
            text = ""
            setTextColor(textDim)
            textSize = 12f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setOnClickListener {
                text = "Syncing…"
                prefs.edit().remove("sync_last_scan").apply()
                runBg(syncExecutor) { quietSync() }
            }
        }
        val settingsButton = TextView(this).apply {
            text = "Settings & sync"
            setTextColor(accent)
            textSize = 14f
            gravity = Gravity.END
            setPadding(dp(12), dp(2), 0, dp(2))
            setOnClickListener { startActivity(Intent(this@MainActivity, CloudSettingsActivity::class.java)) }
        }
        topBar.addView(syncStatusPill, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        topBar.addView(settingsButton)
        root.addView(topBar)

        pages = FrameLayout(this)
        root.addView(pages, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))

        recordPage = buildRecordPage()
        historyPage = buildHistoryPage()
        chatPage = buildChatPage()
        pairPage = buildPairPage()
        listOf(recordPage, historyPage, chatPage, pairPage).forEach {
            it.visibility = View.GONE
            pages.addView(
                it,
                FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT),
            )
        }

        tabBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setBackgroundColor(tabBg)
            setPadding(dp(12), dp(6), dp(12), dp(10))
        }
        val tabs = listOf(
            Pair("Record", R.drawable.ic_mic),
            Pair("History", R.drawable.ic_history),
            Pair("Chat", R.drawable.ic_chat),
        )
        tabViews = tabs.mapIndexed { i, (label, iconRes) ->
            val item = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER
                setPadding(0, dp(6), 0, dp(2))
                setOnClickListener { showTab(i) }
            }
            val icon = ImageView(this).apply {
                setImageResource(iconRes)
                layoutParams = LinearLayout.LayoutParams(dp(22), dp(22))
            }
            val text = TextView(this).apply {
                this.text = label
                textSize = 11f
                gravity = Gravity.CENTER
                setPadding(0, dp(3), 0, 0)
            }
            item.addView(icon)
            item.addView(text)
            tabBar.addView(item, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            item
        }
        root.addView(tabBar, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        setContentView(root)
    }

    private fun showTab(index: Int) {
        val cloud = CloudPreferences(this)
        if (cloud.transport == SyncTransport.LOCAL && !pairing.paired || !cloud.chosen) return
        listOf(recordPage, historyPage, chatPage).forEachIndexed { i, page ->
            page.visibility = if (i == index) View.VISIBLE else View.GONE
        }
        tabViews.forEachIndexed { i, item ->
            val active = i == index
            (item.getChildAt(0) as ImageView).imageTintList =
                ColorStateList.valueOf(if (active) accent else textDim)
            (item.getChildAt(1) as TextView).apply {
                setTextColor(if (active) accent else textDim)
                setTypeface(null, if (active) Typeface.BOLD else Typeface.NORMAL)
            }
        }
        when (index) {
            0 -> refreshRecoveryQueues()
            1 -> {
                refreshRecoveryQueues()
                refreshHistory()
            }
            2 -> refreshChat()
        }
    }

    private fun pageTitle(text: String): TextView = TextView(this).apply {
        this.text = text
        setTextColor(textPrimary)
        textSize = 24f
        setTypeface(null, Typeface.BOLD)
        setPadding(dp(18), dp(8), dp(18), dp(8))
    }

    private fun buildPairPage(): LinearLayout {
        val page = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(32), 0, dp(32), dp(40))
            visibility = View.GONE
        }
        val logo = FrameLayout(this)
        val circle = View(this).apply { background = roundBg(card, 48) }
        logo.addView(circle, FrameLayout.LayoutParams(dp(96), dp(96)))
        val mic = ImageView(this).apply {
            setImageResource(R.drawable.ic_mic)
            imageTintList = ColorStateList.valueOf(accent)
        }
        logo.addView(mic, FrameLayout.LayoutParams(dp(40), dp(40), Gravity.CENTER))
        page.addView(logo, LinearLayout.LayoutParams(dp(96), dp(96)).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            bottomMargin = dp(20)
        })
        page.addView(TextView(this).apply {
            text = "Voice Flow"
            setTextColor(textPrimary)
            textSize = 24f
            setTypeface(null, Typeface.BOLD)
            gravity = Gravity.CENTER
        })
        pairStatus = TextView(this).apply {
            text = "Looking for your Mac…"
            setTextColor(textDim)
            textSize = 14f
            gravity = Gravity.CENTER
            setPadding(0, dp(14), 0, 0)
            setLineSpacing(dpf(2), 1f)
        }
        page.addView(pairStatus)
        page.addView(TextView(this).apply {
            text = "Use local only or Atika cloud"
            setTextColor(accent)
            textSize = 15f
            setPadding(0, dp(24), 0, dp(12))
            setOnClickListener { startActivity(Intent(this@MainActivity, CloudSettingsActivity::class.java)) }
        })
        return page
    }

    private fun buildRecordPage(): LinearLayout {
        val page = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
        }

        offlineBanner = TextView(this).apply {
            text = "Mac unavailable; recordings stay saved and sync later"
            setTextColor(accent)
            textSize = 12f
            gravity = Gravity.CENTER
            background = roundBg(Color.parseColor("#1FF0A83C"), 10)
            setPadding(dp(12), dp(8), dp(12), dp(8))
            visibility = View.GONE
            setOnClickListener {
                text = "Checking local sync…"
                prefs.edit().remove("sync_last_scan").apply()
                runBg(syncExecutor) { quietSync() }
            }
        }
        page.addView(offlineBanner, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply {
            leftMargin = dp(16)
            rightMargin = dp(16)
            topMargin = dp(6)
        })

        recordRecoveryContainer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
        }
        page.addView(recordRecoveryContainer, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply {
            leftMargin = dp(16)
            rightMargin = dp(16)
            topMargin = dp(8)
        })

        page.addView(View(this), LinearLayout.LayoutParams(0, 0, 1f))

        val seg = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            background = roundBg(card, 22)
            setPadding(dp(4), dp(4), dp(4), dp(4))
        }
        fun segButton(label: String, onTap: () -> Unit): TextView = TextView(this).apply {
            text = label
            textSize = 14f
            gravity = Gravity.CENTER
            setPadding(dp(26), dp(9), dp(26), dp(9))
            setOnClickListener { onTap() }
        }
        modeDictate = segButton("Dictate") { ideaMode = false; styleModeRow() }
        modeIdea = segButton("Idea") { ideaMode = true; styleModeRow() }
        seg.addView(modeDictate)
        seg.addView(modeIdea)
        page.addView(seg, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply {
            gravity = Gravity.CENTER_HORIZONTAL
        })
        styleModeRow()

        recordButton = FrameLayout(this).apply { setOnClickListener { toggleRecording() } }
        recordRing = View(this).apply { background = roundBg(accentDim, 82) }
        recordButton.addView(recordRing, FrameLayout.LayoutParams(dp(164), dp(164), Gravity.CENTER))
        recordDot = View(this).apply { background = roundBg(accent, 66) }
        recordButton.addView(recordDot, FrameLayout.LayoutParams(dp(132), dp(132), Gravity.CENTER))
        micIcon = ImageView(this).apply {
            setImageResource(R.drawable.ic_mic)
            imageTintList = ColorStateList.valueOf(bg)
        }
        recordButton.addView(micIcon, FrameLayout.LayoutParams(dp(44), dp(44), Gravity.CENTER))
        recordDots = (0..2).map {
            View(this).apply { background = roundBg(Color.parseColor("#FFF2DD"), 6) }
        }
        recordDotsRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            visibility = View.GONE
        }
        recordDots.forEachIndexed { i, d ->
            recordDotsRow.addView(d, LinearLayout.LayoutParams(dp(12), dp(12)).apply {
                if (i > 0) leftMargin = dp(12)
            })
        }
        recordButton.addView(recordDotsRow, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT, Gravity.CENTER,
        ))
        page.addView(recordButton, LinearLayout.LayoutParams(dp(164), dp(164)).apply {
            topMargin = dp(24)
            gravity = Gravity.CENTER_HORIZONTAL
        })

        recordStatus = TextView(this).apply {
            text = "tap to record"
            setTextColor(textDim)
            gravity = Gravity.CENTER
            textSize = 14f
            setPadding(dp(24), dp(16), dp(24), 0)
        }
        page.addView(recordStatus)

        page.addView(View(this), LinearLayout.LayoutParams(0, 0, 1f))

        val bubbleRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = ripple(roundBg(card, 16))
            setPadding(dp(16), dp(10), dp(12), dp(11))
            setOnClickListener { bubbleRowTapped() }
        }
        val bubbleCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        bubbleCol.addView(TextView(this).apply {
            text = "Floating bubble"
            setTextColor(textPrimary)
            textSize = 14f
            setTypeface(null, Typeface.BOLD)
        })
        bubbleStatus = TextView(this).apply {
            setTextColor(textDim)
            textSize = 11f
            setPadding(0, dp(2), 0, 0)
        }
        bubbleCol.addView(bubbleStatus)
        bubbleRow.addView(bubbleCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        bubbleSwitch = Switch(this).apply {
            setOnCheckedChangeListener { _, checked ->
                if (checked != prefs.getBoolean("bubble_enabled", false)) setBubbleEnabled(checked)
            }
        }
        bubbleRow.addView(bubbleSwitch)
        page.addView(bubbleRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply {
            leftMargin = dp(16)
            rightMargin = dp(16)
            bottomMargin = dp(10)
        })

        lastCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = roundBg(card, 16)
            setPadding(dp(16), dp(12), dp(16), dp(14))
            visibility = View.GONE
            setOnClickListener {
                copyToClipboard(lastTranscript.text.toString())
                Toast.makeText(this@MainActivity, "Copied", Toast.LENGTH_SHORT).show()
            }
        }
        lastLabel = TextView(this).apply {
            setTextColor(textDim)
            textSize = 11f
            letterSpacing = 0.08f
        }
        lastTranscript = TextView(this).apply {
            setTextColor(textPrimary)
            textSize = 15f
            setPadding(0, dp(6), 0, 0)
            setLineSpacing(dpf(2), 1f)
            maxLines = 4
            ellipsize = TextUtils.TruncateAt.END
        }
        lastCard.addView(lastLabel)
        lastCard.addView(lastTranscript)
        page.addView(lastCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply {
            leftMargin = dp(16)
            rightMargin = dp(16)
            bottomMargin = dp(16)
        })
        return page
    }

    private fun styleModeRow() {
        modeDictate.background = if (!ideaMode) roundBg(accent, 18) else null
        modeDictate.setTextColor(if (!ideaMode) bg else textDim)
        modeDictate.setTypeface(null, if (!ideaMode) Typeface.BOLD else Typeface.NORMAL)
        modeIdea.background = if (ideaMode) roundBg(accent, 18) else null
        modeIdea.setTextColor(if (ideaMode) bg else textDim)
        modeIdea.setTypeface(null, if (ideaMode) Typeface.BOLD else Typeface.NORMAL)
    }

    private fun buildHistoryPage(): LinearLayout {
        val page = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        page.addView(pageTitle("History"))
        val scroll = ScrollView(this).apply { isVerticalScrollBarEnabled = false }
        val inner = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), 0, dp(16), dp(16))
        }
        historyRecoveryContainer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
        }
        historyList = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        inner.addView(historyRecoveryContainer, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply { bottomMargin = dp(8) })
        inner.addView(historyList)
        scroll.addView(inner)
        page.addView(scroll, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        return page
    }

    private fun buildChatPage(): LinearLayout {
        val page = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        chatScroll = ScrollView(this).apply { isVerticalScrollBarEnabled = false }
        chatList = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(10), dp(14), dp(14))
        }
        chatScroll.addView(chatList)
        page.addView(chatScroll, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))

        chatRecordingBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = roundBg(card, 14)
            setPadding(dp(14), dp(8), dp(10), dp(8))
            visibility = View.GONE
        }
        val dotsWrap = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        chatRecordDots = (0..2).map { idx ->
            View(this).apply { background = roundBg(accent, 4) }.also { d ->
                dotsWrap.addView(d, LinearLayout.LayoutParams(dp(7), dp(7)).apply {
                    if (idx > 0) leftMargin = dp(5)
                })
            }
        }
        val recText = TextView(this).apply {
            text = "Recording voice…"
            setTextColor(textPrimary)
            textSize = 13f
            setPadding(dp(10), 0, 0, 0)
        }
        val cancelRec = TextView(this).apply {
            text = "Cancel"
            setTextColor(textDim)
            textSize = 13f
            setPadding(dp(10), dp(4), dp(10), dp(4))
            setOnClickListener { cancelRecording() }
        }
        val stopRec = TextView(this).apply {
            text = "Done"
            setTextColor(bg)
            textSize = 13f
            setTypeface(null, Typeface.BOLD)
            background = roundBg(accent, 12)
            setPadding(dp(12), dp(4), dp(12), dp(4))
            setOnClickListener { stopRecording() }
        }
        chatRecordingBar.addView(dotsWrap)
        chatRecordingBar.addView(recText, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        chatRecordingBar.addView(cancelRec)
        chatRecordingBar.addView(stopRec)
        page.addView(chatRecordingBar, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply {
            leftMargin = dp(12)
            rightMargin = dp(12)
            bottomMargin = dp(6)
        })

        attachLabel = TextView(this).apply {
            setTextColor(accent)
            textSize = 12f
            setPadding(dp(18), 0, dp(18), dp(4))
            visibility = View.GONE
            setOnClickListener {
                pendingImageBase64 = null
                visibility = View.GONE
            }
        }
        page.addView(attachLabel)

        val inputRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.BOTTOM
            setPadding(dp(10), dp(4), dp(10), dp(10))
        }
        val attach = TextView(this).apply {
            text = "+"
            textSize = 24f
            setTextColor(textDim)
            setPadding(dp(10), 0, dp(10), dp(6))
            setOnClickListener {
                startActivityForResult(Intent(Intent.ACTION_GET_CONTENT).setType("image/*"), REQ_PICK_IMAGE)
            }
        }
        chatMicButton = ImageView(this).apply {
            setImageResource(R.drawable.ic_mic)
            imageTintList = ColorStateList.valueOf(accent)
            setPadding(dp(8), 0, dp(8), dp(8))
            setOnClickListener { chatMicTapped() }
        }
        chatInput = EditText(this).apply {
            hint = "Ask the assistant"
            setHintTextColor(textDim)
            setTextColor(textPrimary)
            textSize = 15f
            background = roundBg(card, 20)
            setPadding(dp(16), dp(10), dp(16), dp(10))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or
                InputType.TYPE_TEXT_FLAG_MULTI_LINE
            maxLines = 4
        }
        val send = TextView(this).apply {
            text = "➤"
            textSize = 19f
            setTextColor(accent)
            setPadding(dp(12), 0, dp(12), dp(7))
            setOnClickListener { sendChat() }
        }
        inputRow.addView(attach)
        inputRow.addView(chatMicButton, LinearLayout.LayoutParams(dp(38), dp(38)))
        inputRow.addView(chatInput, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        inputRow.addView(send)
        page.addView(inputRow)
        return page
    }

    private fun toggleRecording() {
        if (recorder.isRecording) {
            stopRecording()
            return
        }
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_MIC)
            return
        }
        audioPlayer.stop()
        speechPlayer.stop()
        try {
            recorder.start(store.audioDir)
            recordDot.background = roundBg(red, 66)
            recordRing.background = roundBg(Color.parseColor("#33E25B55"), 82)
            micIcon.visibility = View.INVISIBLE
            recordDotsRow.visibility = View.VISIBLE
            levelEnv = 0f
            levelHist.fill(0f)
            dotPhase = 0.0
            if (chatVoiceCapture) {
                chatMicButton.imageTintList = ColorStateList.valueOf(red)
                chatRecordingBar.visibility = View.VISIBLE
            }
            main.post(levelTicker)
            recordStatus.text = when {
                chatVoiceCapture -> "recording for the assistant… tap to stop"
                continueTargetId != null -> "recording continuation… tap to stop"
                quickCapture -> "recording… goes to your inbox + clipboard"
                ideaMode -> "recording idea… tap to stop"
                else -> "recording… tap to stop"
            }
        } catch (e: Exception) {
            resetRecordingUi()
            chatVoiceCapture = false
            continueTargetId = null
            quickCapture = false
            recordStatus.text = "mic error: ${e.message}"
        }
    }

    private fun cancelRecording() {
        if (!recorder.isRecording) return
        recorder.stopQuietly()
        resetRecordingUi()
        chatVoiceCapture = false
        quickCapture = false
        continueTargetId = null
        recordStatus.text = "cancelled"
    }

    private fun resetRecordingUi() {
        main.removeCallbacks(levelTicker)
        recordDotsRow.visibility = View.GONE
        micIcon.visibility = View.VISIBLE
        recordDot.background = roundBg(accent, 66)
        recordRing.background = roundBg(accentDim, 82)
        if (::chatMicButton.isInitialized) chatMicButton.imageTintList = ColorStateList.valueOf(accent)
        if (::chatRecordingBar.isInitialized) chatRecordingBar.visibility = View.GONE
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<String>, results: IntArray) {
        if (code == REQ_MIC) {
            if (results.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
                toggleRecording()
            } else {
                chatVoiceCapture = false
                quickCapture = false
                continueTargetId = null
                resetRecordingUi()
                Toast.makeText(this, "Microphone permission is needed to record", Toast.LENGTH_SHORT).show()
            }
        }
        if (code == REQ_BUBBLE && checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            advanceBubbleSetup()
        }
    }

    private fun stopRecording() {
        val result = recorder.stop()
        resetRecordingUi()
        val forChat = chatVoiceCapture
        val quick = quickCapture
        val continueId = continueTargetId
        chatVoiceCapture = false
        quickCapture = false
        continueTargetId = null

        val mode = when {
            forChat -> "assistant"
            continueId != null -> "continue:$continueId"
            quick -> "quick"
            ideaMode -> "kept"
            else -> "pasted"
        }

        when (result) {
            RecordingResult.TooShort -> {
                recordStatus.text = "too short, nothing captured"
                if (forChat) Toast.makeText(this, "Too short, nothing captured", Toast.LENGTH_SHORT).show()
                return
            }
            is RecordingResult.Silent -> {
                store.enqueue(
                    QueueItem(
                        id = result.file.name,
                        file = result.file.absolutePath,
                        mode = mode,
                        createdAt = System.currentTimeMillis(),
                        status = QueueStatus.FAILED,
                        error = "The microphone sent only silence",
                        durationMs = result.durationMs,
                    ),
                )
                recordStatus.text = "microphone sent only silence; saved for retry"
                if (forChat) Toast.makeText(this, "Microphone sent only silence; saved in History", Toast.LENGTH_SHORT).show()
                refreshRecoveryQueues()
                return
            }
            is RecordingResult.Speech -> {
                store.enqueue(
                    QueueItem(
                        id = result.file.name,
                        file = result.file.absolutePath,
                        mode = mode,
                        createdAt = System.currentTimeMillis(),
                        status = QueueStatus.PENDING,
                        durationMs = result.durationMs,
                    ),
                )
                recordStatus.text = "transcribing…"
                refreshRecoveryQueues()
                runBg(dictationExecutor) { processQueue() }
            }
        }
    }

    private fun chatMicTapped() {
        if (recorder.isRecording) {
            stopRecording()
            return
        }
        chatVoiceCapture = true
        toggleRecording()
    }

    private fun currentDictationConfig(): DictationConfig? = Transcriber.resolveConfig(
        preferredProvider = DictationProvider.parse(prefs.getString("dictation_provider", null)),
        preferredModel = prefs.getString("dictation_model", null),
        openRouterKey = keys.load(Keys.AGENT),
        openAiKey = keys.load(Keys.OPENAI),
        vocabulary = syncClient.vocabulary(),
        dropFillers = prefs.getBoolean("dictation_drop_fillers", true),
        llmCleanupEnabled = prefs.getBoolean("llm_cleanup_enabled", false),
        openRouterModels = OpenRouterTranscriptionCatalog.shared(this).models,
    )

    private fun processQueue() {
        val config = currentDictationConfig()
        var syncedAnything = false
        DictationProcessor.drain(
            repository = store,
            claimer = Store.claims,
            config = config,
            predicate = { !(it.mode == "bubble" && BubbleService.running) },
            transcribe = { file, item, cfg ->
                val effective = if (item.mode == "assistant") cfg.copy(llmCleanupEnabled = false) else cfg
                Transcriber.transcribe(file, effective)
            },
            onEvent = { event ->
                when (event) {
                    is QueueEvent.MissingKey -> main.post {
                        recordStatus.text = "add your OpenRouter key in Settings or sync with Mac"
                        refreshRecoveryQueues()
                    }
                    is QueueEvent.Failed -> main.post {
                        recordStatus.text = "${event.reason}; recording saved for retry"
                        refreshRecoveryQueues()
                    }
                    is QueueEvent.Offline -> main.post {
                        showOffline(true)
                        recordStatus.text = "offline; ${event.pendingCount} recording(s) saved"
                        refreshRecoveryQueues()
                    }
                    is QueueEvent.Transcribed -> {
                        syncedAnything = true
                        handleTranscribedItem(event.item, event.text)
                    }
                }
            },
        )
        main.post { refreshRecoveryQueues() }
        if (syncedAnything) {
            runBg(syncExecutor) { quietSync() }
        }
    }

    private fun handleTranscribedItem(item: QueueItem, text: String) {
        when {
            item.mode == "assistant" -> main.post {
                val existing = chatInput.text.toString()
                val joined = if (existing.isBlank()) text else "$existing $text"
                chatInput.setText(joined)
                chatInput.setSelection(joined.length)
                showTab(2)
            }
            item.mode.startsWith("continue:") -> {
                val target = item.mode.removePrefix("continue:")
                val appended = store.appendToDictation(target, text)
                if (!appended) store.addDictation(DictationEntry.now(text, "kept"))
                main.post {
                    recordStatus.text = if (appended) "continuation added" else "original entry gone; captured as a new idea"
                    lastLabel.text = if (appended) "CONTINUED" else "IDEA"
                    lastTranscript.text = text
                    lastCard.visibility = View.VISIBLE
                    refreshHistory()
                }
            }
            else -> {
                val kind = when (item.mode) {
                    "quick" -> "kept"
                    "bubble" -> "pasted"
                    else -> item.mode
                }
                val toClipboard = item.mode != "kept"
                store.addDictation(DictationEntry.now(text, kind))
                main.post {
                    if (toClipboard) copyToClipboard(text)
                    recordStatus.text = when (item.mode) {
                        "quick" -> "in your inbox + on the clipboard"
                        "kept" -> "idea captured"
                        else -> "on your clipboard"
                    }
                    lastLabel.text = when (item.mode) {
                        "quick" -> "INBOX + CLIPBOARD"
                        "kept" -> "IDEA"
                        else -> "ON YOUR CLIPBOARD"
                    }
                    lastTranscript.text = text
                    lastCard.visibility = View.VISIBLE
                    refreshHistory()
                }
            }
        }
    }

    private fun refreshRecoveryQueues() {
        val items = store.queue().sortedByDescending { it.updatedAt }
        if (::recordRecoveryContainer.isInitialized) populateRecoveryContainer(recordRecoveryContainer, items)
        if (::historyRecoveryContainer.isInitialized) populateRecoveryContainer(historyRecoveryContainer, items)
    }

    private fun populateRecoveryContainer(container: LinearLayout, items: List<QueueItem>) {
        container.removeAllViews()
        if (items.isEmpty()) {
            container.visibility = View.GONE
            return
        }
        container.visibility = View.VISIBLE
        items.take(5).forEach { item ->
            val cardView = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                background = roundBg(card, 14)
                setPadding(dp(12), dp(10), dp(12), dp(10))
            }
            val durationLabel = if (item.durationMs > 0) {
                String.format(Locale.US, " · %.1fs", item.durationMs / 1000.0)
            } else {
                ""
            }
            val timeLabel = DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(item.createdAt))
            val isClaimed = Store.claims.isClaimed(item.id)
            val title = TextView(this).apply {
                text = when {
                    isClaimed -> "Transcribing$durationLabel · $timeLabel"
                    item.status == QueueStatus.FAILED -> "Saved recording$durationLabel · $timeLabel"
                    else -> "Queued recording$durationLabel · $timeLabel"
                }
                setTextColor(if (item.status == QueueStatus.FAILED) accent else textPrimary)
                textSize = 13f
                setTypeface(null, Typeface.BOLD)
            }
            val subtitle = TextView(this).apply {
                text = item.error ?: if (isClaimed) "Sending to transcription…" else "Waiting to transcribe"
                setTextColor(textDim)
                textSize = 12f
                setPadding(0, dp(2), 0, dp(8))
            }
            val actions = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            fun actionPill(label: String, fg: Int, fill: Int, onClick: () -> Unit): TextView = TextView(this).apply {
                text = label
                setTextColor(fg)
                textSize = 12f
                setTypeface(null, Typeface.BOLD)
                background = ripple(roundBg(fill, 10))
                setPadding(dp(12), dp(5), dp(12), dp(5))
                setOnClickListener { onClick() }
            }
            val retryBtn = actionPill("Retry", bg, accent) {
                if (store.resetForRetry(item.id)) {
                    recordStatus.text = "retrying…"
                    refreshRecoveryQueues()
                    runBg(dictationExecutor) { processQueue() }
                }
            }
            val playing = audioPlayer.activeId == item.id
            val playBtn = actionPill(if (playing) "Stop" else "Play", textPrimary, cardHi) {
                speechPlayer.stop()
                audioPlayer.toggle(
                    id = item.id,
                    file = File(item.file),
                    onStateChanged = { main.post { refreshRecoveryQueues() } },
                    onError = { msg -> main.post { Toast.makeText(this, msg, Toast.LENGTH_SHORT).show() } },
                )
            }
            val discardBtn = actionPill("Discard", red, cardHi) {
                if (Store.claims.isClaimed(item.id)) return@actionPill
                if (audioPlayer.activeId == item.id) audioPlayer.stop()
                store.dequeue(item.id)
                refreshRecoveryQueues()
            }
            if (!isClaimed) {
                actions.addView(retryBtn)
            }
            actions.addView(playBtn, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { if (!isClaimed) leftMargin = dp(8) })
            if (!isClaimed) {
                actions.addView(discardBtn, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply { leftMargin = dp(8) })
            }

            cardView.addView(title)
            cardView.addView(subtitle)
            cardView.addView(actions)
            container.addView(cardView, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = dp(8) })
        }
    }

    private fun copyToClipboard(text: String) {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        cm.setPrimaryClip(ClipData.newPlainText("dictation", text))
    }

    private fun showOffline(offline: Boolean) {
        offlineBanner.visibility = if (offline) View.VISIBLE else View.GONE
    }

    private fun insertionServiceEnabled(): Boolean =
        InsertionService.instance != null ||
            InsertionText.isComponentEnabled(
                Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES),
                packageName,
                InsertionService::class.java.name,
            )

    private fun refreshBubbleRow() {
        if (!::bubbleSwitch.isInitialized) return
        val enabled = prefs.getBoolean("bubble_enabled", false)
        val lastError = prefs.getString("bubble_last_error", null)
        bubbleSwitch.isChecked = enabled
        bubbleStatus.text = when {
            !enabled -> "hold the side key to dictate into any app"
            !Settings.canDrawOverlays(this) -> "tap to allow “display over other apps”"
            !insertionServiceEnabled() -> "clipboard + notification · tap to enable auto-insert"
            !lastError.isNullOrBlank() && !BubbleService.running -> lastError
            !BubbleService.running -> "starting…"
            else -> "on · hold the side key; 3 dots appear while recording"
        }
    }

    private fun setBubbleEnabled(on: Boolean) {
        prefs.edit().putBoolean("bubble_enabled", on).apply()
        if (!on) {
            prefs.edit().remove("bubble_last_error").apply()
            stopService(Intent(this, BubbleService::class.java))
            refreshBubbleRow()
            return
        }
        advanceBubbleSetup()
    }

    private fun advanceBubbleSetup() {
        if (!Settings.canDrawOverlays(this)) {
            Toast.makeText(this, "Allow Voice Flow to display over other apps", Toast.LENGTH_LONG).show()
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
            refreshBubbleRow()
            return
        }
        val missing = mutableListOf<String>()
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            missing += Manifest.permission.RECORD_AUDIO
        }
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            missing += Manifest.permission.POST_NOTIFICATIONS
        }
        if (missing.isNotEmpty()) {
            requestPermissions(missing.toTypedArray(), REQ_BUBBLE)
            return
        }
        if (!BubbleService.running) {
            try {
                startForegroundService(Intent(this, BubbleService::class.java))
                prefs.edit().remove("bubble_last_error").apply()
            } catch (_: Exception) {
                prefs.edit().putString("bubble_last_error", "Could not start bubble service").apply()
            }
        }
        if (!insertionServiceEnabled() && !prefs.getBoolean("bubble_a11y_asked", false)) {
            prefs.edit().putBoolean("bubble_a11y_asked", true).apply()
            Toast.makeText(
                this,
                "Enable “Voice Flow” in Accessibility so dictations type themselves into the focused field",
                Toast.LENGTH_LONG,
            ).show()
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            return
        }
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        if (!pm.isIgnoringBatteryOptimizations(packageName) && !prefs.getBoolean("bubble_battery_asked", false)) {
            prefs.edit().putBoolean("bubble_battery_asked", true).apply()
            try {
                startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
            } catch (_: Exception) {}
        }
        main.postDelayed({ refreshBubbleRow() }, 400)
    }

    private fun bubbleRowTapped() {
        when {
            !prefs.getBoolean("bubble_enabled", false) -> setBubbleEnabled(true)
            !Settings.canDrawOverlays(this) -> startActivity(
                Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")),
            )
            !insertionServiceEnabled() -> startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            !BubbleService.running -> advanceBubbleSetup()
            else -> {}
        }
    }

    private fun speakText(id: String, text: String) {
        val routerKey = keys.load(Keys.AGENT)
        if (routerKey.isNullOrBlank()) {
            Toast.makeText(this, "Add your OpenRouter key in Settings or sync with Mac", Toast.LENGTH_SHORT).show()
            return
        }
        audioPlayer.stop()
        val model = prefs.getString("gemini_speech_model", OpenRouterTts.DEFAULT_MODEL) ?: OpenRouterTts.DEFAULT_MODEL
        val voice = prefs.getString("gemini_speech_voice", OpenRouterTts.DEFAULT_VOICE) ?: OpenRouterTts.DEFAULT_VOICE
        speechPlayer.toggle(
            id = id,
            text = text,
            apiKey = routerKey,
            model = model,
            voice = voice,
            onStateChanged = {
                main.post {
                    refreshHistory()
                    refreshChat()
                }
            },
            onError = { msg -> main.post { Toast.makeText(this, msg, Toast.LENGTH_SHORT).show() } },
        )
    }

    private fun refreshHistory() {
        if (!::historyList.isInitialized) return
        historyList.removeAllViews()
        val entries = store.dictations().take(100)
        if (entries.isEmpty()) {
            historyList.addView(TextView(this).apply {
                text = "No dictations yet"
                setTextColor(textDim)
                setPadding(dp(6), dp(24), dp(6), 0)
            })
            return
        }
        for (e in entries) {
            val speechId = "hist:${e.id}"
            val isSpeaking = speechPlayer.activeId == speechId
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                background = ripple(roundBg(card, 12))
                setPadding(dp(12), dp(9), dp(8), dp(9))
                setOnClickListener {
                    copyToClipboard(e.text)
                    Toast.makeText(this@MainActivity, "Copied", Toast.LENGTH_SHORT).show()
                }
                setOnLongClickListener {
                    val speakOption = if (speechPlayer.activeId == speechId) "Stop reading" else "Read aloud"
                    AlertDialog.Builder(this@MainActivity)
                        .setItems(arrayOf("View full text", speakOption, "Continue dictation", "Share")) { _, which ->
                            when (which) {
                                0 -> AlertDialog.Builder(this@MainActivity)
                                    .setMessage(e.text)
                                    .setPositiveButton("Copy") { _, _ ->
                                        copyToClipboard(e.text)
                                        Toast.makeText(this@MainActivity, "Copied", Toast.LENGTH_SHORT).show()
                                    }
                                    .setNegativeButton("Close", null)
                                    .show()
                                1 -> speakText(speechId, e.text)
                                2 -> startContinue(e.id)
                                3 -> startActivity(
                                    Intent.createChooser(
                                        Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, e.text),
                                        "Share dictation",
                                    ),
                                )
                            }
                        }
                        .show()
                    true
                }
            }
            val textCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            val body = TextView(this).apply {
                text = e.text.replace('\n', ' ')
                setTextColor(textPrimary)
                textSize = 14f
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }
            val isIdea = e.kind == "kept"
            val shortTime = e.time.take(5).ifBlank { e.date }
            val metaParts = buildList {
                if (shortTime.isNotBlank()) add(shortTime)
                if (isIdea) add("idea")
                if (!e.synced) add("pending sync")
            }
            val meta = TextView(this).apply {
                text = metaParts.joinToString(" · ")
                setTextColor(if (isIdea) accent else textDim)
                textSize = 11f
                setPadding(0, dp(2), 0, 0)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }
            textCol.addView(body)
            textCol.addView(meta)
            val speakBtn = TextView(this).apply {
                text = if (isSpeaking) "■" else "▶"
                setTextColor(if (isSpeaking) accent else textDim)
                textSize = 13f
                gravity = Gravity.CENTER
                setPadding(dp(10), dp(6), dp(10), dp(6))
                setOnClickListener { speakText(speechId, e.text) }
            }
            row.addView(textCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            row.addView(speakBtn)
            historyList.addView(row, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply {
                bottomMargin = dp(6)
            })
        }
    }

    private fun startContinue(entryId: String) {
        if (recorder.isRecording) {
            Toast.makeText(this, "Already recording", Toast.LENGTH_SHORT).show()
            return
        }
        continueTargetId = entryId
        showTab(0)
        toggleRecording()
    }

    private fun refreshChat() {
        if (!::chatList.isInitialized) return
        chatList.removeAllViews()
        val messages = store.chat()
        if (messages.isEmpty()) {
            chatList.addView(TextView(this).apply {
                text = "Ask by text, voice, or attach a photo."
                setTextColor(textDim)
                setPadding(dp(8), dp(24), dp(8), 0)
            })
        }
        for (m in messages) {
            val speechId = "chat:${m.id}"
            val isSpeaking = speechPlayer.activeId == speechId
            val container = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(14), dp(10), dp(14), dp(10))
                background = roundBg(if (m.role == "user") accent else card, 16)
            }
            val body = TextView(this).apply {
                text = m.text
                textSize = 14f
                setTextIsSelectable(true)
                setLineSpacing(dpf(2), 1f)
                setTextColor(if (m.role == "user") bg else textPrimary)
            }
            container.addView(body)
            if (m.role != "user") {
                val speakBtn = TextView(this).apply {
                    text = if (isSpeaking) "■ Stop" else "▶ Listen"
                    setTextColor(if (isSpeaking) accent else textDim)
                    textSize = 11f
                    setPadding(0, dp(6), 0, 0)
                    setOnClickListener { speakText(speechId, m.text) }
                }
                container.addView(speakBtn)
            }
            val lp = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
            )
            lp.bottomMargin = dp(8)
            lp.gravity = if (m.role == "user") Gravity.END else Gravity.START
            lp.marginStart = if (m.role == "user") dp(48) else 0
            lp.marginEnd = if (m.role == "user") 0 else dp(48)
            chatList.addView(container, lp)
        }
        chatScroll.post { chatScroll.fullScroll(View.FOCUS_DOWN) }
    }

    private fun sendChat() {
        val userText = chatInput.text.toString().trim()
        val image = pendingImageBase64
        if (userText.isEmpty() && image == null) return
        val apiKey = keys.load(Keys.AGENT)
        if (apiKey.isNullOrBlank()) {
            Toast.makeText(this, "Add your OpenRouter key in Settings or sync with Mac", Toast.LENGTH_SHORT).show()
            return
        }
        pendingImageBase64 = null
        attachLabel.visibility = View.GONE
        chatInput.setText("")
        val displayPrompt = userText.ifEmpty { "[Photo]" }
        store.addChat(ChatMessage.now("user", displayPrompt))
        refreshChat()
        val thinking = TextView(this).apply {
            text = "…"
            setTextColor(textDim)
            setPadding(dp(14), dp(4), dp(14), dp(10))
        }
        chatList.addView(thinking)

        runBg(assistantExecutor) {
            val history = store.chat().dropLast(1)
            val result = try {
                Assistant.reply(history, userText, image, apiKey, syncClient.agentModel())
            } catch (e: Exception) {
                "⚠ ${e.message?.take(200)}"
            }
            store.addChat(ChatMessage.now("assistant", result))
            main.post { refreshChat() }
            runBg(syncExecutor) { quietSync() }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_PICK_IMAGE && resultCode == RESULT_OK) {
            data?.data?.let { attachImage(it) }
        }
    }

    private fun attachImage(uri: Uri) {
        try {
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) }
            var sample = 1
            while (maxOf(opts.outWidth, opts.outHeight) / sample > 1440) sample *= 2
            val decode = BitmapFactory.Options().apply { inSampleSize = sample }
            val bitmap = contentResolver.openInputStream(uri)?.use {
                BitmapFactory.decodeStream(it, null, decode)
            } ?: return
            val out = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, 80, out)
            pendingImageBase64 = Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
            attachLabel.text = "photo attached (${bitmap.width}×${bitmap.height}) · tap to remove"
            attachLabel.visibility = View.VISIBLE
        } catch (e: Exception) {
            Toast.makeText(this, "Couldn't read image: ${e.message}", Toast.LENGTH_SHORT).show()
        }
    }

    private fun quietSync() {
        val result = runCatching { syncClient.sync() }
        main.post {
            if (isFinishing || isDestroyed) return@post
            val cloud = CloudPreferences(this)
            if (cloud.transport != SyncTransport.LOCAL) {
                val statusText = if (cloud.transport == SyncTransport.OFF) {
                    "Local only"
                } else {
                    result.getOrNull() ?: "Changes saved here"
                }
                syncStatusPill.text = statusText
                val showAlert = cloud.transport == SyncTransport.CLOUD && (result.isFailure || syncClient.lastError != null)
                offlineBanner.visibility = if (showAlert) View.VISIBLE else View.GONE
                if (showAlert) offlineBanner.text = syncClient.lastError ?: statusText
                refreshHistory()
                return@post
            }
            if (!pairing.paired) {
                syncStatusPill.text = ""
                offlineBanner.visibility = View.GONE
                return@post
            }
            val last = prefs.getLong("sync_last_success", 0)
            val lastText = if (last == 0L) "Not synced yet" else DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(last))
            val hasError = result.isFailure || syncClient.lastError != null
            if (hasError) {
                syncStatusPill.text = "Offline · ${syncClient.macName()}"
                offlineBanner.visibility = View.VISIBLE
                offlineBanner.text = "Mac unavailable (last $lastText) · tap to retry"
            } else {
                syncStatusPill.text = "Synced $lastText · ${syncClient.macName()}"
                offlineBanner.visibility = View.GONE
            }
            if (result.getOrNull() != null) {
                refreshHistory()
                if (store.queue().any { it.status == QueueStatus.PENDING }) {
                    runBg(dictationExecutor) { processQueue() }
                }
            }
        }
    }

    private fun watchConnectivity() {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                prefs.edit().remove("sync_last_scan").apply()
                runBg(dictationExecutor) { processQueue() }
                runBg(syncExecutor) { quietSync() }
            }
        }
        runCatching {
            cm.registerDefaultNetworkCallback(cb)
            netCallback = cb
        }
    }

    companion object {
        private const val REQ_MIC = 1
        private const val REQ_PICK_IMAGE = 2
        private const val REQ_BUBBLE = 3
    }
}
