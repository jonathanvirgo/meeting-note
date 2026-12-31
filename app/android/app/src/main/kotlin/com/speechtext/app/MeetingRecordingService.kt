package com.speechtext.app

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
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AutomaticGainControl
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.sqrt

/**
 * Foreground Service recording 16 kHz mono PCM16 WAV into 60-second chunks so long
 * in-person meetings keep recording reliably even when the screen is turned off.
 *
 * Automatically falls back to 48 kHz / 44.1 kHz hardware capture + linear resampling to 16 kHz
 * if the device's audio HAL rejects 16 kHz directly.
 */
class MeetingRecordingService : Service() {

    companion object {
        private const val TAG = "MeetingRecordingService"
        const val ACTION_START = "com.speechtext.app.ACTION_START"
        const val ACTION_PAUSE = "com.speechtext.app.ACTION_PAUSE"
        const val ACTION_RESUME = "com.speechtext.app.ACTION_RESUME"
        const val ACTION_STOP = "com.speechtext.app.ACTION_STOP"
        const val EXTRA_OUTPUT_DIR = "output_dir"
        const val EXTRA_MIC_PROFILE = "mic_profile"

        private const val CHANNEL_ID = "meeting_recording_channel"
        private const val NOTIFICATION_ID = 4101
        private const val TARGET_SAMPLE_RATE = 16000
        private const val CHUNK_SECONDS = 60
        private const val BYTES_PER_SECOND = TARGET_SAMPLE_RATE * 2 // 16-bit mono

        @Volatile
        private var activeInstance: MeetingRecordingService? = null

        @Volatile
        var isRunning: Boolean = false
            private set

        @Volatile
        var isPaused: Boolean = false
            private set

        @Volatile
        var currentAmplitude: Double = 0.0
            private set

        @Volatile
        var elapsedSeconds: Long = 0
            private set

        @Volatile
        var totalBytesWritten: Long = 0
            private set

        @Volatile
        var lastError: String? = null
            private set

        @Volatile
        var lastOutputDir: String? = null
            private set

        val recordedChunks = CopyOnWriteArrayList<String>()
        var onEvent: ((Map<String, Any>) -> Unit)? = null

        /**
         * Synchronously stops capture, waits for the worker thread to finalize & write
         * the last WAV header, stops the foreground service, and returns all valid WAV chunks.
         * Must be called from a background thread (not the main thread).
         */
        fun stopAndAwaitChunks(context: Context): List<String> {
            val inst = activeInstance
            if (inst != null) {
                inst.stopCaptureSync()
                inst.stopSelf()
            } else {
                context.stopService(Intent(context, MeetingRecordingService::class.java))
            }

            // Collect recordedChunks + fallback directory scan so no finalized WAV is ever missed
            val result = LinkedHashSet<String>(recordedChunks)
            val dirPath = lastOutputDir
            if (!dirPath.isNullOrEmpty()) {
                val dir = File(dirPath)
                dir.listFiles { f -> f.isFile && f.name.endsWith(".wav") && f.length() > 44 }
                    ?.sortedBy { it.name }
                    ?.forEach { result.add(it.absolutePath) }
            }
            return result.toList()
        }

        fun currentStatusPayload(type: String = "status"): Map<String, Any> {
            val map = mutableMapOf<String, Any>(
                "type" to type,
                "isRunning" to isRunning,
                "isPaused" to isPaused,
                "elapsedSeconds" to elapsedSeconds,
                "totalBytes" to totalBytesWritten,
                "amplitude" to currentAmplitude,
                "chunks" to recordedChunks.toList()
            )
            lastError?.let { map["message"] = it }
            return map
        }
    }

