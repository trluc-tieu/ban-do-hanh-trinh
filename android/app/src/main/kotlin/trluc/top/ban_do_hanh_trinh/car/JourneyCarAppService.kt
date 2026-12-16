package trluc.top.ban_do_hanh_trinh.car

import android.content.Intent
import android.content.pm.ApplicationInfo
import androidx.car.app.CarAppService
import androidx.car.app.Screen
import androidx.car.app.Session
import androidx.car.app.validation.HostValidator

/**
 * Android Auto entry point (Car App Library, template-based).
 *
 * Shows the live journey recording (km, new km, time, speed) with Start/Pause/Stop
 * buttons and the convoy quick alerts (SOS, fuel, rest, wait) on the car display.
 */
class JourneyCarAppService : CarAppService() {

    override fun createHostValidator(): HostValidator {
        val debuggable = (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        return if (debuggable) {
            HostValidator.ALLOW_ALL_HOSTS_VALIDATOR
        } else {
            HostValidator.Builder(applicationContext)
                .addAllowedHosts(androidx.car.app.R.array.hosts_allowlist_sample)
                .build()
        }
    }

    override fun onCreateSession(): Session = JourneyCarSession()
}

class JourneyCarSession : Session() {
    override fun onCreateScreen(intent: Intent): Screen = JourneyCarScreen(carContext)
}
