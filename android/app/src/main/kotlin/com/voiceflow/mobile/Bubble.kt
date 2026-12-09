package com.voiceflow.mobile

import android.animation.ValueAnimator
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.Toast
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.ln
import kotlin.math.sin

class BubbleService : Service() {
    private enum class State { IDLE, RECORDING, TRANSCRIBING }

    private lateinit var store: Store
    private lateinit var keys: Keys
    private lateinit var syncClient: SyncClient
    private val recorder = Recorder()
    private val dictationExecutor = Executors.newSingleThreadExecutor()
    private val syncExecutor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val prefs by lazy { getSharedPreferences("app", Context.MODE_PRIVATE) }

    private var wm: WindowManager? = null
    private var bubble: FrameLayout? = null
    private var dots: List<View> = emptyList()
    private lateinit var lp: WindowManager.LayoutParams
    private var state = State.IDLE
    private var pulse: ValueAnimator? = null
    private var netCallback: ConnectivityManager.NetworkCallback? = null
    private var levelEnv = 0f
    private val levelHist = FloatArray(6)
    private var dotPhase = 0.0

    private val bgPill = Color.parseColor("#F20D0E11")
    private val accent = Color.parseColor("#F0A83C")
    private val dotLight = Color.parseColor("#FFF2DD")
    private val borderIdle = Color.parseColor("#33FFFFFF")
    private val borderRecording = Color.parseColor("#66F0A83C")

