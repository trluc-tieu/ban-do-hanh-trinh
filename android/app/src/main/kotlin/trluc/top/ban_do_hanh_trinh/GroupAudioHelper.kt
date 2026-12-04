package trluc.top.ban_do_hanh_trinh

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.io.File
import java.io.FileOutputStream

object GroupAudioHelper {
    private var recorder: MediaRecorder? = null
    private var currentRecordFile: File? = null
    private var recordStartMs: Long = 0L
    private var lastVoiceMs: Long = 0L
    private var hasHeardSpeech: Boolean = false
    private var player: MediaPlayer? = null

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

    @Synchronized
    fun playAudioBytes(context: Context, bytes: ByteArray, onComplete: () -> Unit) {
        stopPlayback()
        try {
            val tmpFile = File(context.cacheDir, "ptt_play_${System.currentTimeMillis()}.m4a")
            FileOutputStream(tmpFile).use { it.write(bytes) }

            val mp = MediaPlayer().apply {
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
                    onComplete()
                }
                setOnErrorListener { mediaPlayer, _, _ ->
                    try { mediaPlayer.release() } catch (_: Exception) {}
                    try { tmpFile.delete() } catch (_: Exception) {}
                    if (player == mediaPlayer) player = null
                    onComplete()
                    true
                }
                prepare()
                start()
            }
            player = mp
        } catch (e: Exception) {
            e.printStackTrace()
            onComplete()
        }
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
    }
}
