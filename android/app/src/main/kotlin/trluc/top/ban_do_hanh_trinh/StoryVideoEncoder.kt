package trluc.top.ban_do_hanh_trinh

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.Image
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
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.sin

object StoryVideoEncoder {

    /** Timeout (µs) for each dequeue call while draining at end-of-stream. */
    private const val EOS_DEQUEUE_TIMEOUT_US = 10_000L

    /** Max consecutive INFO_TRY_AGAIN_LATER while waiting for END_OF_STREAM (~3 s). */
    private const val EOS_MAX_RETRIES = 300

    /** Mutable state shared between the frame loop and the drain helpers. */
    private class MuxState {
        var videoTrackIndex = -1
        var audioTrackIndex = -1
        var muxerStarted = false
        var videoSamplesWritten = 0
        var videoEosReached = false
        var audioEosReached = false
    }

    /** Pre-allocated working buffers reused across frames (avoids per-frame GC churn). */
    private class FrameBuffers(val width: Int, val height: Int) {
        val argb = IntArray(width * height)
        val y = ByteArray(width * height)
        val u = ByteArray((width / 2) * (height / 2))
        val v = ByteArray((width / 2) * (height / 2))
    }

    /**
     * Encodes a sequence of JPEG frame files into an MP4 video file.
     * Optionally synthesizes a gentle, royalty-free acoustic/chill background soundscape.
     *
     * Returns true only when the muxer actually started and at least one video
     * sample was written. Never throws (including OutOfMemoryError).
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
        if (!frameDir.exists() || frameCount <= 0 || fps <= 0) return false
        // H.264 encoders require even dimensions (4:2:0 chroma subsampling).
        val w = (width and 1.inv()).coerceAtLeast(2)
        val h = (height and 1.inv()).coerceAtLeast(2)

        var muxer: MediaMuxer? = null
        var videoCodec: MediaCodec? = null
        var audioCodec: MediaCodec? = null
        val state = MuxState()
        var success = false

        try {
            if (outputFile.exists()) outputFile.delete()
            outputFile.parentFile?.mkdirs()

            val mimeType = MediaFormat.MIMETYPE_VIDEO_AVC
            videoCodec = createConfiguredVideoEncoder(mimeType, w, h, fps) ?: return false
            videoCodec.start()

            muxer = MediaMuxer(outputFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)

            val videoBufferInfo = MediaCodec.BufferInfo()
            val frameDurationUs = 1_000_000L / fps
            val buffers = FrameBuffers(w, h)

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
                    val pcm = synthesizeChillTrack(totalDurationSec, audioTheme ?: "chill")
                    audioData = pcm
                    val aFormat = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, 44100, 2).apply {
                        setInteger(MediaFormat.KEY_BIT_RATE, 128_000)
                        setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                    }
                    val ac = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
                    audioCodec = ac
                    ac.configure(aFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                    ac.start()

                    // Queue initial audio chunk to prepare audio output format before muxer starts
                    val aInIdx = ac.dequeueInputBuffer(10_000)
                    if (aInIdx >= 0) {
                        val aInBuf = ac.getInputBuffer(aInIdx)
                        aInBuf?.clear()
                        val bytes = minOf(audioChunkSize, pcm.size, aInBuf?.capacity() ?: audioChunkSize)
                        aInBuf?.put(pcm, 0, bytes)
                        audioOffset = bytes
                        // Invariant: audioOffset >= size  <=>  EOS has been queued.
                        val flags = if (audioOffset >= pcm.size) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0
                        ac.queueInputBuffer(aInIdx, 0, bytes, 0L, flags)
                        audioPts = (bytes.toDouble() / (44100 * 4) * 1_000_000L).toLong()
                    }

                    // Poll audio encoder for format
                    for (attempt in 0..15) {
                        val outIdx = ac.dequeueOutputBuffer(audioBufferInfo, 10_000)
                        if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                            state.audioTrackIndex = muxer.addTrack(ac.outputFormat)
                            break
                        } else if (outIdx >= 0) {
                            ac.releaseOutputBuffer(outIdx, false)
                        }
                    }

                    if (state.audioTrackIndex < 0) {
                        // Audio format not obtained in time, continue as silent video
                        hasAudio = false
                        try { ac.stop() } catch (_: Throwable) {}
                        try { ac.release() } catch (_: Throwable) {}
                        audioCodec = null
                    }
                } catch (e: Exception) {
                    hasAudio = false
                    try { audioCodec?.stop() } catch (_: Throwable) {}
                    try { audioCodec?.release() } catch (_: Throwable) {}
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
                    if (bitmap.width != w || bitmap.height != h) {
                        Bitmap.createScaledBitmap(bitmap, w, h, true)
                    } else {
                        bitmap
                    }
                } else {
                    Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                }

                bitmapToYuvPlanes(scaledBitmap, buffers)
                if (scaledBitmap !== bitmap) scaledBitmap.recycle()
                bitmap?.recycle()

                val pts = i * frameDurationUs
                val isLast = (i == frameCount - 1)
                var inputQueued = false
                var inputRetries = 0
                while (!inputQueued) {
                    val inputBufferIndex = videoCodec.dequeueInputBuffer(10_000)
                    if (inputBufferIndex >= 0) {
                        val flags = if (isLast) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0
                        val size = fillVideoInput(videoCodec, inputBufferIndex, buffers)
                        videoCodec.queueInputBuffer(inputBufferIndex, 0, size, pts, flags)
                        inputQueued = true
                    } else if (++inputRetries > 1_000) {
                        // Encoder stalled for ~10 s without freeing an input buffer.
                        throw IllegalStateException("Video encoder input stalled")
                    }

                    // Drain video output
                    drainVideoOutput(videoCodec, videoBufferInfo, muxer, state, isEndOfStream = false)
                }

                // If muxer has started and audio is active, queue audio chunks progressively
                val ac = audioCodec
                val pcm = audioData
                if (state.muxerStarted && hasAudio && ac != null && pcm != null && audioOffset < pcm.size) {
                    pumpAudio(ac, pcm, audioBufferInfo, muxer, state, audioOffset, audioPts, audioChunkSize) { newOffset, newPts ->
                        audioOffset = newOffset
                        audioPts = newPts
                    }
                }

                onProgress?.invoke(i.toFloat() / frameCount.toFloat() * 0.85f)
            }

            // Drain remaining video until END_OF_STREAM (keeps the recap ending intact)
            drainVideoOutput(videoCodec, videoBufferInfo, muxer, state, isEndOfStream = true)

            // Drain remaining audio if any
            val ac = audioCodec
            val pcm = audioData
            if (state.muxerStarted && hasAudio && ac != null && pcm != null) {
                drainRemainingAudio(ac, pcm, audioBufferInfo, muxer, state, audioOffset, audioPts, audioChunkSize)
            }

            success = state.muxerStarted && state.videoSamplesWritten > 0
            if (success) onProgress?.invoke(1.0f)
        } catch (t: Throwable) {
            // Includes OutOfMemoryError: report failure instead of crashing the process.
            t.printStackTrace()
            success = false
        } finally {
            try { videoCodec?.stop() } catch (_: Throwable) {}
            try { videoCodec?.release() } catch (_: Throwable) {}
            try { audioCodec?.stop() } catch (_: Throwable) {}
            try { audioCodec?.release() } catch (_: Throwable) {}
            if (state.muxerStarted) {
                try { muxer?.stop() } catch (t: Throwable) {
                    // stop() fails when the container could not be finalized -> file unusable.
                    t.printStackTrace()
                    success = false
                }
            }
            try { muxer?.release() } catch (_: Throwable) {}
            if (!success) {
                try { if (outputFile.exists()) outputFile.delete() } catch (_: Throwable) {}
            }
        }
        return success
    }

    /**
     * Picks an AVC encoder that actually supports [width]x[height] with flexible YUV input,
     * configures it, and returns it (not started). Tries several candidates so that a
     * codec rejecting the configuration does not abort the export.
     */
    private fun createConfiguredVideoEncoder(mimeType: String, width: Int, height: Int, fps: Int): MediaCodec? {
        val format = MediaFormat.createVideoFormat(mimeType, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
            setInteger(MediaFormat.KEY_BIT_RATE, 3_500_000)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }

        val candidates = LinkedHashSet<String>()
        try {
            val codecList = MediaCodecList(MediaCodecList.REGULAR_CODECS)
            codecList.findEncoderForFormat(format)?.let { candidates.add(it) }
            // Additional encoders that claim support for this size + flexible YUV input.
            for (info in codecList.codecInfos) {
                if (!info.isEncoder) continue
                if (info.supportedTypes.none { it.equals(mimeType, ignoreCase = true) }) continue
                try {
                    val caps = info.getCapabilitiesForType(mimeType)
                    val sizeOk = caps.videoCapabilities?.isSizeSupported(width, height) ?: false
                    val flexOk = caps.colorFormats.contains(
                        MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible
                    )
                    if (sizeOk && flexOk) candidates.add(info.name)
                } catch (_: Exception) {}
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }

        for (name in candidates) {
            var codec: MediaCodec? = null
            try {
                codec = MediaCodec.createByCodecName(name)
                codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                return codec
            } catch (e: Exception) {
                e.printStackTrace()
                try { codec?.release() } catch (_: Throwable) {}
            }
        }

        // Last resort: let the framework pick the default AVC encoder.
        var fallback: MediaCodec? = null
        return try {
            fallback = MediaCodec.createEncoderByType(mimeType)
            fallback.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            fallback
        } catch (e: Exception) {
            e.printStackTrace()
            try { fallback?.release() } catch (_: Throwable) {}
            null
        }
    }

    /**
     * Writes the current frame into the codec input slot [index], honouring each plane's
     * rowStride / pixelStride via [MediaCodec.getInputImage]. Returns the byte size to queue.
     */
    private fun fillVideoInput(codec: MediaCodec, index: Int, buffers: FrameBuffers): Int {
        val w = buffers.width
        val h = buffers.height
        val nominalSize = w * h * 3 / 2
        // Read the capacity first: getInputImage() invalidates the ByteBuffer for this index.
        val capacity = try { codec.getInputBuffer(index)?.capacity() ?: 0 } catch (_: Exception) { 0 }

        val image: Image? = try { codec.getInputImage(index) } catch (_: Exception) { null }
        if (image != null) {
            val planes = image.planes
            if (planes.size >= 3) {
                val crop = image.cropRect
                val left = crop?.left ?: 0
                val top = crop?.top ?: 0
                writePlane(planes[0], buffers.y, w, h, left, top)
                writePlane(planes[1], buffers.u, w / 2, h / 2, left / 2, top / 2)
                writePlane(planes[2], buffers.v, w / 2, h / 2, left / 2, top / 2)
                return if (capacity > 0) capacity else nominalSize
            }
        }

        // Fallback (should be rare): raw ByteBuffer, NV12 layout using the codec's reported stride.
        val buf = codec.getInputBuffer(index) ?: return 0
        buf.clear()
        val inFmt = try { codec.inputFormat } catch (_: Exception) { null }
        val stride = inFmt?.takeIf { it.containsKey(MediaFormat.KEY_STRIDE) }
            ?.getInteger(MediaFormat.KEY_STRIDE)?.takeIf { it >= w } ?: w
        val sliceHeight = inFmt?.takeIf { it.containsKey(MediaFormat.KEY_SLICE_HEIGHT) }
            ?.getInteger(MediaFormat.KEY_SLICE_HEIGHT)?.takeIf { it >= h } ?: h
        val cw = w / 2
        val ch = h / 2
        val needed = stride * sliceHeight + stride * ch
        if (needed > buf.capacity()) {
            // Cannot fit with padding: write tightly packed NV12 instead.
            buf.put(buffers.y)
            for (k in 0 until cw * ch) {
                buf.put(buffers.u[k])
                buf.put(buffers.v[k])
            }
            return buf.position()
        }
        for (row in 0 until h) {
            buf.position(row * stride)
            buf.put(buffers.y, row * w, w)
        }
        val uvBase = stride * sliceHeight
        for (row in 0 until ch) {
            var pos = uvBase + row * stride
            val src = row * cw
            for (col in 0 until cw) {
                buf.put(pos, buffers.u[src + col])
                buf.put(pos + 1, buffers.v[src + col])
                pos += 2
            }
        }
        return needed
    }

    private fun writePlane(plane: Image.Plane, src: ByteArray, w: Int, h: Int, left: Int, top: Int) {
        val buf: ByteBuffer = plane.buffer
        val rowStride = plane.rowStride
        val pixelStride = plane.pixelStride
        val base = top * rowStride + left * pixelStride
        val limit = buf.limit()
        if (pixelStride == 1) {
            for (row in 0 until h) {
                val pos = base + row * rowStride
                if (pos + w > limit) break
                buf.position(pos)
                buf.put(src, row * w, w)
            }
        } else {
            for (row in 0 until h) {
                var pos = base + row * rowStride
                val srcRow = row * w
                for (col in 0 until w) {
                    if (pos >= limit) break
                    buf.put(pos, src[srcRow + col])
                    pos += pixelStride
                }
            }
        }
    }

    private fun drainVideoOutput(
        codec: MediaCodec,
        bufferInfo: MediaCodec.BufferInfo,
        muxer: MediaMuxer,
        state: MuxState,
        isEndOfStream: Boolean
    ) {
        if (state.videoEosReached) return
        var retries = 0
        while (true) {
            val outIndex = codec.dequeueOutputBuffer(bufferInfo, if (isEndOfStream) EOS_DEQUEUE_TIMEOUT_US else 10_000L)
            if (outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                if (state.videoTrackIndex < 0) {
                    state.videoTrackIndex = muxer.addTrack(codec.outputFormat)
                }
                if (!state.muxerStarted) {
                    muxer.start()
                    state.muxerStarted = true
                }
            } else if (outIndex >= 0) {
                retries = 0
                val outBuffer = codec.getOutputBuffer(outIndex)
                if (outBuffer != null && state.muxerStarted && state.videoTrackIndex >= 0 &&
                    (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0 && bufferInfo.size > 0
                ) {
                    outBuffer.position(bufferInfo.offset)
                    outBuffer.limit(bufferInfo.offset + bufferInfo.size)
                    muxer.writeSampleData(state.videoTrackIndex, outBuffer, bufferInfo)
                    state.videoSamplesWritten++
                }
                codec.releaseOutputBuffer(outIndex, false)
                if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                    state.videoEosReached = true
                    break
                }
            } else if (outIndex == MediaCodec.INFO_TRY_AGAIN_LATER) {
                // While frames are still being fed, return to queue more input.
                // At end-of-stream keep polling until the encoder flushes its tail.
                if (!isEndOfStream || ++retries > EOS_MAX_RETRIES) break
            }
            // INFO_OUTPUT_BUFFERS_CHANGED (deprecated) -> just loop again.
        }
    }

    private fun writeAudioOutput(
        audioCodec: MediaCodec,
        outIndex: Int,
        bufferInfo: MediaCodec.BufferInfo,
        muxer: MediaMuxer,
        state: MuxState
    ) {
        val outBuffer = audioCodec.getOutputBuffer(outIndex)
        if (outBuffer != null && state.audioTrackIndex >= 0 &&
            (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0 && bufferInfo.size > 0
        ) {
            outBuffer.position(bufferInfo.offset)
            outBuffer.limit(bufferInfo.offset + bufferInfo.size)
            muxer.writeSampleData(state.audioTrackIndex, outBuffer, bufferInfo)
        }
        audioCodec.releaseOutputBuffer(outIndex, false)
        if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
            state.audioEosReached = true
        }
    }

    private fun queueAudioChunk(
        audioCodec: MediaCodec,
        inputIndex: Int,
        audioData: ByteArray,
        offset: Int,
        pts: Long,
        chunkSize: Int
    ): Pair<Int, Long> {
        val inputBuffer = audioCodec.getInputBuffer(inputIndex)
        inputBuffer?.clear()
        val bytesToCopy = minOf(chunkSize, audioData.size - offset, inputBuffer?.capacity() ?: chunkSize)
        inputBuffer?.put(audioData, offset, bytesToCopy)
        val newOffset = offset + bytesToCopy
        val flags = if (newOffset >= audioData.size) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0
        audioCodec.queueInputBuffer(inputIndex, 0, bytesToCopy, pts, flags)
        val newPts = pts + (bytesToCopy.toDouble() / (44100 * 4) * 1_000_000L).toLong()
        return Pair(newOffset, newPts)
    }

    private fun pumpAudio(
        audioCodec: MediaCodec,
        audioData: ByteArray,
        bufferInfo: MediaCodec.BufferInfo,
        muxer: MediaMuxer,
        state: MuxState,
        offset: Int,
        pts: Long,
        chunkSize: Int,
        onUpdate: (Int, Long) -> Unit
    ) {
        val inputIndex = audioCodec.dequeueInputBuffer(0)
        if (inputIndex >= 0 && offset < audioData.size) {
            val (newOffset, newPts) = queueAudioChunk(audioCodec, inputIndex, audioData, offset, pts, chunkSize)
            onUpdate(newOffset, newPts)
        }

        while (!state.audioEosReached) {
            val outIndex = audioCodec.dequeueOutputBuffer(bufferInfo, 0)
            if (outIndex >= 0) {
                writeAudioOutput(audioCodec, outIndex, bufferInfo, muxer, state)
            } else if (outIndex == MediaCodec.INFO_TRY_AGAIN_LATER) {
                break
            }
        }
    }

    private fun drainRemainingAudio(
        audioCodec: MediaCodec,
        audioData: ByteArray,
        bufferInfo: MediaCodec.BufferInfo,
        muxer: MediaMuxer,
        state: MuxState,
        initialOffset: Int,
        initialPts: Long,
        chunkSize: Int
    ) {
        var curOffset = initialOffset
        var curPts = initialPts

        // Feed the remaining PCM (the last chunk carries END_OF_STREAM).
        var inputRetries = 0
        while (curOffset < audioData.size && !state.audioEosReached) {
            val inputIndex = audioCodec.dequeueInputBuffer(10_000)
            if (inputIndex >= 0) {
                inputRetries = 0
                val (newOffset, newPts) = queueAudioChunk(audioCodec, inputIndex, audioData, curOffset, curPts, chunkSize)
                curOffset = newOffset
                curPts = newPts
            } else if (++inputRetries > EOS_MAX_RETRIES) {
                break
            }

            while (!state.audioEosReached) {
                val outIndex = audioCodec.dequeueOutputBuffer(bufferInfo, 0)
                if (outIndex >= 0) {
                    writeAudioOutput(audioCodec, outIndex, bufferInfo, muxer, state)
                } else if (outIndex == MediaCodec.INFO_TRY_AGAIN_LATER) {
                    break
                }
            }
        }

        // All input queued: keep draining until the encoder emits END_OF_STREAM.
        var retries = 0
        while (!state.audioEosReached && retries <= EOS_MAX_RETRIES) {
            val outIndex = audioCodec.dequeueOutputBuffer(bufferInfo, EOS_DEQUEUE_TIMEOUT_US)
            if (outIndex >= 0) {
                retries = 0
                writeAudioOutput(audioCodec, outIndex, bufferInfo, muxer, state)
            } else if (outIndex == MediaCodec.INFO_TRY_AGAIN_LATER) {
                retries++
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
     * Converts a Bitmap (already sized to buffers.width x buffers.height) into separate
     * Y / U / V planes (BT.601 limited range, 2x2-averaged chroma).
     */
    private fun bitmapToYuvPlanes(bitmap: Bitmap, buffers: FrameBuffers) {
        val width = buffers.width
        val height = buffers.height
        val argb = buffers.argb
        val yPlane = buffers.y
        val uPlane = buffers.u
        val vPlane = buffers.v
        bitmap.getPixels(argb, 0, width, 0, 0, width, height)

        for (j in 0 until height) {
            val rowOff = j * width
            for (i in 0 until width) {
                val c = argb[rowOff + i]
                val r = (c shr 16) and 0xff
                val g = (c shr 8) and 0xff
                val b = c and 0xff
                val y = ((66 * r + 129 * g + 25 * b + 128) shr 8) + 16
                yPlane[rowOff + i] = y.coerceIn(0, 255).toByte()
            }
        }

        val cw = width / 2
        val ch = height / 2
        for (cj in 0 until ch) {
            val row0 = (cj * 2) * width
            val row1 = row0 + width
            for (ci in 0 until cw) {
                val x = ci * 2
                val c00 = argb[row0 + x]
                val c01 = argb[row0 + x + 1]
                val c10 = argb[row1 + x]
                val c11 = argb[row1 + x + 1]
                val r = (((c00 shr 16) and 0xff) + ((c01 shr 16) and 0xff) +
                        ((c10 shr 16) and 0xff) + ((c11 shr 16) and 0xff)) shr 2
                val g = (((c00 shr 8) and 0xff) + ((c01 shr 8) and 0xff) +
                        ((c10 shr 8) and 0xff) + ((c11 shr 8) and 0xff)) shr 2
                val b = ((c00 and 0xff) + (c01 and 0xff) + (c10 and 0xff) + (c11 and 0xff)) shr 2
                val u = ((-38 * r - 74 * g + 112 * b + 128) shr 8) + 128
                val v = ((112 * r - 94 * g - 18 * b + 128) shr 8) + 128
                val idx = cj * cw + ci
                uPlane[idx] = u.coerceIn(0, 255).toByte()
                vPlane[idx] = v.coerceIn(0, 255).toByte()
            }
        }
    }

    /**
     * Saves a video or image file directly into the Android MediaStore (Gallery/Photos).
     * Never throws (including OutOfMemoryError); returns null on failure.
     */
    fun saveMediaToGallery(context: Context, file: File, isVideo: Boolean, title: String): String? {
        var insertedUri: Uri? = null
        try {
            if (!file.exists() || file.length() == 0L) return null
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
            insertedUri = uri

            val out = resolver.openOutputStream(uri) ?: throw IllegalStateException("Cannot open output stream")
            out.use { o ->
                FileInputStream(file).use { input ->
                    input.copyTo(o)
                }
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
            }

            MediaScannerConnection.scanFile(context, arrayOf(file.absolutePath), arrayOf(mimeType), null)
            insertedUri = null // success: keep the entry
            return uri.toString()
        } catch (t: Throwable) {
            t.printStackTrace()
            return null
        } finally {
            // Remove a half-written / pending gallery entry on failure.
            insertedUri?.let { u ->
                try { context.contentResolver.delete(u, null, null) } catch (_: Throwable) {}
            }
        }
    }
}