    private val levelTicker = object : Runnable {
        override fun run() {
            if (state != State.RECORDING || !recorder.isRecording) return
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
            dots.forEachIndexed { i, d ->
                val base = 0.92f + 0.14f * sin(2.0 * Math.PI * (dotPhase - i / 3.0)).toFloat()
                val voice = levelHist[if (i == 1) 0 else 3]
                val s = base + 0.48f * voice
                d.scaleX = s
                d.scaleY = s
                d.alpha = 0.68f + 0.32f * voice
            }
            main.postDelayed(this, 50)
        }
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun runBg(exec: java.util.concurrent.ExecutorService, block: () -> Unit) {
        if (!exec.isShutdown) runCatching { exec.execute(block) }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        store = Store(this)
        keys = Keys(this)
        syncClient = SyncClient(this, store, keys)
        if (!startInForeground(recording = false)) {
            stopSelf()
            return
        }
        running = true
        SyncJob.schedule(this)
        val cm = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                prefs.edit().remove("sync_last_scan").apply()
                runBg(dictationExecutor) { drainAndSync(null) }
            }
        }
        runCatching {
            cm.registerDefaultNetworkCallback(cb)
            netCallback = cb
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!running) {
            if (!startInForeground(recording = false)) {
                stopSelf()
                return START_NOT_STICKY
            }
            running = true
        }
        if (intent?.action == ACTION_HIDE) {
            prefs.edit().putBoolean("bubble_enabled", false).apply()
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_TOGGLE) {
            onBubbleTap()
            return START_STICKY
        }
        val freshId = intent?.getStringExtra("fresh_id")
        runBg(dictationExecutor) { drainAndSync(freshId) }
        return START_STICKY
    }

    override fun onDestroy() {
        running = false
        main.removeCallbacks(levelTicker)
        recorder.stopQuietly()
        netCallback?.let { cb ->
            runCatching {
                (getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager)
                    .unregisterNetworkCallback(cb)
            }
        }
        netCallback = null
        removeBubble()
        dictationExecutor.shutdownNow()
        syncExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun removeBubble() {
        main.removeCallbacks(levelTicker)
        pulse?.cancel()
        pulse = null
        bubble?.let { runCatching { wm?.removeView(it) } }
        bubble = null
        dots = emptyList()
    }

    private fun startInForeground(recording: Boolean): Boolean {
        val notif = buildNotification()
        return try {
            if (Build.VERSION.SDK_INT >= 34) {
                var type = ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                if (recording) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                startForeground(NOTIF_ID, notif, type)
            } else {
                startForeground(NOTIF_ID, notif)
            }
            prefs.edit().remove("bubble_last_error").apply()
            true
        } catch (e: SecurityException) {
            prefs.edit().putString("bubble_last_error", "Permission missing for floating bubble").apply()
            false
        } catch (e: IllegalStateException) {
            prefs.edit().putString("bubble_last_error", "System blocked background start; open Voice Flow once").apply()
            false
        } catch (e: Exception) {
            prefs.edit().putString("bubble_last_error", "Could not start floating bubble").apply()
            false
        }
    }

    private fun buildNotification(): Notification {
        val nm = getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Floating bubble", NotificationManager.IMPORTANCE_MIN),
            )
        }
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        val hide = PendingIntent.getService(
            this, 1, Intent(this, BubbleService::class.java).setAction(ACTION_HIDE),
            PendingIntent.FLAG_IMMUTABLE,
        )
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_mic)
            .setContentTitle("Voice Flow dictation ready")
            .setContentText("Hold the side key to dictate into any app")
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(null, "Turn off", hide).build())
            .setOngoing(true)
            .build()
    }

    private fun postCopyNotification(text: String, recovered: Boolean) {
        val nm = getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(RESULT_CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(RESULT_CHANNEL, "Dictation results", NotificationManager.IMPORTANCE_HIGH),
            )
        }
        val notifId = resultNotifCounter.incrementAndGet()
        val copyIntent = Intent(this, CopyTextActivity::class.java)
            .putExtra(Intent.EXTRA_TEXT, text)
            .putExtra(CopyTextActivity.EXTRA_NOTIF_ID, notifId)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val copyPending = PendingIntent.getActivity(
            this, notifId * 2, copyIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val historyIntent = Intent(this, MainActivity::class.java)
            .putExtra("open_tab", 1)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val historyPending = PendingIntent.getActivity(
            this, notifId * 2 + 1, historyIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val title = if (recovered) "Dictation recovered" else "Dictation ready"
        val notification = Notification.Builder(this, RESULT_CHANNEL)
            .setSmallIcon(R.drawable.ic_mic)
            .setContentTitle(title)
            .setContentText(text.take(120))
            .setStyle(Notification.BigTextStyle().bigText(text.take(400)))
            .setContentIntent(historyPending)
            .addAction(Notification.Action.Builder(null, "Copy", copyPending).build())
            .setAutoCancel(true)
            .build()
        runCatching { nm.notify(notifId, notification) }
    }

    private fun safeScreenBounds(): Rect {
        val windowManager = wm ?: (getSystemService(WINDOW_SERVICE) as WindowManager)
        val margin = dp(6)
        if (Build.VERSION.SDK_INT >= 30) {
            val metrics = windowManager.currentWindowMetrics
            val insets = metrics.windowInsets.getInsetsIgnoringVisibility(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
            )
            val b = metrics.bounds
            return Rect(
                b.left + insets.left + margin,
                b.top + insets.top + margin,
                b.right - insets.right - margin,
                b.bottom - insets.bottom - margin,
            )
        }
        val dm = resources.displayMetrics
        return Rect(margin, dp(36), dm.widthPixels - margin, dm.heightPixels - dp(48))
    }

    private fun pillBackground(recording: Boolean): GradientDrawable = GradientDrawable().apply {
        shape = GradientDrawable.RECTANGLE
        cornerRadius = dp(21).toFloat()
        setColor(bgPill)
        setStroke(dp(1), if (recording) borderRecording else borderIdle)
    }

    private fun addBubble() {
        val windowManager = getSystemService(WINDOW_SERVICE) as WindowManager
        wm = windowManager
        val width = dp(76)
        val height = dp(42)
        val view = FrameLayout(this)
        view.background = pillBackground(state == State.RECORDING)

        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        val dotViews = (0..2).map { idx ->
            View(this).apply {
                background = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(if (this@BubbleService.state == State.RECORDING) dotLight else accent)
                }
            }.also { d ->
                row.addView(d, LinearLayout.LayoutParams(dp(8), dp(8)).apply {
                    if (idx > 0) leftMargin = dp(8)
                })
            }
        }
        view.addView(row, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
            Gravity.CENTER,
        ))
        dots = dotViews

        val bounds = safeScreenBounds()
        lp = WindowManager.LayoutParams(
            width,
            height,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            PixelFormat.TRANSLUCENT,
        )
        lp.gravity = Gravity.TOP or Gravity.START
        val defaultX = bounds.right - width
        val defaultY = bounds.top + ((bounds.height() - height) * 0.38f).toInt()
        lp.x = prefs.getInt("bubble_x", defaultX).coerceIn(bounds.left, maxOf(bounds.left, bounds.right - width))
        lp.y = prefs.getInt("bubble_y", defaultY).coerceIn(bounds.top, maxOf(bounds.top, bounds.bottom - height))
        view.setOnTouchListener(DragTapListener(width, height))
        windowManager.addView(view, lp)
        bubble = view
    }

    private inner class DragTapListener(private val width: Int, private val height: Int) : View.OnTouchListener {
        private val slop = ViewConfiguration.get(this@BubbleService).scaledTouchSlop
        private var startX = 0
        private var startY = 0
        private var downRawX = 0f
        private var downRawY = 0f
        private var dragging = false
        private var longPressed = false
        private val longPress = Runnable {
            if (!dragging) {
                longPressed = true
                cancelActiveTake()
            }
        }

        override fun onTouch(v: View, e: MotionEvent): Boolean {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    startX = lp.x
                    startY = lp.y
                    downRawX = e.rawX
                    downRawY = e.rawY
                    dragging = false
                    longPressed = false
                    main.postDelayed(longPress, 500)
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downRawX
                    val dy = e.rawY - downRawY
                    if (dragging || dx * dx + dy * dy > slop * slop) {
                        if (!dragging) main.removeCallbacks(longPress)
                        dragging = true
                        val bounds = safeScreenBounds()
                        lp.x = (startX + dx.toInt()).coerceIn(bounds.left, maxOf(bounds.left, bounds.right - width))
                        lp.y = (startY + dy.toInt()).coerceIn(bounds.top, maxOf(bounds.top, bounds.bottom - height))
                        wm?.updateViewLayout(v, lp)
                    }
                }
                MotionEvent.ACTION_UP -> {
                    main.removeCallbacks(longPress)
                    if (longPressed) return true
                    if (!dragging) {
                        onBubbleTap()
                        return true
                    }
                    val bounds = safeScreenBounds()
                    val centerX = lp.x + width / 2
                    lp.x = if (centerX < bounds.centerX()) bounds.left else maxOf(bounds.left, bounds.right - width)
                    lp.y = lp.y.coerceIn(bounds.top, maxOf(bounds.top, bounds.bottom - height))
                    wm?.updateViewLayout(v, lp)
                    prefs.edit().putInt("bubble_x", lp.x).putInt("bubble_y", lp.y).apply()
                }
                MotionEvent.ACTION_CANCEL -> {
                    main.removeCallbacks(longPress)
                }
            }
            return true
        }
    }

    private fun onBubbleTap() {
        when (state) {
            State.RECORDING -> stopRecording()
            State.TRANSCRIBING -> {}
            State.IDLE -> startRecording()
        }
    }

    private fun cancelActiveTake() {
        when (state) {
            State.RECORDING -> {
                recorder.stopQuietly()
                startInForeground(recording = false)
                setState(State.IDLE, immediateDetach = true)
                toast("Dictation cancelled")
            }
            State.TRANSCRIBING -> {
                setState(State.IDLE, immediateDetach = true)
                toast("Bubble hidden; recording stays in History")
            }
            State.IDLE -> {}
        }
    }

    private fun setState(s: State, immediateDetach: Boolean = false) {
        state = s
        main.removeCallbacks(levelTicker)
        pulse?.cancel()
        pulse = null
        if (s == State.IDLE) {
            if (immediateDetach) removeBubble()
            else main.postDelayed({ if (state == State.IDLE) removeBubble() }, 650)
            return
        }
        if (bubble == null && Settings.canDrawOverlays(this)) {
            addBubble()
        }
        bubble?.background = pillBackground(s == State.RECORDING)
        if (dots.isEmpty()) return
        dots.forEach { d ->
            d.scaleX = 1f
            d.scaleY = 1f
            d.alpha = 1f
            (d.background as GradientDrawable).setColor(if (s == State.RECORDING) dotLight else accent)
        }
        when (s) {
            State.RECORDING -> {
                levelEnv = 0f
                levelHist.fill(0f)
                dotPhase = 0.0
                main.post(levelTicker)
            }
            State.TRANSCRIBING -> {
                pulse = ValueAnimator.ofFloat(0f, 1f).apply {
                    duration = 900
                    repeatCount = ValueAnimator.INFINITE
                    addUpdateListener { a ->
                        val t = a.animatedValue as Float
                        dots.forEachIndexed { idx, d ->
                            val phase = sin(2.0 * Math.PI * (t - idx * 0.22)).toFloat()
                            val norm = (phase + 1f) * 0.5f
                            d.alpha = 0.35f + 0.65f * norm
                            val sc = 0.85f + 0.30f * norm
                            d.scaleX = sc
                            d.scaleY = sc
                        }
                    }
                    start()
                }
            }
            State.IDLE -> {}
        }
    }

    private fun flashInserted() {
        if (dots.isEmpty()) return
        dots.forEach { d ->
            (d.background as GradientDrawable).setColor(accent)
        }
        ValueAnimator.ofFloat(1.45f, 1f).apply {
            duration = 360
            addUpdateListener { a ->
                val v = a.animatedValue as Float
                dots.forEach { d ->
                    d.scaleX = v
                    d.scaleY = v
                    d.alpha = 1f
                }
            }
            start()
        }
    }

    private fun startRecording() {
        if (recorder.isRecording) return
        if (checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            toast("Open Voice Flow once to grant microphone access")
            startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return
        }
        if (!startInForeground(recording = true)) {
            toast("Microphone blocked in background; open Voice Flow once")
            startInForeground(recording = false)
            return
        }
        try {
            recorder.start(store.audioDir)
            setState(State.RECORDING)
        } catch (e: Exception) {
            toast("Mic unavailable: ${e.message?.take(80)}")
            setState(State.IDLE, immediateDetach = true)
            startInForeground(recording = false)
        }
    }

    private fun stopRecording() {
        val result = recorder.stop()
        startInForeground(recording = false)
        when (result) {
            RecordingResult.TooShort -> {
                setState(State.IDLE, immediateDetach = true)
                toast("Too short, nothing captured")
            }
            is RecordingResult.Silent -> {
                store.enqueue(
                    QueueItem(
                        id = result.file.name,
                        file = result.file.absolutePath,
                        mode = "bubble",
                        createdAt = System.currentTimeMillis(),
                        status = QueueStatus.FAILED,
                        error = "The microphone sent only silence",
                        durationMs = result.durationMs,
                    ),
                )
                setState(State.IDLE, immediateDetach = true)
                toast("Microphone sent only silence; saved for retry")
            }
            is RecordingResult.Speech -> {
                store.enqueue(
                    QueueItem(
                        id = result.file.name,
                        file = result.file.absolutePath,
                        mode = "bubble",
                        createdAt = System.currentTimeMillis(),
                        status = QueueStatus.PENDING,
                        durationMs = result.durationMs,
                    ),
                )
                setState(State.TRANSCRIBING)
                val freshId = result.file.name
                runBg(dictationExecutor) { drainAndSync(freshId) }
            }
        }
    }

    private fun drainAndSync(freshId: String?) {
        try {
            drain(freshId)
        } finally {
            runBg(syncExecutor) { runCatching { syncClient.sync("bubble") } }
        }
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

    private fun drain(freshId: String?) {
        val config = currentDictationConfig()
        DictationProcessor.drain(
            repository = store,
            claimer = Store.claims,
            config = config,
            predicate = { it.mode == "bubble" },
            transcribe = { file, _, cfg -> Transcriber.transcribe(file, cfg) },
            onEvent = { event ->
                when (event) {
                    is QueueEvent.MissingKey -> main.post {
                        if (state == State.TRANSCRIBING) setState(State.IDLE, immediateDetach = true)
                        if (freshId != null) toast("Add your OpenRouter key in Voice Flow Settings or sync with Mac")
                    }
                    is QueueEvent.Failed -> main.post {
                        if (state == State.TRANSCRIBING) setState(State.IDLE, immediateDetach = true)
                        if (event.item.id == freshId) toast("${event.reason}; kept for retry")
                    }
                    is QueueEvent.Offline -> main.post {
                        if (state == State.TRANSCRIBING) setState(State.IDLE, immediateDetach = true)
                        if (freshId != null) toast("Offline; recording saved and will transcribe when back")
                    }
                    is QueueEvent.Transcribed -> {
                        store.addDictation(DictationEntry.now(event.text, "pasted"))
                        val insert = event.item.id == freshId
                        main.post { deliver(event.text, insert) }
                    }
                }
            },
        )
        main.post { if (state == State.TRANSCRIBING) setState(State.IDLE) }
    }

    private fun deliver(text: String, insert: Boolean) {
        val wasTranscribing = state == State.TRANSCRIBING
        if (wasTranscribing) setState(State.IDLE)
        if (insert && InsertionService.instance?.insert(text) == true) {
            if (wasTranscribing) flashInserted()
            return
        }
        if (insert) {
            runCatching {
                val cm = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
                cm.setPrimaryClip(ClipData.newPlainText("dictation", text))
            }
            postCopyNotification(text, recovered = false)
            toast(
                if (InsertionService.instance == null) "Saved · enable Accessibility to auto-insert"
                else "Saved · no text field focused",
            )
        } else {
            postCopyNotification(text, recovered = true)
        }
    }

    private fun toast(msg: String) {
        main.post { Toast.makeText(this, msg, Toast.LENGTH_SHORT).show() }
    }

    companion object {
        @Volatile var running = false
            private set
        const val ACTION_HIDE = "com.voiceflow.mobile.HIDE_BUBBLE"
        const val ACTION_TOGGLE = "com.voiceflow.mobile.TOGGLE_BUBBLE_RECORDING"
        private const val CHANNEL = "bubble"
        private const val RESULT_CHANNEL = "dictation_results"
        private const val NOTIF_ID = 3
        private val resultNotifCounter = AtomicInteger(100)
    }
}

