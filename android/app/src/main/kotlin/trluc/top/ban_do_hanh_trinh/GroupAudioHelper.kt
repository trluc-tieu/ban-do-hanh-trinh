package trluc.top.ban_do_hanh_trinh

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.media.ToneGenerator
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.io.File
import java.io.FileOutputStream
import java.util.Locale

object GroupAudioHelper {
    private var recorder: MediaRecorder? = null
    private var currentRecordFile: File? = null
    private var recordStartMs: Long = 0L
    private var lastVoiceMs: Long = 0L
    private var hasHeardSpeech: Boolean = false
    private var player: MediaPlayer? = null
    private var focusRequest: AudioFocusRequest? = null
    private var audioManagerRef: AudioManager? = null
    private var tts: TextToSpeech? = null
    private var ttsReady: Boolean = false
    private var pendingSpeech: String? = null
    private var appContextRef: Context? = null

    private val handler = Handler(Looper.getMainLooper())
    private var vadRunnable: Runnable? = null

    fun getBatteryLevel(context: Context): Int? {
        return try {
            val bm = context.getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
            val pct = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
            if (pct in 0..100) pct else null
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Starts hands-free PTT recording (1-tap start, auto-stops after ~1.6s of silence).
     * Calls [onAutoStopped] on the main thread when silence or max-duration triggers stop.
     */
    @Synchronized
    fun startRecording(
        context: Context,
        onAutoStopped: (ByteArray?, Int) -> Unit
    ): Boolean {
        stopRecordingInternal(deleteFile = true)
        return try {
            val outFile = File(context.cacheDir, "ptt_rec_${System.currentTimeMillis()}.m4a")
            val rec = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(context)
            } else {
                @Suppress("DEPRECATION")
                MediaRecorder()
            }
            rec.apply {
                setAudioSource(MediaRecorder.AudioSource.VOICE_COMMUNICATION)
                setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                setAudioSamplingRate(16000)
                setAudioEncodingBitRate(12000)
                setAudioChannels(1)
                setMaxDuration(15000)
                setOutputFile(outFile.absolutePath)
                prepare()
                start()
            }
            recorder = rec
            currentRecordFile = outFile
            val now = System.currentTimeMillis()
            recordStartMs = now
            lastVoiceMs = now
            hasHeardSpeech = false

            startSilenceMonitor(onAutoStopped)
            true
        } catch (e: Exception) {
            e.printStackTrace()
            stopRecordingInternal(deleteFile = true)
            false
        }
    }

    private fun startSilenceMonitor(onAutoStopped: (ByteArray?, Int) -> Unit) {
        vadRunnable?.let { handler.removeCallbacks(it) }
        val runnable = object : Runnable {
            override fun run() {
                val rec = recorder ?: return
                val now = System.currentTimeMillis()
                val totalElapsed = now - recordStartMs

                val amp = try {
                    rec.maxAmplitude
                } catch (_: Exception) {
                    0
                }

                // Voice threshold (~1100 out of 32767 filters idle hum; keeps talking active)
                if (amp > 1100) {
                    hasHeardSpeech = true
                    lastVoiceMs = now
                }

                val silenceDuration = now - lastVoiceMs
                val shouldAutoStop =
                    (totalElapsed >= 14500) ||
                    (hasHeardSpeech && totalElapsed >= 1200 && silenceDuration >= 1600) ||
                    (!hasHeardSpeech && totalElapsed >= 3800)

                if (shouldAutoStop) {
                    val data = stopRecording()
                    onAutoStopped(data?.first, data?.second ?: 0)
                } else {
                    handler.postDelayed(this, 160)
                }
            }
        }
        vadRunnable = runnable
        handler.postDelayed(runnable, 250)
    }

    @Synchronized
    fun stopRecording(): Pair<ByteArray, Int>? {
        val elapsedMs = (System.currentTimeMillis() - recordStartMs).toInt()
        val file = currentRecordFile
        stopRecordingInternal(deleteFile = false)

        if (file == null || !file.exists()) return null
        return try {
            if (elapsedMs < 400 || file.length() < 512) {
                file.delete()
                null
            } else {
                val bytes = file.readBytes()
                file.delete()
                Pair(bytes, elapsedMs)
            }
        } catch (_: Exception) {
            try { file.delete() } catch (_: Exception) {}
            null
        }
    }

    private fun stopRecordingInternal(deleteFile: Boolean) {
        vadRunnable?.let { handler.removeCallbacks(it) }
        vadRunnable = null
        try {
            recorder?.stop()
        } catch (_: Exception) {
        }
        try {
            recorder?.release()
        } catch (_: Exception) {
        }
        recorder = null
        if (deleteFile) {
            try { currentRecordFile?.delete() } catch (_: Exception) {}
        }
        currentRecordFile = null
    }

    /** Completion callback of the clip currently playing (so stopPlayback can release its waiter). */
    private var pendingPlaybackComplete: (() -> Unit)? = null

    @Synchronized
    fun playAudioBytes(context: Context, bytes: ByteArray, onComplete: () -> Unit) {
        stopPlayback()
        pendingPlaybackComplete = onComplete
        try {
            requestTransientAudioFocus(context)
            val tmpFile = File(context.cacheDir, "ptt_play_${System.currentTimeMillis()}.m4a")
            FileOutputStream(tmpFile).use { it.write(bytes) }

            val mp = MediaPlayer().apply {
                setWakeMode(context.applicationContext, PowerManager.PARTIAL_WAKE_LOCK)
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                setDataSource(tmpFile.absolutePath)
                setOnCompletionListener {
                    try { it.release() } catch (_: Exception) {}
                    try { tmpFile.delete() } catch (_: Exception) {}
                    if (player == it) player = null
                    abandonTransientAudioFocus()
                    finishPendingPlayback()
                }
                setOnErrorListener { mediaPlayer, _, _ ->
                    try { mediaPlayer.release() } catch (_: Exception) {}
                    try { tmpFile.delete() } catch (_: Exception) {}
                    if (player == mediaPlayer) player = null
                    abandonTransientAudioFocus()
                    finishPendingPlayback()
                    true
                }
                prepare()
                start()
            }
            player = mp
        } catch (e: Exception) {
            e.printStackTrace()
            abandonTransientAudioFocus()
            finishPendingPlayback()
        }
    }

    @Synchronized
    private fun finishPendingPlayback() {
        val pending = pendingPlaybackComplete
        pendingPlaybackComplete = null
        pending?.invoke()
    }

    fun playAlertTone(context: Context, urgent: Boolean, speechText: String? = null) {
        val appCtx = context.applicationContext
        appContextRef = appCtx
        Thread {
            try {
                requestTransientAudioFocus(appCtx)
                val tone = ToneGenerator(AudioManager.STREAM_MUSIC, if (urgent) 95 else 82)
                if (urgent) {
                    tone.startTone(ToneGenerator.TONE_CDMA_ALERT_CALL_GUARD, 220)
                    Thread.sleep(270)
                } else {
                    tone.startTone(ToneGenerator.TONE_PROP_BEEP2, 180)
                    Thread.sleep(220)
                }
                tone.release()
            } catch (_: Exception) {
            } finally {
                val cleanSpeech = speechText?.trim()
                if (!cleanSpeech.isNullOrEmpty()) {
                    handler.post { speakAlertText(appCtx, cleanSpeech) }
                } else if (player == null) {
                    abandonTransientAudioFocus()
                }
            }
        }.start()
    }

    private fun speakAlertText(context: Context, text: String) {
        val existing = tts
        if (existing == null) {
            pendingSpeech = text
            ttsReady = false
            tts = TextToSpeech(context.applicationContext) { status ->
                if (status == TextToSpeech.SUCCESS) {
                    val engine = tts ?: return@TextToSpeech
                    val viRes = engine.setLanguage(Locale("vi", "VN"))
                    if (viRes == TextToSpeech.LANG_MISSING_DATA || viRes == TextToSpeech.LANG_NOT_SUPPORTED) {
                        engine.setLanguage(Locale.getDefault())
                    }
                    engine.setSpeechRate(1.02f)
                    engine.setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build()
                    )
                    engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {}
                        override fun onDone(utteranceId: String?) {
                            if (player == null) abandonTransientAudioFocus()
                        }
                        @Deprecated("Deprecated in Java")
                        override fun onError(utteranceId: String?) {
                            if (player == null) abandonTransientAudioFocus()
                        }
                    })
                    ttsReady = true
                    val queued = pendingSpeech
                    pendingSpeech = null
                    if (!queued.isNullOrEmpty()) {
                        requestTransientAudioFocus(context)
                        engine.speak(queued, TextToSpeech.QUEUE_ADD, null, "alert_${System.currentTimeMillis()}")
                    }
                }
            }
            return
        }

        if (!ttsReady) {
            pendingSpeech = text
            return
        }

        requestTransientAudioFocus(context)
        existing.speak(text, TextToSpeech.QUEUE_ADD, null, "alert_${System.currentTimeMillis()}")
    }

    private fun requestTransientAudioFocus(context: Context) {
        try {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
            audioManagerRef = am
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build()
                    )
                    .build()
                focusRequest = req
                am.requestAudioFocus(req)
            } else {
                @Suppress("DEPRECATION")
                am.requestAudioFocus(
                    null,
                    AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK
                )
            }
        } catch (_: Exception) {}
    }

    private fun abandonTransientAudioFocus() {
        try {
            val am = audioManagerRef ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                focusRequest?.let { am.abandonAudioFocusRequest(it) }
                focusRequest = null
            } else {
                @Suppress("DEPRECATION")
                am.abandonAudioFocus(null)
            }
        } catch (_: Exception) {}
    }

    @Synchronized
    fun stopPlayback() {
        try {
            player?.stop()
        } catch (_: Exception) {
        }
        try {
            player?.release()
        } catch (_: Exception) {
        }
        player = null
        abandonTransientAudioFocus()
        // A stopped/replaced clip never fires onCompletion: complete it here so the
        // Dart side awaiting playAudioBytes does not hang forever.
        val pending = pendingPlaybackComplete
        pendingPlaybackComplete = null
        pending?.invoke()
    }
}
