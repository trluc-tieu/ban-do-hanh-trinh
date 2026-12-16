package trluc.top.ban_do_hanh_trinh.car

import android.os.SystemClock
import androidx.car.app.CarContext
import androidx.car.app.CarToast
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.CarColor
import androidx.car.app.model.ItemList
import androidx.car.app.model.ListTemplate
import androidx.car.app.model.MessageTemplate
import androidx.car.app.model.Pane
import androidx.car.app.model.PaneTemplate
import androidx.car.app.model.Row
import androidx.car.app.model.Template
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import java.util.Locale

/**
 * Main Android Auto screen: live journey stats + Start/Pause/Stop, and an entry to
 * the convoy quick alerts. Keeps the same title and row count on every refresh so
 * Android Auto treats updates as "refreshes" (no template step quota is consumed).
 */
class JourneyCarScreen(carContext: CarContext) : Screen(carContext) {

    private var lastInvalidateAt = 0L
    private var pendingInvalidate = false
    private val listener: () -> Unit = { scheduleInvalidate() }

    init {
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) {
                CarBridge.addListener(listener)
                invalidate()
            }

            override fun onStop(owner: LifecycleOwner) {
                CarBridge.removeListener(listener)
            }
        })
    }

    /** Car hosts throttle frequent template updates: refresh at most every ~1.5 s. */
    private fun scheduleInvalidate() {
        val now = SystemClock.elapsedRealtime()
        val wait = 1500 - (now - lastInvalidateAt)
        if (wait <= 0) {
            lastInvalidateAt = now
            invalidate()
        } else if (!pendingInvalidate) {
            pendingInvalidate = true
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                pendingInvalidate = false
                lastInvalidateAt = SystemClock.elapsedRealtime()
                invalidate()
            }, wait)
        }
    }

    override fun onGetTemplate(): Template {
        val s = CarBridge.state
        if (!s.appAttached) {
            return MessageTemplate.Builder(
                "Mở ứng dụng Bản Đồ Hành Trình trên điện thoại (khi xe đang dừng) để kết nối với Android Auto."
            )
                .setTitle("Bản Đồ Hành Trình")
                .setHeaderAction(Action.APP_ICON)
                .addAction(
                    Action.Builder()
                        .setTitle("Thử lại")
                        .setOnClickListener { invalidate() }
                        .build()
                )
                .build()
        }

        val status = when {
            s.isBusy -> "Đang xử lý..."
            s.isRecording && s.isPaused -> "Đã tạm dừng ghi hành trình"
            s.isRecording -> "Đang ghi hành trình" +
                (if (s.vehicleLabel.isNotEmpty()) " • ${s.vehicleLabel}" else "")
            s.backgroundMonitoring -> "Đang canh gác ngầm (tự ghi khi xe chạy)"
            else -> "Chưa ghi hành trình"
        }

        val pane = Pane.Builder()
            .addRow(Row.Builder().setTitle(status).build())
            .addRow(
                Row.Builder()
                    .setTitle("Quãng đường: ${fmtKm(s.distanceKm)} km")
                    .addText("Khám phá mới: +${fmtKm(s.newDistanceKm)} km")
                    .build()
            )
            .addRow(
                Row.Builder()
                    .setTitle("Thời gian: ${s.duration}")
                    .addText("Tốc độ: ${s.speedKmh.toInt()} km/h")
                    .build()
            )
            .addRow(groupRow(s))

        if (s.isRecording) {
            pane.addAction(
                Action.Builder()
                    .setTitle(if (s.isPaused) "Tiếp tục" else "Tạm dừng")
                    .setOnClickListener { send(if (s.isPaused) "resume" else "pause") }
                    .build()
            )
            pane.addAction(
                Action.Builder()
                    .setTitle("Kết thúc")
                    .setBackgroundColor(CarColor.RED)
                    .setOnClickListener { send("stop", toast = "Đang lưu hành trình...") }
                    .build()
            )
        } else {
            pane.addAction(
                Action.Builder()
                    .setTitle("Bắt đầu ghi")
                    .setBackgroundColor(CarColor.GREEN)
                    .setOnClickListener { send("start", toast = "Bắt đầu ghi hành trình") }
                    .build()
            )
        }

        val builder = PaneTemplate.Builder(pane.build())
            .setTitle("Bản Đồ Hành Trình")
            .setHeaderAction(Action.APP_ICON)

        if (s.inGroup) {
            builder.setActionStrip(
                ActionStrip.Builder()
                    .addAction(
                        Action.Builder()
                            .setTitle("Cảnh báo đoàn")
                            .setOnClickListener {
                                screenManager.push(ConvoyAlertsCarScreen(carContext))
                            }
                            .build()
                    )
                    .build()
            )
        }
        return builder.build()
    }

    private fun groupRow(s: CarBridge.State): Row {
        if (!s.inGroup) {
            return Row.Builder()
                .setTitle("Đi Theo Đoàn: chưa tham gia")
                .addText("Tạo/nhập mã phòng trên điện thoại khi xe dừng")
                .build()
        }
        val lost = if (s.lostMembers > 0) " • ${s.lostMembers} mất tín hiệu" else ""
        return Row.Builder()
            .setTitle("Đoàn ${s.roomCode}: ${s.memberCount} thành viên$lost")
            .addText(if (s.lastAlert.isNotEmpty()) s.lastAlert else "Chưa có cảnh báo mới")
            .build()
    }

    private fun send(action: String, arg: String? = null, toast: String? = null) {
        val ok = CarBridge.dispatch(action, arg)
        val msg = if (ok) toast else "Ứng dụng trên điện thoại chưa sẵn sàng"
        if (msg != null) {
            CarToast.makeText(carContext, msg, CarToast.LENGTH_SHORT).show()
        }
    }

    private fun fmtKm(v: Double): String = String.format(Locale.US, "%.1f", v)
}

/** Convoy quick alerts list (same 4 alerts as the phone bubble). */
class ConvoyAlertsCarScreen(carContext: CarContext) : Screen(carContext) {

    private val alerts = listOf(
        Triple("sos", "🆘 SOS khẩn cấp", "Báo khẩn cho toàn đoàn"),
        Triple("fuel", "⛽ Đổ xăng", "Báo đoàn bạn ghé đổ xăng"),
        Triple("rest", "☕ Nghỉ chân", "Đề nghị cả đoàn nghỉ chân"),
        Triple("wait", "⏳ Đợi đoàn", "Nhờ đoàn chờ bạn"),
    )

    override fun onGetTemplate(): Template {
        val list = ItemList.Builder()
        for ((type, title, desc) in alerts) {
            list.addItem(
                Row.Builder()
                    .setTitle(title)
                    .addText(desc)
                    .setOnClickListener {
                        val ok = CarBridge.dispatch("alert", type)
                        CarToast.makeText(
                            carContext,
                            if (ok) "Đã gửi: $title" else "Ứng dụng trên điện thoại chưa sẵn sàng",
                            CarToast.LENGTH_SHORT
                        ).show()
                        if (ok) screenManager.pop()
                    }
                    .build()
            )
        }
        return ListTemplate.Builder()
            .setSingleList(list.build())
            .setTitle("Cảnh báo nhanh cho đoàn")
            .setHeaderAction(Action.BACK)
            .build()
    }
}
