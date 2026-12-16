package trluc.top.ban_do_hanh_trinh.car

import android.os.Handler
import android.os.Looper
import java.util.concurrent.CopyOnWriteArraySet

/**
 * In-process bridge between the Flutter app (via MethodChannel "trluc.top/android_auto"
 * in MainActivity) and the Android Auto screens.
 *
 * Flutter pushes a snapshot of the journey / convoy state; car screens read it and
 * invalidate themselves. Button taps on the car screen are forwarded back to Flutter
 * through [actionHandler].
 */
object CarBridge {
    data class State(
        val appAttached: Boolean = false,
        val isRecording: Boolean = false,
        val isPaused: Boolean = false,
        val isBusy: Boolean = false,
        val distanceKm: Double = 0.0,
        val newDistanceKm: Double = 0.0,
        val duration: String = "00:00",
        val speedKmh: Double = 0.0,
        val vehicleLabel: String = "",
        val inGroup: Boolean = false,
        val roomCode: String = "",
        val memberCount: Int = 0,
        val lostMembers: Int = 0,
        val lastAlert: String = "",
        val backgroundMonitoring: Boolean = false,
    )

    @Volatile
    var state: State = State()
        private set

    /** Set by MainActivity while a Flutter engine is alive; null otherwise. */
    @Volatile
    var actionHandler: ((action: String, arg: String?) -> Unit)? = null

    private val listeners = CopyOnWriteArraySet<() -> Unit>()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun addListener(listener: () -> Unit) {
        listeners.add(listener)
    }

    fun removeListener(listener: () -> Unit) {
        listeners.remove(listener)
    }

    fun setAttached(attached: Boolean) {
        state = if (attached) state.copy(appAttached = true) else State(appAttached = false)
        notifyListeners()
    }

    fun updateFromFlutter(map: Map<*, *>) {
        fun d(key: String): Double = (map[key] as? Number)?.toDouble() ?: 0.0
        fun i(key: String): Int = (map[key] as? Number)?.toInt() ?: 0
        fun b(key: String): Boolean = map[key] as? Boolean ?: false
        fun s(key: String): String = map[key]?.toString() ?: ""

        state = State(
            appAttached = true,
            isRecording = b("isRecording"),
            isPaused = b("isPaused"),
            isBusy = b("isBusy"),
            distanceKm = d("distanceKm"),
            newDistanceKm = d("newDistanceKm"),
            duration = s("duration").ifEmpty { "00:00" },
            speedKmh = d("speedKmh"),
            vehicleLabel = s("vehicleLabel"),
            inGroup = b("inGroup"),
            roomCode = s("roomCode"),
            memberCount = i("memberCount"),
            lostMembers = i("lostMembers"),
            lastAlert = s("lastAlert"),
            backgroundMonitoring = b("backgroundMonitoring"),
        )
        notifyListeners()
    }

    /** Returns false when the phone app is not running (no Flutter engine to act). */
    fun dispatch(action: String, arg: String? = null): Boolean {
        val handler = actionHandler ?: return false
        mainHandler.post {
            try {
                handler(action, arg)
            } catch (_: Exception) {
            }
        }
        return true
    }

    private fun notifyListeners() {
        mainHandler.post {
            for (l in listeners) {
                try {
                    l()
                } catch (_: Exception) {
                }
            }
        }
    }
}
