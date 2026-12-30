package com.speechtext.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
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
 */
class MeetingRecordingService : Service() {

    companion object {
        const val ACTION_START = "com.speechtext.app.ACTION_START"
        const val ACTION_PAUSE = "com.speechtext.app.ACTION_PAUSE"
        const val ACTION_RESUME = "com.speechtext.app.ACTION_RESUME"
        const val ACTION_STOP = "com.speechtext.app.ACTION_STOP"
        const val EXTRA_OUTPUT_DIR = "output_dir"

        private const val CHANNEL_ID = "meeting_recording_channel"
        private const val NOTIFICATION_ID = 4101
        private const val SAMPLE_RATE = 16000
        private const val CHUNK_SECONDS = 60
        private const val BYTES_PER_SECOND = SAMPLE_RATE * 2 // 16-bit mono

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

        val recordedChunks = CopyOnWriteArrayList<String>()
        var onEvent: ((Map<String, Any>) -> Unit)? = null
    }

    private val shouldRecord = AtomicBoolean(false)
    private var workerThread: Thread? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var outputDir: File? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                val dirPath = intent.getStringExtra(EXTRA_OUTPUT_DIR) ?: return START_NOT_STICKY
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
                stopCapture()
                stopSelf()
            }
        }
        return START_STICKY
    }

    private fun startCapture(dir: File) {
        if (shouldRecord.getAndSet(true)) return
        dir.mkdirs()
        outputDir = dir
        recordedChunks.clear()
        elapsedSeconds = 0
        isPaused = false
        isRunning = true

        createNotificationChannel()
        val notification = buildNotification("Đang ghi âm cuộc họp (có thể tắt màn hình)")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }

        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "SpeechText::MeetingRecordingWakeLock"
        ).apply {
            // Max 6 hours safety timeout
            acquire(6 * 60 * 60 * 1000L)
        }

        emitState("recording")
        workerThread = Thread(::recordLoop, "MeetingAudioRecorder").apply { start() }
    }

    private fun recordLoop() {
        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(SAMPLE_RATE / 2) // at least 0.25s

        // Use MIC (not VOICE_COMMUNICATION) so distant voices around a meeting table aren't suppressed
        val recorder = AudioRecord(
            MediaRecorder.AudioSource.MIC,
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            minBuf * 2
        )

        val pcmBuf = ByteArray(4096) // ~128 ms per read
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
                r.close()
                if (chunkBytes > 0) {
                    recordedChunks.add(f.absolutePath)
                    emitState("chunk_saved", extra = mapOf("chunkPath" to f.absolutePath))
                } else {
                    f.delete()
                }
            } catch (_: Exception) {
            }
            raf = null
            currentFile = null
        }

        try {
            recorder.startRecording()
            openNewChunk()
            var lastEmitMs = System.currentTimeMillis()

            while (shouldRecord.get()) {
                val read = recorder.read(pcmBuf, 0, pcmBuf.size)
                if (read <= 0) continue
                if (isPaused) {
                    currentAmplitude = 0.0
                    continue
                }

                raf?.write(pcmBuf, 0, read)
                chunkBytes += read
                totalBytes += read
                elapsedSeconds = totalBytes / BYTES_PER_SECOND
                currentAmplitude = computeRms(pcmBuf, read)

                val now = System.currentTimeMillis()
                if (now - lastEmitMs >= 300) {
                    lastEmitMs = now
                    emitState("tick")
                }

                if (chunkBytes >= CHUNK_SECONDS * BYTES_PER_SECOND) {
                    closeCurrentChunk()
                    openNewChunk()
                }
            }
        } catch (e: Exception) {
            emitState("error", extra = mapOf("message" to (e.message ?: "AudioRecord error")))
        } finally {
            try {
                recorder.stop()
            } catch (_: Exception) {
            }
            recorder.release()
            closeCurrentChunk()
            isRunning = false
            emitState("stopped")
        }
    }

    private fun stopCapture() {
        shouldRecord.set(false)
        workerThread?.join(2000)
        workerThread = null
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    override fun onDestroy() {
        stopCapture()
        super.onDestroy()
    }

    private fun computeRms(buf: ByteArray, len: Int): Double {
        var sum = 0.0
        var count = 0
        var i = 0
        while (i + 1 < len) {
            val lo = buf[i].toInt() and 0xFF
            val hi = buf[i + 1].toInt()
            val sample = ((hi shl 8) or lo) / 32768.0
            sum += sample * sample
            count++
            i += 2
        }
        return if (count == 0) 0.0 else sqrt(sum / count).coerceIn(0.0, 1.0)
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
        header.putInt(SAMPLE_RATE)
        header.putInt(SAMPLE_RATE * 2) // byte rate
        header.putShort(2) // block align
        header.putShort(16) // bits per sample
        header.put("data".toByteArray())
        header.putInt(dataLen.toInt())
        raf.seek(0)
        raf.write(header.array())
    }

    private fun emitState(type: String, extra: Map<String, Any> = emptyMap()) {
        val payload = mutableMapOf<String, Any>(
            "type" to type,
            "isRunning" to isRunning,
            "isPaused" to isPaused,
            "elapsedSeconds" to elapsedSeconds,
            "amplitude" to currentAmplitude,
            "chunks" to recordedChunks.toList()
        )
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
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val openPending = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val stopIntent = Intent(this, MeetingRecordingService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPending = PendingIntent.getService(
            this,
            1,
            stopIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Meeting Note AI")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setOngoing(true)
            .setContentIntent(openPending)
            .addAction(android.R.drawable.ic_media_pause, "Dừng ghi", stopPending)
            .build()
    }

    private fun updateNotification(text: String) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIFICATION_ID, buildNotification(text))
    }
}
