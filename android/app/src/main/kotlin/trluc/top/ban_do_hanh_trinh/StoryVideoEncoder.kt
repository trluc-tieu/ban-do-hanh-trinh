package trluc.top.ban_do_hanh_trinh

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaMuxer
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.sin

object StoryVideoEncoder {

    /**
     * Encodes a sequence of JPEG frame files into an MP4 video file.
     * Optionally synthesizes a gentle, royalty-free acoustic/chill background soundscape.
     */
    fun encodeFramesToMp4(
        frameDir: File,
        frameCount: Int,
        width: Int,
        height: Int,
        fps: Int,
        outputFile: File,
        audioTheme: String? = null,
        onProgress: ((Float) -> Unit)? = null
    ): Boolean {
        if (!frameDir.exists() || frameCount <= 0) return false
        if (outputFile.exists()) outputFile.delete()
        outputFile.parentFile?.mkdirs()

        var muxer: MediaMuxer? = null
        var videoCodec: MediaCodec? = null
        var audioCodec: MediaCodec? = null

        try {
            val mimeType = MediaFormat.MIMETYPE_VIDEO_AVC
            val codecInfo = selectCodec(mimeType) ?: return false
            val colorFormat = selectColorFormat(codecInfo, mimeType) ?: MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar

            val videoFormat = MediaFormat.createVideoFormat(mimeType, width, height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, colorFormat)
                setInteger(MediaFormat.KEY_BIT_RATE, 3_500_000)
                setInteger(MediaFormat.KEY_FRAME_RATE, fps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            }

            videoCodec = MediaCodec.createByCodecName(codecInfo.name)
            videoCodec.configure(videoFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            videoCodec.start()

            muxer = MediaMuxer(outputFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            var videoTrackIndex = -1
            var audioTrackIndex = -1
            var muxerStarted = false

            val videoBufferInfo = MediaCodec.BufferInfo()
            val frameDurationUs = 1_000_000L / fps
            val isSemiPlanar = (colorFormat == MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar)

            // Setup optional audio track if requested
            var hasAudio = (audioTheme != null && audioTheme != "none")
            var audioData: ByteArray? = null
            var audioOffset = 0
            var audioPts = 0L
            val audioChunkSize = 2048
            val audioBufferInfo = MediaCodec.BufferInfo()

            if (hasAudio) {
                try {
                    val totalDurationSec = frameCount.toDouble() / fps
                    audioData = synthesizeChillTrack(totalDurationSec, audioTheme ?: "chill")
                    val aFormat = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, 44100, 2).apply {
                        setInteger(MediaFormat.KEY_BIT_RATE, 128_000)
                        setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                    }
                    audioCodec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
                    audioCodec.configure(aFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                    audioCodec.start()

                    // Queue initial audio chunk to prepare audio output format before muxer starts
                    val aInIdx = audioCodec.dequeueInputBuffer(10_000)
                    if (aInIdx >= 0) {
                        val aInBuf = audioCodec.getInputBuffer(aInIdx)
                        aInBuf?.clear()
                        val bytes = minOf(audioChunkSize, audioData.size)
                        aInBuf?.put(audioData, 0, bytes)
                        audioOffset = bytes
                        audioCodec.queueInputBuffer(aInIdx, 0, bytes, 0L, 0)
                        audioPts = (bytes.toDouble() / (44100 * 4) * 1_000_000L).toLong()
                    }

                    // Poll audio encoder for format
                    for (attempt in 0..15) {
                        val outIdx = audioCodec.dequeueOutputBuffer(audioBufferInfo, 10_000)
                        if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                            audioTrackIndex = muxer.addTrack(audioCodec.outputFormat)
                            break
                        } else if (outIdx >= 0) {
                            audioCodec.releaseOutputBuffer(outIdx, false)
                        }
                    }

                    if (audioTrackIndex < 0) {
                        // Audio format not obtained in time, continue as silent video
                        hasAudio = false
                        try { audioCodec.stop() } catch (_: Exception) {}
                        try { audioCodec.release() } catch (_: Exception) {}
                        audioCodec = null
                    }
                } catch (e: Exception) {
                    hasAudio = false
                    try { audioCodec?.stop() } catch (_: Exception) {}
                    try { audioCodec?.release() } catch (_: Exception) {}
                    audioCodec = null
                }
            }

            // Encode Video Frames
            for (i in 0 until frameCount) {
                val frameFile = File(frameDir, "frame_%04d.jpg".format(i))
                val bitmap = if (frameFile.exists()) {
                    BitmapFactory.decodeFile(frameFile.absolutePath)
                } else null

                val scaledBitmap = if (bitmap != null) {
                    if (bitmap.width != width || bitmap.height != height) {
                        Bitmap.createScaledBitmap(bitmap, width, height, true)
                    } else {
                        bitmap
                    }
                } else {
                    Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                }

                val yuvBytes = bitmapToYuv420(scaledBitmap, width, height, isSemiPlanar)
                if (scaledBitmap != bitmap) scaledBitmap.recycle()
                bitmap?.recycle()

                var inputQueued = false
                while (!inputQueued) {
                    val inputBufferIndex = videoCodec.dequeueInputBuffer(10_000)
                    if (inputBufferIndex >= 0) {
                        val inputBuffer = videoCodec.getInputBuffer(inputBufferIndex)
                        inputBuffer?.clear()
                        inputBuffer?.put(yuvBytes)

                        val pts = i * frameDurationUs
                        val flags = if (i == frameCount - 1) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0
                        videoCodec.queueInputBuffer(inputBufferIndex, 0, yuvBytes.size, pts, flags)
                        inputQueued = true
                    }

                    // Drain video output
                    drainVideoOutput(videoCodec, videoBufferInfo, muxer, videoTrackIndex, muxerStarted) { index, started ->
                        videoTrackIndex = index
                        muxerStarted = started
                    }
                }

                // If muxer has started and audio is active, queue audio chunks progressively
                if (muxerStarted && hasAudio && audioCodec != null && audioData != null && audioOffset < audioData.size) {
                    pumpAudio(audioCodec, audioData, audioBufferInfo, muxer, audioTrackIndex, audioOffset, audioPts, audioChunkSize) { newOffset, newPts ->
                        audioOffset = newOffset
                        audioPts = newPts
                    }
                }

                onProgress?.invoke(i.toFloat() / frameCount.toFloat() * 0.85f)
            }

            // Drain remaining video
            drainVideoOutput(videoCodec, videoBufferInfo, muxer, videoTrackIndex, muxerStarted, isEndOfStream = true) { index, started ->
                videoTrackIndex = index
                muxerStarted = started
            }

            // Drain remaining audio if any
            if (muxerStarted && hasAudio && audioCodec != null && audioData != null) {
                drainRemainingAudio(audioCodec, audioData, audioBufferInfo, muxer, audioTrackIndex, audioOffset, audioPts, audioChunkSize)
            }

            onProgress?.invoke(1.0f)
            return true
        } catch (e: Exception) {
            e.printStackTrace()
            return false
        } finally {
            try { videoCodec?.stop() } catch (_: Exception) {}
            try { videoCodec?.release() } catch (_: Exception) {}
            try { audioCodec?.stop() } catch (_: Exception) {}
            try { audioCodec?.release() } catch (_: Exception) {}
            try { muxer?.stop() } catch (_: Exception) {}
            try { muxer?.release() } catch (_: Exception) {}
        }
    }

    private fun drainVideoOutput(
        codec: MediaCodec,
        bufferInfo: MediaCodec.BufferInfo,
        muxer: MediaMuxer,
        trackIndex: Int,
        muxerStarted: Boolean,
        isEndOfStream: Boolean = false,
        onStateChanged: (Int, Boolean) -> Unit
    ) {
        var currentTrackIndex = trackIndex
        var isStarted = muxerStarted

        while (true) {
            val outIndex = codec.dequeueOutputBuffer(bufferInfo, 10_000)
            if (outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                val newFormat = codec.outputFormat
                currentTrackIndex = muxer.addTrack(newFormat)
                if (!isStarted) {
                    muxer.start()
                    isStarted = true
                }
                onStateChanged(currentTrackIndex, isStarted)
            } else if (outIndex >= 0) {
                val outBuffer = codec.getOutputBuffer(outIndex)
                if (outBuffer != null && isStarted && currentTrackIndex >= 0 && (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                    if (bufferInfo.size != 0) {
                        outBuffer.position(bufferInfo.offset)
                        outBuffer.limit(bufferInfo.offset + bufferInfo.size)
                        muxer.writeSampleData(currentTrackIndex, outBuffer, bufferInfo)
                    }
                }
                codec.releaseOutputBuffer(outIndex, false)
                if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) break
            } else {
                if (!isEndOfStream) break
                break
            }
        }
    }

    private fun pumpAudio(
        audioCodec: MediaCodec,
        audioData: ByteArray,
        bufferInfo: MediaCodec.BufferInfo,
        muxer: MediaMuxer,
        audioTrackIndex: Int,
        offset: Int,
        pts: Long,
        chunkSize: Int,
        onUpdate: (Int, Long) -> Unit
    ) {
        var curOffset = offset
        var curPts = pts

        val inputIndex = audioCodec.dequeueInputBuffer(0)
        if (inputIndex >= 0 && curOffset < audioData.size) {
            val inputBuffer = audioCodec.getInputBuffer(inputIndex)
            inputBuffer?.clear()
            val bytesToCopy = minOf(chunkSize, audioData.size - curOffset)
            inputBuffer?.put(audioData, curOffset, bytesToCopy)
            curOffset += bytesToCopy
            val flags = if (curOffset >= audioData.size) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0
            audioCodec.queueInputBuffer(inputIndex, 0, bytesToCopy, curPts, flags)
            curPts += (bytesToCopy.toDouble() / (44100 * 4) * 1_000_000L).toLong()
            onUpdate(curOffset, curPts)
        }

        while (true) {
            val outIndex = audioCodec.dequeueOutputBuffer(bufferInfo, 0)
            if (outIndex >= 0) {
                val outBuffer = audioCodec.getOutputBuffer(outIndex)
                if (outBuffer != null && audioTrackIndex >= 0 && (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                    if (bufferInfo.size > 0) {
                        outBuffer.position(bufferInfo.offset)
                        outBuffer.limit(bufferInfo.offset + bufferInfo.size)
                        muxer.writeSampleData(audioTrackIndex, outBuffer, bufferInfo)
                    }
                }
                audioCodec.releaseOutputBuffer(outIndex, false)
                if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) break
            } else {
                break
            }
        }
    }

    private fun drainRemainingAudio(
        audioCodec: MediaCodec,
        audioData: ByteArray,
        bufferInfo: MediaCodec.BufferInfo,
        muxer: MediaMuxer,
        audioTrackIndex: Int,
        initialOffset: Int,
        initialPts: Long,
        chunkSize: Int
    ) {
        var curOffset = initialOffset
        var curPts = initialPts

        while (curOffset < audioData.size) {
            val inputIndex = audioCodec.dequeueInputBuffer(10_000)
            if (inputIndex >= 0) {
                val inputBuffer = audioCodec.getInputBuffer(inputIndex)
                inputBuffer?.clear()
                val bytesToCopy = minOf(chunkSize, audioData.size - curOffset)
                inputBuffer?.put(audioData, curOffset, bytesToCopy)
                curOffset += bytesToCopy
                val flags = if (curOffset >= audioData.size) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0
                audioCodec.queueInputBuffer(inputIndex, 0, bytesToCopy, curPts, flags)
                curPts += (bytesToCopy.toDouble() / (44100 * 4) * 1_000_000L).toLong()
            }

            while (true) {
                val outIndex = audioCodec.dequeueOutputBuffer(bufferInfo, 10_000)
                if (outIndex >= 0) {
                    val outBuffer = audioCodec.getOutputBuffer(outIndex)
                    if (outBuffer != null && audioTrackIndex >= 0 && (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                        if (bufferInfo.size > 0) {
                            outBuffer.position(bufferInfo.offset)
                            outBuffer.limit(bufferInfo.offset + bufferInfo.size)
                            muxer.writeSampleData(audioTrackIndex, outBuffer, bufferInfo)
                        }
                    }
                    audioCodec.releaseOutputBuffer(outIndex, false)
                    if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) break
                } else {
                    break
                }
            }
        }
    }

    /**
     * Synthesizes smooth, royalty-free acoustic ambient travel soundscape (16-bit PCM, Stereo, 44.1kHz).
     */
    private fun synthesizeChillTrack(durationSec: Double, theme: String): ByteArray {
        val sampleRate = 44100
        val totalSamples = (sampleRate * durationSec).toInt()
        val byteBuffer = ByteBuffer.allocate(totalSamples * 4).order(ByteOrder.LITTLE_ENDIAN)

        // Musical frequencies (C Major / G / Am / F gentle progression)
        val chordFrequencies = if (theme == "upbeat") {
            arrayOf(
                doubleArrayOf(261.63, 329.63, 392.00, 523.25), // C
                doubleArrayOf(293.66, 369.99, 440.00, 587.33), // D
                doubleArrayOf(329.63, 392.00, 493.88, 659.25), // Em
                doubleArrayOf(349.23, 440.00, 523.25, 698.46)  // F
            )
        } else {
            // Chill Acoustic Ambient
            arrayOf(
                doubleArrayOf(261.63, 329.63, 392.00), // C major
                doubleArrayOf(196.00, 246.94, 293.66), // G major
                doubleArrayOf(220.00, 261.63, 329.63), // A minor
                doubleArrayOf(174.61, 220.00, 261.63)  // F major
            )
        }

        val chordDuration = 3.2 // seconds per chord
        for (i in 0 until totalSamples) {
            val t = i.toDouble() / sampleRate
            val chordIdx = ((t / chordDuration).toInt()) % chordFrequencies.size
            val notes = chordFrequencies[chordIdx]
            val chordTime = t % chordDuration
            val envelope = sin(Math.PI * (chordTime / chordDuration)).coerceIn(0.0, 1.0)

            var sample = 0.0
            for ((nIdx, freq) in notes.withIndex()) {
                val amp = 0.25 / (nIdx + 1)
                sample += sin(2.0 * Math.PI * freq * t) * amp
            }

            // Overall gentle volume envelope
            val masterVol = (0.28 * envelope).coerceIn(0.0, 0.4)
            val pcmVal = (sample * masterVol * 32767.0).toInt().coerceIn(-32768, 32767).toShort()

            byteBuffer.putShort(pcmVal) // Left
            byteBuffer.putShort(pcmVal) // Right
        }

        return byteBuffer.array()
    }

    /**
     * Converts a Bitmap to YUV420 format (NV12 SemiPlanar or I420 Planar).
     */
    private fun bitmapToYuv420(bitmap: Bitmap, width: Int, height: Int, isSemiPlanar: Boolean): ByteArray {
        val ySize = width * height
        val uvSize = width * height / 2
        val yuv = ByteArray(ySize + uvSize)

        val argb = IntArray(width * height)
        bitmap.getPixels(argb, 0, width, 0, 0, width, height)

        var yIndex = 0
        var uIndex = ySize
        var vIndex = ySize + ySize / 4

        for (j in 0 until height) {
            for (i in 0 until width) {
                val c = argb[j * width + i]
                val r = (c shr 16) and 0xff
                val g = (c shr 8) and 0xff
                val b = c and 0xff

                val y = ((66 * r + 129 * g + 25 * b + 128) shr 8) + 16
                yuv[yIndex++] = y.coerceIn(0, 255).toByte()

                if (j % 2 == 0 && i % 2 == 0) {
                    val u = ((-38 * r - 74 * g + 112 * b + 128) shr 8) + 128
                    val v = ((112 * r - 94 * g - 18 * b + 128) shr 8) + 128

                    if (isSemiPlanar) {
                        yuv[uIndex++] = u.coerceIn(0, 255).toByte()
                        yuv[uIndex++] = v.coerceIn(0, 255).toByte()
                    } else {
                        yuv[uIndex++] = u.coerceIn(0, 255).toByte()
                        yuv[vIndex++] = v.coerceIn(0, 255).toByte()
                    }
                }
            }
        }
        return yuv
    }

    private fun selectCodec(mimeType: String): MediaCodecInfo? {
        val count = MediaCodecList.getCodecCount()
        for (i in 0 until count) {
            val info = MediaCodecList.getCodecInfoAt(i)
            if (!info.isEncoder) continue
            val types = info.supportedTypes
            for (type in types) {
                if (type.equals(mimeType, ignoreCase = true)) {
                    return info
                }
            }
        }
        return null
    }

    private fun selectColorFormat(codecInfo: MediaCodecInfo, mimeType: String): Int? {
        val caps = codecInfo.getCapabilitiesForType(mimeType)
        for (format in caps.colorFormats) {
            if (format == MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar) {
                return format
            }
        }
        for (format in caps.colorFormats) {
            if (format == MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Planar) {
                return format
            }
        }
        return null
    }

    /**
     * Saves a video or image file directly into the Android MediaStore (Gallery/Photos).
     */
    fun saveMediaToGallery(context: Context, file: File, isVideo: Boolean, title: String): String? {
        try {
            val resolver = context.contentResolver
            val contentUri = if (isVideo) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            val mimeType = if (isVideo) "video/mp4" else "image/png"
            val relativePath = if (isVideo) "${Environment.DIRECTORY_MOVIES}/BanDoHanhTrinh" else "${Environment.DIRECTORY_PICTURES}/BanDoHanhTrinh"

            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(MediaStore.MediaColumns.TITLE, title)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
            }

            val uri = resolver.insert(contentUri, values) ?: return null

            resolver.openOutputStream(uri)?.use { out ->
                FileInputStream(file).use { input ->
                    input.copyTo(out)
                }
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
            }

            MediaScannerConnection.scanFile(context, arrayOf(file.absolutePath), arrayOf(mimeType), null)
            return uri.toString()
        } catch (e: Exception) {
            e.printStackTrace()
            return null
        }
    }
}