class CopyTextActivity : Activity() {
    private var copied = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val notifId = intent.getIntExtra(EXTRA_NOTIF_ID, -1)
        if (notifId > 0) {
            runCatching { getSystemService(NotificationManager::class.java).cancel(notifId) }
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) copyAndFinish()
    }

    override fun onResume() {
        super.onResume()
        window.decorView.postDelayed({ copyAndFinish() }, 180)
    }

    private fun copyAndFinish() {
        if (copied || isFinishing) return
        copied = true
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)
        if (!text.isNullOrEmpty()) {
            val cm = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("dictation", text))
            Toast.makeText(this, "Copied", Toast.LENGTH_SHORT).show()
        }
        finish()
    }

    companion object {
        const val EXTRA_NOTIF_ID = "notif_id"
    }
}

class DictateTrampoline : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val prefs = getSharedPreferences("app", Context.MODE_PRIVATE)
        val bubbleEnabled = prefs.getBoolean("bubble_enabled", false)
        val hasPermissions = Settings.canDrawOverlays(this) &&
            checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        val toggleIntent = Intent(this, BubbleService::class.java).setAction(BubbleService.ACTION_TOGGLE)

        val handledByBubble = when {
            BubbleService.running -> runCatching { startService(toggleIntent) }.isSuccess
            bubbleEnabled && hasPermissions -> try {
                startForegroundService(toggleIntent)
                true
            } catch (_: Exception) {
                prefs.edit().putString("bubble_last_error", "System blocked background start; open Voice Flow once").apply()
                false
            }
            else -> false
        }
        if (!handledByBubble) {
            startActivity(
                Intent(this, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra("start_recording", true),
            )
        }
        finish()
    }
}

class BubbleBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        val prefs = context.getSharedPreferences("app", Context.MODE_PRIVATE)
        if (!prefs.getBoolean("bubble_enabled", false)) return
        if (!Settings.canDrawOverlays(context)) return
        try {
            context.startForegroundService(Intent(context, BubbleService::class.java))
        } catch (_: Exception) {
            prefs.edit().putString("bubble_last_error", "Open Voice Flow once after reboot to restore bubble").apply()
        }
    }
}
