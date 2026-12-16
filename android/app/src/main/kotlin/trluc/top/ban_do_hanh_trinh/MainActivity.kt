package trluc.top.ban_do_hanh_trinh

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Surface
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import trluc.top.ban_do_hanh_trinh.car.CarBridge

class MainActivity : FlutterActivity() {
    private var compassHandler: CompassStreamHandler? = null
    private var pendingApkPath: String? = null
    private var overlayChannelRef: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val handler = CompassStreamHandler(applicationContext)
        compassHandler = handler
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "trluc.top/compass")
            .setStreamHandler(handler)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "trluc.top/story_creator")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "encodeStoryVideo" -> {
                        val frameDirPath = call.argument<String>("frameDir")
                        val frameCount = call.argument<Int>("frameCount") ?: 0
                        val width = call.argument<Int>("width") ?: 720
                        val height = call.argument<Int>("height") ?: 1280
                        val fps = call.argument<Int>("fps") ?: 24
                        val outputPath = call.argument<String>("outputPath")
                        val audioTheme = call.argument<String>("audioTheme")

                        if (frameDirPath == null || outputPath == null) {
                            result.error("INVALID_ARGS", "Missing frame directory or output path", null)
                            return@setMethodCallHandler
                        }

                        Thread {
                            val frameDir = File(frameDirPath)
                            val outputFile = File(outputPath)
                            // Catch Throwable: an OutOfMemoryError on this worker thread
                            // would otherwise kill the whole app process.
                            val success = try {
                                StoryVideoEncoder.encodeFramesToMp4(
                                    frameDir, frameCount, width, height, fps, outputFile, audioTheme
                                )
                            } catch (_: Throwable) {
                                false
                            }
                            runOnUiThread {
                                if (success && outputFile.exists()) {
                                    result.success(outputFile.absolutePath)
                                } else {
                                    result.error("ENCODE_FAILED", "Failed to encode story video", null)
                                }
                            }
                        }.start()
                    }

                    "saveMediaToGallery" -> {
                        val filePath = call.argument<String>("filePath")
                        val isVideo = call.argument<Boolean>("isVideo") ?: false
                        val title = call.argument<String>("title") ?: "BanDoHanhTrinh"

                        if (filePath == null) {
                            result.error("INVALID_PATH", "Empty file path", null)
                            return@setMethodCallHandler
                        }

                        Thread {
                            val file = File(filePath)
                            val uri = try {
                                StoryVideoEncoder.saveMediaToGallery(applicationContext, file, isVideo, title)
                            } catch (_: Throwable) {
                                null
                            }
                            runOnUiThread {
                                result.success(uri)
                            }
                        }.start()
                    }

                    else -> result.notImplemented()
                }
            }

        val audioChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "trluc.top/group_audio")
        audioChannel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getBatteryLevel" -> {
                        result.success(GroupAudioHelper.getBatteryLevel(applicationContext))
                    }

                    "startRecording" -> {
                        val started = GroupAudioHelper.startRecording(applicationContext) { bytes, durationMs ->
                            if (bytes != null) {
                                audioChannel.invokeMethod(
                                    "onPttAutoStopped",
                                    mapOf("bytes" to bytes, "durationMs" to durationMs)
                                )
                            } else {
                                audioChannel.invokeMethod("onPttAutoStopped", null)
                            }
                        }
                        result.success(started)
                    }

                    "stopRecording" -> {
                        Thread {
                            val data = GroupAudioHelper.stopRecording()
                            runOnUiThread {
                                if (data != null) {
                                    result.success(
                                        mapOf(
                                            "bytes" to data.first,
                                            "durationMs" to data.second
                                        )
                                    )
                                } else {
                                    result.success(null)
                                }
                            }
                        }.start()
                    }

                    "playAudioBytes" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        if (bytes == null || bytes.isEmpty()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        // Reply exactly once: a second reply throws IllegalStateException
                        // ("Reply already submitted") and crashes the app.
                        val replied = java.util.concurrent.atomic.AtomicBoolean(false)
                        GroupAudioHelper.playAudioBytes(applicationContext, bytes) {
                            if (replied.compareAndSet(false, true)) {
                                runOnUiThread {
                                    result.success(true)
                                }
                            }
                        }
                    }

                    "stopPlayback" -> {
                        GroupAudioHelper.stopPlayback()
                        result.success(true)
                    }

                    "playAlertTone" -> {
                        val urgent = call.argument<Boolean>("urgent") ?: false
                        val speechText = call.argument<String>("speechText")
                        GroupAudioHelper.playAlertTone(applicationContext, urgent, speechText)
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }

        val overlayChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "trluc.top/group_overlay")
        overlayChannelRef = overlayChannel
        ConvoyOverlayService.onActionCallback = { action, arg ->
            runOnUiThread {
                overlayChannel.invokeMethod(
                    "onOverlayAction",
                    mapOf("action" to action, "arg" to arg)
                )
            }
        }
        overlayChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "moveToBackground" -> {
                    moveTaskToBack(true)
                    result.success(true)
                }

                "hasOverlayPermission" -> {
                    val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        Settings.canDrawOverlays(applicationContext)
                    } else {
                        true
                    }
                    result.success(granted)
                }

                "requestOverlayPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:$packageName")
                        ).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                    }
                    result.success(true)
                }

                "startOverlayService" -> {
                    val room = call.argument<String>("roomCode") ?: ""
                    val showBubble = call.argument<Boolean>("showBubble") ?: true
                    val pttRecording = call.argument<Boolean>("pttRecording") ?: false
                    @Suppress("UNCHECKED_CAST")
                    val alerts = call.argument<List<Map<String, String>>>("alerts") ?: emptyList()
                    ConvoyOverlayService.updateState(room, showBubble, pttRecording, alerts)
                    val svcIntent = Intent(applicationContext, ConvoyOverlayService::class.java).apply {
                        action = ConvoyOverlayService.ACTION_START
                    }
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(svcIntent)
                        } else {
                            startService(svcIntent)
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        // e.g. ForegroundServiceStartNotAllowedException when called from background
                        result.error("FGS_START_FAILED", e.message, null)
                    }
                }

                "updateOverlayState" -> {
                    val room = call.argument<String>("roomCode") ?: ""
                    val showBubble = call.argument<Boolean>("showBubble") ?: true
                    val pttRecording = call.argument<Boolean>("pttRecording") ?: false
                    @Suppress("UNCHECKED_CAST")
                    val alerts = call.argument<List<Map<String, String>>>("alerts") ?: emptyList()
                    ConvoyOverlayService.updateState(room, showBubble, pttRecording, alerts)
                    result.success(true)
                }

                "showHeadsUp" -> {
                    val title = call.argument<String>("title") ?: "Thông báo đoàn"
                    val body = call.argument<String>("body") ?: ""
                    val urgent = call.argument<Boolean>("urgent") ?: false
                    ConvoyOverlayService.showHeadsUpNotification(title, body, urgent)
                    result.success(true)
                }

                "stopOverlayService" -> {
                    ConvoyOverlayService.forceStop(applicationContext)
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }

        val carChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "trluc.top/android_auto")
        CarBridge.actionHandler = { action, arg ->
            carChannel.invokeMethod("onCarAction", mapOf("action" to action, "arg" to arg))
        }
        CarBridge.setAttached(true)
        carChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "updateState" -> {
                    val map = call.arguments as? Map<*, *>
                    if (map != null) CarBridge.updateFromFlutter(map)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "trluc.top/app_updater")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getAppVersion" -> {
                        try {
                            val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                packageManager.getPackageInfo(
                                    packageName,
                                    PackageManager.PackageInfoFlags.of(0)
                                )
                            } else {
                                @Suppress("DEPRECATION")
                                packageManager.getPackageInfo(packageName, 0)
                            }
                            val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                pkgInfo.longVersionCode
                            } else {
                                @Suppress("DEPRECATION")
                                pkgInfo.versionCode.toLong()
                            }
                            result.success(
                                mapOf(
                                    "versionName" to (pkgInfo.versionName ?: "1.0.0"),
                                    "versionCode" to versionCode
                                )
                            )
                        } catch (e: Exception) {
                            result.error("VERSION_ERROR", e.message, null)
                        }
                    }

                    "canInstallPackages" -> {
                        val canInstall = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            packageManager.canRequestPackageInstalls()
                        } else {
                            true
                        }
                        result.success(canInstall)
                    }

                    "openInstallPermissionSettings" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                ).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(intent)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("SETTINGS_ERROR", e.message, null)
                        }
                    }

                    "installApk" -> {
                        val filePath = call.argument<String>("filePath")
                        if (filePath.isNullOrBlank()) {
                            result.error("INVALID_PATH", "Đường dẫn APK trống", null)
                            return@setMethodCallHandler
                        }
                        val apkFile = File(filePath)
                        if (!apkFile.exists()) {
                            result.error("FILE_NOT_FOUND", "Không tìm thấy tệp APK đã tải về", null)
                            return@setMethodCallHandler
                        }

                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            !packageManager.canRequestPackageInstalls()
                        ) {
                            pendingApkPath = filePath
                            try {
                                val permIntent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                )
                                startActivity(permIntent)
                                result.success("NEEDS_PERMISSION")
                            } catch (e: Exception) {
                                result.error("PERMISSION_INTENT_ERROR", e.message, null)
                            }
                            return@setMethodCallHandler
                        }

                        try {
                            launchPackageInstaller(apkFile)
                            result.success("INSTALLER_LAUNCHED")
                        } catch (e: Exception) {
                            result.error("INSTALL_ERROR", e.message, null)
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onResume() {
        super.onResume()
        ConvoyOverlayService.setAppInForeground(true)
        syncOverlayPermissionToFlutter()
        Handler(Looper.getMainLooper()).postDelayed({
            syncOverlayPermissionToFlutter()
        }, 350)

        val path = pendingApkPath
        if (path != null &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.canRequestPackageInstalls()
        ) {
            pendingApkPath = null
            val apkFile = File(path)
            if (apkFile.exists()) {
                try {
                    launchPackageInstaller(apkFile)
                } catch (_: Exception) {
                }
            }
        }
    }

    override fun onStop() {
        super.onStop()
        if (!isChangingConfigurations) {
            ConvoyOverlayService.setAppInForeground(false)
        }
    }

    private fun syncOverlayPermissionToFlutter() {
        val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(applicationContext)
        } else {
            true
        }
        overlayChannelRef?.invokeMethod("onOverlayPermissionChanged", granted)
    }

    private fun launchPackageInstaller(apkFile: File) {
        val authority = "$packageName.apkinstaller.fileprovider"
        val apkUri = FileProvider.getUriForFile(this, authority, apkFile)
        val installIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(apkUri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(installIntent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        // The Flutter engine dies with this activity: tell Android Auto screens.
        CarBridge.actionHandler = null
        CarBridge.setAttached(false)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        compassHandler?.stop()
        if (isFinishing) {
            ConvoyOverlayService.forceStop(applicationContext)
        }
        super.onDestroy()
    }
}

/**
 * Streams device heading (degrees clockwise from magnetic north, 0..360)
 * using the fused Rotation Vector sensor (fallback: Geomagnetic Rotation Vector).
 * Compensates for current screen rotation (portrait / landscape).
 */
class CompassStreamHandler(private val context: Context) : EventChannel.StreamHandler, SensorEventListener {
    private val sensorManager = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private var events: EventChannel.EventSink? = null
    private val rotationMatrix = FloatArray(9)
    private val remapped = FloatArray(9)
    private val orientation = FloatArray(3)
    private var lastSent = -1000.0
    private var lastSentAt = 0L

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
        events = sink
        val sensor = sensorManager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
            ?: sensorManager.getDefaultSensor(Sensor.TYPE_GEOMAGNETIC_ROTATION_VECTOR)
        if (sensor == null) {
            sink?.error("NO_SENSOR", "Thiết bị không có cảm biến la bàn", null)
            return
        }
        sensorManager.registerListener(this, sensor, SensorManager.SENSOR_DELAY_UI)
    }

    override fun onCancel(arguments: Any?) {
        stop()
    }

    fun stop() {
        sensorManager.unregisterListener(this)
        events = null
    }

    @Suppress("DEPRECATION")
    private fun displayRotation(): Int {
        return try {
            val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            wm.defaultDisplay.rotation
        } catch (_: Exception) {
            Surface.ROTATION_0
        }
    }

    override fun onSensorChanged(event: SensorEvent) {
        val sink = events ?: return
        SensorManager.getRotationMatrixFromVector(rotationMatrix, event.values)

        val (axisX, axisY) = when (displayRotation()) {
            Surface.ROTATION_90 -> Pair(SensorManager.AXIS_Y, SensorManager.AXIS_MINUS_X)
            Surface.ROTATION_180 -> Pair(SensorManager.AXIS_MINUS_X, SensorManager.AXIS_MINUS_Y)
            Surface.ROTATION_270 -> Pair(SensorManager.AXIS_MINUS_Y, SensorManager.AXIS_X)
            else -> Pair(SensorManager.AXIS_X, SensorManager.AXIS_Y)
        }
        SensorManager.remapCoordinateSystem(rotationMatrix, axisX, axisY, remapped)
        SensorManager.getOrientation(remapped, orientation)

        var heading = Math.toDegrees(orientation[0].toDouble())
        if (heading < 0) heading += 360.0

        // Throttle: only emit when heading changed >= 2 degrees or every 500ms
        val now = System.currentTimeMillis()
        var diff = Math.abs(heading - lastSent)
        if (diff > 180) diff = 360 - diff
        if (diff >= 2.0 || now - lastSentAt > 500) {
            lastSent = heading
            lastSentAt = now
            sink.success(heading)
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
}
