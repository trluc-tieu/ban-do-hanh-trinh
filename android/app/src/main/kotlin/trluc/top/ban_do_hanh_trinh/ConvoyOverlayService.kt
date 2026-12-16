package trluc.top.ban_do_hanh_trinh

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.text.TextUtils
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.abs

/**
 * Foreground Service keeping Group Ride (WebSocket/MQTT, GPS, and Audio playback)
 * alive when the screen is off or the user switches to another app (e.g. Google Maps).
 *
 * When SYSTEM_ALERT_WINDOW is granted, also renders a Zalo/Messenger-style draggable
 * floating bubble with heads-up alert popups, alert history, quick alert buttons,
 * and 1-tap Walkie-Talkie.
 */
class ConvoyOverlayService : Service() {

    companion object {
        private const val CHANNEL_ID = "convoy_keepalive_channel"
        private const val NOTIF_ID = 4401

        const val ACTION_START = "trluc.top.ban_do_hanh_trinh.OVERLAY_START"
        const val ACTION_STOP = "trluc.top.ban_do_hanh_trinh.OVERLAY_STOP"

        private const val WAKE_LOCK_TIMEOUT_MS = 60 * 60 * 1000L // 1h safety cap per renewal
        private const val WAKE_LOCK_RENEW_MS = 30 * 60 * 1000L // renew every 30 min

        var onActionCallback: ((String, String?) -> Unit)? = null
        private var instance: ConvoyOverlayService? = null

        var isRunning: Boolean = false
            private set
        private var roomCode: String = ""
        private var bubbleVisible: Boolean = true
        private var appInForeground: Boolean = true
        private var unreadCount: Int = 0
        private var isPttRecording: Boolean = false
        private var alertHistory: List<Map<String, String>> = emptyList()

        fun updateState(
            room: String,
            showBubble: Boolean,
            pttRecording: Boolean,
            alerts: List<Map<String, String>>
        ) {
            roomCode = room
            bubbleVisible = showBubble
            isPttRecording = pttRecording
            alertHistory = alerts
            instance?.refreshUiOnMain()
        }

        fun setAppInForeground(inForeground: Boolean) {
            appInForeground = inForeground
            if (inForeground) {
                unreadCount = 0
            }
            instance?.refreshUiOnMain()
        }

        fun showHeadsUpNotification(title: String, body: String, urgent: Boolean) {
            unreadCount += 1
            instance?.showToastPopupOnMain(title, body, urgent)
        }

        fun forceStop(context: Context) {
            bubbleVisible = false
            unreadCount = 0
            isRunning = false
            instance?.stopNow()
            try {
                context.stopService(Intent(context, ConvoyOverlayService::class.java))
            } catch (_: Exception) {}
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var windowManager: WindowManager? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private var bubbleView: FrameLayout? = null
    private var bubbleParams: WindowManager.LayoutParams? = null
    private var badgeView: TextView? = null
    private var bubbleIconView: TextView? = null

    private var toastView: LinearLayout? = null
    private var toastParams: WindowManager.LayoutParams? = null
    private var hideToastRunnable: Runnable? = null

    private var panelView: LinearLayout? = null
    private var panelParams: WindowManager.LayoutParams? = null
    private var panelHistoryContainer: LinearLayout? = null
    private var panelPttBtn: TextView? = null
    private var isPanelOpen: Boolean = false

    override fun onCreate() {
        super.onCreate()
        instance = this
        isRunning = true
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        acquireWakeLock()
        startForegroundCompat()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopNow()
            return START_NOT_STICKY
        }
        isRunning = true
        if (wakeLock?.isHeld != true) acquireWakeLock()
        startForegroundCompat()
        refreshUiOnMain()
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        stopNow()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        super.onDestroy()
        isRunning = false
        if (instance == this) instance = null
        hideToastRunnable?.let { mainHandler.removeCallbacks(it) }
        removeAllOverlayViews()
        releaseWakeLock()
    }

    private fun stopNow() {
        isRunning = false
        mainHandler.post {
            hideToastRunnable?.let { mainHandler.removeCallbacks(it) }
            removeAllOverlayViews()
            releaseWakeLock()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
            stopSelf()
        }
    }

    /**
     * The wake lock is acquired with a 1h safety timeout (so a crashed/leaked service never
     * drains the battery forever) and renewed every 30 min while the convoy session runs.
     * Previously it was acquired once for 6h in onCreate and silently expired on long rides.
     */
    private val wakeLockRenewRunnable = object : Runnable {
        override fun run() {
            if (!isRunning) return
            acquireWakeLock() // re-extends the timeout and schedules the next renewal
        }
    }

    private fun acquireWakeLock() {
        try {
            val lock = wakeLock ?: (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "BanDoHanhTrinh:ConvoyWakeLock"
                ).apply { setReferenceCounted(false) }
            wakeLock = lock
            // Non reference-counted: re-acquiring just extends the timeout.
            lock.acquire(WAKE_LOCK_TIMEOUT_MS)
        } catch (_: Exception) {}
        mainHandler.removeCallbacks(wakeLockRenewRunnable)
        mainHandler.postDelayed(wakeLockRenewRunnable, WAKE_LOCK_RENEW_MS)
    }

    private fun releaseWakeLock() {
        mainHandler.removeCallbacks(wakeLockRenewRunnable)
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {}
        wakeLock = null
    }

    private fun hasPermission(permission: String): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    /**
     * Android 14+ throws SecurityException when startForeground() requests a
     * location/microphone type whose runtime permission is not granted, which would
     * crash the whole app. Only request the types we are actually allowed to use.
     */
    private fun allowedForegroundTypes(): Int {
        var types = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
        if (hasPermission(Manifest.permission.ACCESS_FINE_LOCATION) ||
            hasPermission(Manifest.permission.ACCESS_COARSE_LOCATION)
        ) {
            types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            hasPermission(Manifest.permission.RECORD_AUDIO)
        ) {
            types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        }
        return types
    }

    /** Refreshes the ongoing notification text without re-entering startForeground(). */
    private fun updateNotification() {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIF_ID, buildNotification(nm))
        } catch (_: Exception) {}
    }

    private fun startForegroundCompat() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val notification = buildNotification(nm)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIF_ID, notification, allowedForegroundTypes())
            } else {
                startForeground(NOTIF_ID, notification)
            }
        } catch (e: Exception) {
            // Fall back to the least-privileged type instead of crashing the process.
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIF_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                    )
                } else {
                    startForeground(NOTIF_ID, notification)
                }
            } catch (_: Exception) {
                isRunning = false
                stopSelf()
            }
        }
    }

    private fun buildNotification(nm: NotificationManager): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Đi Theo Đoàn & Bộ Đàm",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Giữ kết nối đoàn, âm thanh bộ đàm và bong bóng nổi khi tắt màn hình"
            }
            nm.createNotificationChannel(channel)
        }

        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pendingIntent = PendingIntent.getActivity(this, 0, openAppIntent, piFlags)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val roomLabel = if (roomCode.isNotEmpty()) "Phòng $roomCode" else "Đang kết nối"
        return builder
            .setContentTitle("Bản Đồ Hành Trình • Đi Theo Đoàn ($roomLabel)")
            .setContentText("Giữ kết nối, nhận cảnh báo & phát bộ đàm ngay cả khi tắt màn hình")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(pendingIntent)
            .setOngoing(true)
            .build()
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    private fun overlayLayoutType(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }
    }

    private fun canDrawOverlay(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(this)
        } else {
            true
        }
    }

    private fun refreshUiOnMain() {
        mainHandler.post {
            if (!isRunning) {
                removeAllOverlayViews()
                return@post
            }
            // Never call startForeground() here: this runs when the app goes to the
            // background, where Android 14+ forbids (re)starting location/mic FGS types.
            updateNotification()
            if (appInForeground || !bubbleVisible || !canDrawOverlay()) {
                removeAllOverlayViews()
                return@post
            }
            ensureBubbleAttached()
            updateBubbleBadge()
            if (isPanelOpen) {
                populatePanelHistory()
                updatePttButtonText()
            }
        }
    }

    private fun showToastPopupOnMain(title: String, body: String, urgent: Boolean) {
        mainHandler.post {
            refreshUiOnMain()
            if (appInForeground || !bubbleVisible || !canDrawOverlay() || isPanelOpen) return@post

            removeToastView()
            val container = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(12), dp(9), dp(12), dp(9))
                background = GradientDrawable().apply {
                    cornerRadius = dp(14).toFloat()
                    setColor(if (urgent) Color.parseColor("#B91C1C") else Color.parseColor("#0F172A"))
                    setStroke(dp(1), if (urgent) Color.parseColor("#FCA5A5") else Color.parseColor("#10B981"))
                }
                setOnClickListener {
                    removeToastView()
                    togglePanel()
                }
            }
            container.addView(TextView(this).apply {
                text = title
                setTextColor(Color.WHITE)
                textSize = 12.5f
                setTypeface(null, Typeface.BOLD)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            })
            container.addView(TextView(this).apply {
                text = body
                setTextColor(Color.parseColor("#E2E8F0"))
                textSize = 11.5f
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
            })

            val params = WindowManager.LayoutParams(
                dp(230),
                WindowManager.LayoutParams.WRAP_CONTENT,
                overlayLayoutType(),
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT
            ).apply {
                gravity = Gravity.TOP or Gravity.START
                val bx = bubbleParams?.x ?: dp(16)
                val by = bubbleParams?.y ?: dp(160)
                val screenW = resources.displayMetrics.widthPixels
                x = if (bx > screenW / 2) (bx - dp(238)).coerceAtLeast(dp(8)) else bx + dp(66)
                y = by.coerceAtLeast(dp(40))
            }

            try {
                windowManager?.addView(container, params)
                toastView = container
                toastParams = params
                hideToastRunnable?.let { mainHandler.removeCallbacks(it) }
                val r = Runnable { removeToastView() }
                hideToastRunnable = r
                mainHandler.postDelayed(r, 4500)
            } catch (_: Exception) {}
        }
    }

    private fun ensureBubbleAttached() {
        if (bubbleView != null) return

        val root = FrameLayout(this)
        val circle = TextView(this).apply {
            text = "🏍️"
            textSize = 22f
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#0F172A"))
                setStroke(dp(2), Color.parseColor("#10B981"))
            }
            elevation = dp(6).toFloat()
        }
        val circleParams = FrameLayout.LayoutParams(dp(56), dp(56)).apply {
            gravity = Gravity.BOTTOM or Gravity.START
            topMargin = dp(6)
            rightMargin = dp(6)
        }
        root.addView(circle, circleParams)
        bubbleIconView = circle

        val badge = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 11f
            setTypeface(null, Typeface.BOLD)
            gravity = Gravity.CENTER
            visibility = View.GONE
            elevation = dp(10).toFloat()
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#EF4444"))
                setStroke(dp(1), Color.WHITE)
            }
        }
        val badgeParams = FrameLayout.LayoutParams(dp(22), dp(22)).apply {
            gravity = Gravity.TOP or Gravity.END
        }
        root.addView(badge, badgeParams)
        badge.bringToFront()
        badgeView = badge

        val params = WindowManager.LayoutParams(
            dp(64),
            dp(64),
            overlayLayoutType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = resources.displayMetrics.widthPixels - dp(72)
            y = dp(180)
        }

        var initialX = 0
        var initialY = 0
        var touchX = 0f
        var touchY = 0f
        var moved = false

        root.setOnTouchListener { _, event ->
            when (event.action) {
                MotionEvent.ACTION_DOWN -> {
                    initialX = params.x
                    initialY = params.y
                    touchX = event.rawX
                    touchY = event.rawY
                    moved = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (event.rawX - touchX).toInt()
                    val dy = (event.rawY - touchY).toInt()
                    if (abs(dx) > dp(6) || abs(dy) > dp(6)) {
                        moved = true
                    }
                    params.x = initialX + dx
                    params.y = (initialY + dy).coerceAtLeast(dp(24))
                    try {
                        windowManager?.updateViewLayout(root, params)
                    } catch (_: Exception) {}
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (!moved) {
                        togglePanel()
                    } else {
                        // Snap to nearest horizontal screen edge like Messenger/Zalo
                        val screenW = resources.displayMetrics.widthPixels
                        params.x = if (params.x + dp(32) < screenW / 2) dp(8) else screenW - dp(72)
                        try {
                            windowManager?.updateViewLayout(root, params)
                        } catch (_: Exception) {}
                    }
                    true
                }
                else -> false
            }
        }

        try {
            windowManager?.addView(root, params)
            bubbleView = root
            bubbleParams = params
        } catch (_: Exception) {}
    }

    private fun updateBubbleBadge() {
        val badge = badgeView ?: return
        if (unreadCount > 0 && !isPanelOpen) {
            badge.text = if (unreadCount > 9) "9+" else unreadCount.toString()
            badge.visibility = View.VISIBLE
            (bubbleIconView?.background as? GradientDrawable)?.setStroke(
                dp(2),
                Color.parseColor("#EF4444")
            )
        } else {
            badge.visibility = View.GONE
            (bubbleIconView?.background as? GradientDrawable)?.setStroke(
                dp(2),
                Color.parseColor("#10B981")
            )
        }
    }

    private fun togglePanel() {
        if (isPanelOpen) {
            closePanel()
        } else {
            openPanel()
        }
    }

    private fun openPanel() {
        removeToastView()
        if (panelView != null) return
        unreadCount = 0
        isPanelOpen = true
        updateBubbleBadge()

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(12), dp(14), dp(12))
            background = GradientDrawable().apply {
                cornerRadius = dp(18).toFloat()
                setColor(Color.parseColor("#F20F172A"))
                setStroke(dp(1), Color.parseColor("#334155"))
            }
        }

        // Header
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val title = TextView(this).apply {
            text = if (roomCode.isNotEmpty()) "Đoàn • $roomCode" else "Đi Theo Đoàn"
            setTextColor(Color.WHITE)
            textSize = 14.5f
            setTypeface(null, Typeface.BOLD)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }
        val openAppBtn = TextView(this).apply {
            text = "Mở App"
            setTextColor(Color.parseColor("#34D399"))
            textSize = 12f
            setTypeface(null, Typeface.BOLD)
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = GradientDrawable().apply {
                cornerRadius = dp(8).toFloat()
                setColor(Color.parseColor("#1E293B"))
            }
            setOnClickListener {
                closePanel()
                val launch = Intent(this@ConvoyOverlayService, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                }
                startActivity(launch)
            }
        }
        val hideBtn = TextView(this).apply {
            text = "Ẩn"
            setTextColor(Color.parseColor("#FCA5A5"))
            textSize = 12f
            setTypeface(null, Typeface.BOLD)
            setPadding(dp(9), dp(5), dp(9), dp(5))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                marginEnd = dp(6)
            }
            background = GradientDrawable().apply {
                cornerRadius = dp(8).toFloat()
                setColor(Color.parseColor("#3F1D24"))
            }
            setOnClickListener {
                bubbleVisible = false
                removeAllOverlayViews()
                onActionCallback?.invoke("hideBubble", null)
            }
        }
        val closeBtn = TextView(this).apply {
            text = "  ✕"
            setTextColor(Color.parseColor("#94A3B8"))
            textSize = 16f
            setPadding(dp(6), dp(4), dp(4), dp(4))
            setOnClickListener { closePanel() }
        }
        header.addView(title)
        header.addView(hideBtn)
        header.addView(openAppBtn)
        header.addView(closeBtn)
        card.addView(header)

        // Quick Alerts Label
        card.addView(TextView(this).apply {
            text = "Gửi cảnh báo nhanh cho đoàn:"
            setTextColor(Color.parseColor("#94A3B8"))
            textSize = 11.5f
            setPadding(0, dp(8), 0, dp(6))
        })

        // 4 Quick Alert Buttons
        val btnRow1 = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
        }
        val btnRow2 = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, dp(6), 0, 0)
        }
        btnRow1.addView(makeAlertButton("🆘 SOS", "sos", "#DC2626"))
        btnRow1.addView(makeAlertButton("⛽ Đổ xăng", "fuel", "#D97706"))
        btnRow2.addView(makeAlertButton("☕ Nghỉ chân", "rest", "#0284C7"))
        btnRow2.addView(makeAlertButton("⏳ Đợi đoàn", "wait", "#7C3AED"))
        card.addView(btnRow1)
        card.addView(btnRow2)

        // 1-Tap Walkie-Talkie Button
        val pttBtn = TextView(this).apply {
            gravity = Gravity.CENTER
            textSize = 13f
            setTypeface(null, Typeface.BOLD)
            setTextColor(Color.WHITE)
            setPadding(dp(12), dp(9), dp(12), dp(9))
            setOnClickListener {
                onActionCallback?.invoke("togglePtt", null)
            }
        }
        val pttLp = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply {
            topMargin = dp(8)
        }
        card.addView(pttBtn, pttLp)
        panelPttBtn = pttBtn
        updatePttButtonText()

        // Alert History Section
        card.addView(TextView(this).apply {
            text = "Lịch sử cảnh báo đội viên:"
            setTextColor(Color.parseColor("#94A3B8"))
            textSize = 11.5f
            setPadding(0, dp(10), 0, dp(4))
        })

        val historyScroll = ScrollView(this).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(150)
            )
        }
        val historyList = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        historyScroll.addView(historyList)
        card.addView(historyScroll)
        panelHistoryContainer = historyList
        populatePanelHistory()

        val params = WindowManager.LayoutParams(
            dp(310),
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayLayoutType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.CENTER
        }

        try {
            windowManager?.addView(card, params)
            panelView = card
            panelParams = params
        } catch (_: Exception) {
            isPanelOpen = false
        }
    }

    private fun makeAlertButton(label: String, type: String, colorHex: String): TextView {
        return TextView(this).apply {
            text = label
            setTextColor(Color.WHITE)
            textSize = 12.5f
            setTypeface(null, Typeface.BOLD)
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(8), dp(8), dp(8))
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginEnd = dp(6)
            }
            background = GradientDrawable().apply {
                cornerRadius = dp(10).toFloat()
                setColor(Color.parseColor(colorHex))
            }
            setOnClickListener {
                onActionCallback?.invoke("sendAlert", type)
                showToastPopupOnMain("Đã gửi $label", "Đã phát tới toàn bộ thành viên trong đoàn", type == "sos")
                closePanel()
            }
        }
    }

    private fun updatePttButtonText() {
        val btn = panelPttBtn ?: return
        btn.text = if (isPttRecording) "⏹️ Đang thu bộ đàm • Chạm để gửi" else "🎙️ Bộ đàm 1-chạm (tự ngắt)"
        btn.background = GradientDrawable().apply {
            cornerRadius = dp(10).toFloat()
            setColor(Color.parseColor(if (isPttRecording) "#DC2626" else "#059669"))
        }
    }

    private fun populatePanelHistory() {
        val container = panelHistoryContainer ?: return
        container.removeAllViews()
        if (alertHistory.isEmpty()) {
            container.addView(TextView(this).apply {
                text = "Chưa có cảnh báo nào từ đội viên."
                setTextColor(Color.parseColor("#64748B"))
                textSize = 12f
                setPadding(0, dp(8), 0, dp(8))
            })
            return
        }

        for (item in alertHistory.take(15)) {
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(10), dp(7), dp(10), dp(7))
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply {
                    bottomMargin = dp(5)
                }
                background = GradientDrawable().apply {
                    cornerRadius = dp(9).toFloat()
                    val urgent = item["urgent"] == "1"
                    setColor(Color.parseColor(if (urgent) "#450A0A" else "#1E293B"))
                }
            }
            row.addView(TextView(this).apply {
                text = "${item["emoji"] ?: "📣"} ${item["sender"] ?: "Thành viên"} • ${item["title"] ?: ""}"
                setTextColor(Color.WHITE)
                textSize = 12f
                setTypeface(null, Typeface.BOLD)
            })
            val timeStr = item["time"] ?: ""
            val msgStr = item["msg"] ?: ""
            val sub = if (msgStr.isNotEmpty()) "$timeStr — $msgStr" else timeStr
            if (sub.isNotEmpty()) {
                row.addView(TextView(this).apply {
                    text = sub
                    setTextColor(Color.parseColor("#CBD5E1"))
                    textSize = 11f
                })
            }
            container.addView(row)
        }
    }

    private fun closePanel() {
        isPanelOpen = false
        panelHistoryContainer = null
        panelPttBtn = null
        panelView?.let {
            try { windowManager?.removeView(it) } catch (_: Exception) {}
        }
        panelView = null
        panelParams = null
        updateBubbleBadge()
    }

    private fun removeToastView() {
        toastView?.let {
            try { windowManager?.removeView(it) } catch (_: Exception) {}
        }
        toastView = null
        toastParams = null
    }

    private fun removeAllOverlayViews() {
        closePanel()
        removeToastView()
        bubbleView?.let {
            try { windowManager?.removeView(it) } catch (_: Exception) {}
        }
        bubbleView = null
        bubbleParams = null
        badgeView = null
        bubbleIconView = null
    }
}