    private val shouldRecord = AtomicBoolean(false)
    private var workerThread: Thread? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var outputDir: File? = null
    private var micProfile: String = "meeting_room"

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                val dirPath = intent.getStringExtra(EXTRA_OUTPUT_DIR)
                if (dirPath.isNullOrEmpty()) {
                    failAndStop("Thiếu thư mục lưu file ghi âm (outputDir).")
                    return START_NOT_STICKY
                }
                micProfile = intent.getStringExtra(EXTRA_MIC_PROFILE) ?: "meeting_room"
                startCapture(File(dirPath))
            }
            ACTION_PAUSE -> {
                isPaused = true
                updateNotification("Đã tạm dừng ghi âm cuộc họp")
                emitState("paused")
            }
            ACTION_RESUME -> {
                isPaused = false
                updateNotification("Đang ghi âm cuộc họp (có thể tắt màn hình)")
                emitState("recording")
            }
            ACTION_STOP -> {
                Thread {
                    stopCaptureSync()
                    stopSelf()
                }.start()
            }
        }
        return START_NOT_STICKY
    }

    private fun startCapture(dir: File) {
        if (shouldRecord.getAndSet(true)) return

        activeInstance = this
        lastError = null
        lastOutputDir = dir.absolutePath
        recordedChunks.clear()
        elapsedSeconds = 0
        totalBytesWritten = 0
        currentAmplitude = 0.0
        isPaused = false

        // Verify microphone permission before calling startForeground(MICROPHONE) on Android 14+
        val hasMic = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasMic) {
            shouldRecord.set(false)
            failAndStop("Ứng dụng chưa được cấp quyền Micro (RECORD_AUDIO).")
            return
        }

        try {
            dir.mkdirs()
            outputDir = dir

            createNotificationChannel()
            val notification = buildNotification("Đang ghi âm cuộc họp (có thể tắt màn hình)")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (e: Exception) {
            Log.e(TAG, "startForeground failed", e)
            shouldRecord.set(false)
            failAndStop("Không thể bật dịch vụ ghi âm nền: ${e.javaClass.simpleName}: ${e.message}")
            return
        }

        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "SpeechText::MeetingRecordingWakeLock"
            ).apply {
                acquire(6 * 60 * 60 * 1000L) // Max 6 hours safety timeout
            }
        } catch (e: Exception) {
            Log.w(TAG, "WakeLock acquire failed (continuing without WakeLock)", e)
        }

        isRunning = true
        emitState("recording")
        workerThread = Thread(::recordLoop, "MeetingAudioRecorder").apply { start() }
    }

    private fun createAudioRecord(): Pair<AudioRecord, Int>? {
        val candidateRates = intArrayOf(16000, 48000, 44100)
        val unprocessed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            MediaRecorder.AudioSource.UNPROCESSED
        } else {
            MediaRecorder.AudioSource.VOICE_RECOGNITION
        }
        // Far-field conference room prefers CAMCORDER (wide room mic on Xiaomi/Samsung/Pixel)
        // then UNPROCESSED / VOICE_RECOGNITION to avoid OEM near-field noise gating.
        val candidateSources = when (micProfile) {
            "raw" -> intArrayOf(
                unprocessed,
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                MediaRecorder.AudioSource.MIC
            )
            "near_mic" -> intArrayOf(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                MediaRecorder.AudioSource.MIC,
                MediaRecorder.AudioSource.DEFAULT
            )
            else -> intArrayOf(
                MediaRecorder.AudioSource.CAMCORDER,
                unprocessed,
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                MediaRecorder.AudioSource.MIC,
                MediaRecorder.AudioSource.DEFAULT
            )
        }

        for (rate in candidateRates) {
            val minBuf = AudioRecord.getMinBufferSize(
                rate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            )
            if (minBuf <= 0) continue

            val bufSize = maxOf(minBuf * 2, rate) // >= 0.5s buffer
            for (source in candidateSources) {
                try {
                    val rec = AudioRecord(
                        source,
                        rate,
                        AudioFormat.CHANNEL_IN_MONO,
                        AudioFormat.ENCODING_PCM_16BIT,
                        bufSize
                    )
                    if (rec.state == AudioRecord.STATE_INITIALIZED) {
                        Log.i(TAG, "AudioRecord initialized: profile=$micProfile source=$source rate=$rate buf=$bufSize")
                        return rec to rate
                    }
                    rec.release()
                } catch (e: Exception) {
                    Log.w(TAG, "AudioRecord init failed for source=$source rate=$rate: ${e.message}")
                }
            }
        }
        return null
    }

    private fun recordLoop() {
        val pair = createAudioRecord()
        if (pair == null) {
            failAndStop("Không khởi tạo được AudioRecord trên thiết bị này (thử 16kHz/48kHz/44.1kHz đều thất bại).")
            return
        }

        val (recorder, captureRate) = pair
        var agc: AutomaticGainControl? = null
        if (micProfile != "raw" && AutomaticGainControl.isAvailable()) {
            try {
                agc = AutomaticGainControl.create(recorder.audioSessionId)?.apply {
                    enabled = true
                }
                Log.i(TAG, "Hardware AutomaticGainControl enabled=${agc?.enabled}")
            } catch (e: Exception) {
                Log.w(TAG, "Hardware AGC unavailable: ${e.message}")
            }
        }

        val shortBuf = ShortArray(2048)
        var softGain = 1.0
        var chunkIndex = 0
        var chunkBytes = 0L
        var totalBytes = 0L
        var currentFile: File? = null
        var raf: RandomAccessFile? = null

        fun openNewChunk() {
            val f = File(outputDir, String.format("chunk_%04d.wav", chunkIndex++))
            val r = RandomAccessFile(f, "rw")
            r.write(ByteArray(44)) // reserve WAV header
            currentFile = f
            raf = r
            chunkBytes = 0L
        }

        fun closeCurrentChunk() {
            val r = raf ?: return
            val f = currentFile ?: return
            try {
                writeWavHeader(r, chunkBytes)
                r.fd.sync()
                r.close()
                if (chunkBytes > 0) {
                    recordedChunks.add(f.absolutePath)
                    emitState("chunk_saved", extra = mapOf("chunkPath" to f.absolutePath))
                } else {
                    f.delete()
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed closing chunk ${f.name}", e)
            }
            raf = null
            currentFile = null
        }

        try {
            recorder.startRecording()
            if (recorder.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                throw IllegalStateException(
                    "Micro không bắt đầu ghi được (recordingState=${recorder.recordingState}). Có thể ứng dụng khác đang chiếm micro."
                )
            }

            openNewChunk()
            var lastEmitMs = System.currentTimeMillis()
            var consecutiveErrors = 0

            while (shouldRecord.get()) {
                val readSamples = recorder.read(shortBuf, 0, shortBuf.size)
                if (readSamples < 0) {
                    consecutiveErrors++
                    if (consecutiveErrors >= 5) {
                        throw IllegalStateException("AudioRecord.read lỗi liên tục (mã lỗi: $readSamples).")
                    }
                    Thread.sleep(50)
                    continue
                }
                if (readSamples == 0) continue
                consecutiveErrors = 0

                if (isPaused) {
                    currentAmplitude = 0.0
                    continue
                }

                val outSamples = if (captureRate == TARGET_SAMPLE_RATE) {
                    shortBuf.copyOf(readSamples)
                } else {
                    downsampleTo16k(shortBuf, readSamples, captureRate)
                }

                // Gentle far-field conference gain boost when in meeting_room mode so
                // saved WAV chunks are clear for tinyasr, sherpa-onnx diarization & Gemini Audio.
                if (micProfile == "meeting_room") {
                    val blockRms = computeRms(outSamples)
                    var blockPeak = 0.0
                    for (s in outSamples) {
                        val a = kotlin.math.abs(s.toDouble()) / 32768.0
                        if (a > blockPeak) blockPeak = a
                    }
                    val targetGain = if (blockRms < 0.0005 || blockPeak < 0.0015) {
                        1.0
                    } else {
                        minOf(
                            (0.11 / blockRms).coerceIn(1.0, 10.0), // up to +20 dB at capture
                            (0.88 / blockPeak).coerceIn(0.5, 10.0)
                        )
                    }
                    val alpha = if (targetGain < softGain) 0.5 else 0.15
                    softGain += alpha * (targetGain - softGain)
                    if (softGain > 1.05 || softGain < 0.95) {
                        for (i in outSamples.indices) {
                            val v = (outSamples[i] * softGain).toInt()
                                .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
                            outSamples[i] = v.toShort()
                        }
                    }
                }

                val pcmBytes = shortsToLittleEndianBytes(outSamples)
                raf?.write(pcmBytes)
                chunkBytes += pcmBytes.size
                totalBytes += pcmBytes.size
                totalBytesWritten = totalBytes
                elapsedSeconds = totalBytes / BYTES_PER_SECOND
                currentAmplitude = computeRms(outSamples)

                val now = System.currentTimeMillis()
                if (now - lastEmitMs >= 300) {
                    lastEmitMs = now
                    emitState("tick")
                }

                if (chunkBytes >= CHUNK_SECONDS.toLong() * BYTES_PER_SECOND) {
                    closeCurrentChunk()
                    openNewChunk()
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "recordLoop error", e)
            lastError = e.message ?: e.javaClass.simpleName
            emitState("error", extra = mapOf("message" to lastError!!))
        } finally {
            try {
                if (recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING) {
                    recorder.stop()
                }
            } catch (_: Exception) {
            }
            try {
                agc?.release()
            } catch (_: Exception) {
            }
            recorder.release()
            closeCurrentChunk()
            isRunning = false
            shouldRecord.set(false)
            emitState("stopped")
        }
    }

    private fun downsampleTo16k(input: ShortArray, count: Int, srcRate: Int): ShortArray {
        val ratio = srcRate.toDouble() / TARGET_SAMPLE_RATE.toDouble()
        val outLen = (count / ratio).toInt().coerceAtLeast(1)
        val out = ShortArray(outLen)
        for (i in 0 until outLen) {
            val pos = i * ratio
            val idx0 = pos.toInt().coerceIn(0, count - 1)
            val idx1 = (idx0 + 1).coerceIn(0, count - 1)
            val frac = pos - idx0
            val v = input[idx0] * (1.0 - frac) + input[idx1] * frac
            out[i] = v.toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }
        return out
    }

    private fun shortsToLittleEndianBytes(samples: ShortArray): ByteArray {
        val bytes = ByteArray(samples.size * 2)
        for (i in samples.indices) {
            val s = samples[i].toInt()
            bytes[i * 2] = (s and 0xFF).toByte()
            bytes[i * 2 + 1] = ((s shr 8) and 0xFF).toByte()
        }
        return bytes
    }

    private fun computeRms(samples: ShortArray): Double {
        if (samples.isEmpty()) return 0.0
        var sum = 0.0
        for (s in samples) {
            val v = s / 32768.0
            sum += v * v
        }
        return sqrt(sum / samples.size).coerceIn(0.0, 1.0)
    }

    private fun failAndStop(message: String) {
        lastError = message
        isRunning = false
        emitState("error", extra = mapOf("message" to message))
        stopForegroundCompat()
        stopSelf()
    }

    private fun stopCaptureSync() {
        shouldRecord.set(false)
        val t = workerThread
        if (t != null && t !== Thread.currentThread()) {
            try {
                t.join(3500)
            } catch (_: InterruptedException) {
            }
        }
        workerThread = null
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        isRunning = false
        stopForegroundCompat()
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        stopCaptureSync()
        if (activeInstance === this) {
            activeInstance = null
        }
        super.onDestroy()
    }

    private fun writeWavHeader(raf: RandomAccessFile, dataLen: Long) {
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray())
        header.putInt((36 + dataLen).toInt())
        header.put("WAVE".toByteArray())
        header.put("fmt ".toByteArray())
        header.putInt(16) // PCM fmt chunk size
        header.putShort(1) // PCM
        header.putShort(1) // mono
        header.putInt(TARGET_SAMPLE_RATE)
        header.putInt(TARGET_SAMPLE_RATE * 2) // byte rate
        header.putShort(2) // block align
        header.putShort(16) // bits per sample
        header.put("data".toByteArray())
        header.putInt(dataLen.toInt())
        raf.seek(0)
        raf.write(header.array())
    }

    private fun emitState(type: String, extra: Map<String, Any> = emptyMap()) {
        val payload = currentStatusPayload(type).toMutableMap()
        payload.putAll(extra)
        onEvent?.invoke(payload)
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Ghi âm cuộc họp",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Giữ micro ghi âm ổn định khi tắt màn hình"
            }
            val nm = getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(text: String): Notification {
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Meeting Note AI")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setOngoing(true)

        packageManager.getLaunchIntentForPackage(packageName)?.let { launchIntent ->
            val openPending = PendingIntent.getActivity(
                this,
                0,
                launchIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            builder.setContentIntent(openPending)
        }

        val stopIntent = Intent(this, MeetingRecordingService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPending = PendingIntent.getService(
            this,
            1,
            stopIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        builder.addAction(android.R.drawable.ic_media_pause, "Dừng ghi", stopPending)
        return builder.build()
    }

    private fun updateNotification(text: String) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIFICATION_ID, buildNotification(text))
    }
}
