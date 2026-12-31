package com.speechtext.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val recorderMethodChannel = "com.speechtext.app/recorder"
    private val recorderEventChannel = "com.speechtext.app/recorder_events"
    private val updaterMethodChannel = "com.speechtext.app/updater"
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, recorderEventChannel)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    MeetingRecordingService.onEvent = { payload ->
                        mainHandler.post { events?.success(payload) }
                    }
                    // Immediately sync current state/error so late subscribers never miss events
                    if (MeetingRecordingService.isRunning || MeetingRecordingService.lastError != null) {
                        val type = if (MeetingRecordingService.lastError != null && !MeetingRecordingService.isRunning) {
                            "error"
                        } else {
                            "status"
                        }
                        mainHandler.post {
                            events?.success(MeetingRecordingService.currentStatusPayload(type))
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    MeetingRecordingService.onEvent = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, recorderMethodChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val outputDir = call.argument<String>("outputDir")
                        val micProfile = call.argument<String>("micProfile") ?: "meeting_room"
                        if (outputDir.isNullOrEmpty()) {
                            result.error("INVALID_ARG", "outputDir is required", null)
                            return@setMethodCallHandler
                        }
                        val hasMic = ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.RECORD_AUDIO
                        ) == PackageManager.PERMISSION_GRANTED
                        if (!hasMic) {
                            result.error(
                                "NO_MIC_PERMISSION",
                                "Chưa có quyền Micro (RECORD_AUDIO). Hãy cấp quyền trong Cài đặt ứng dụng.",
                                null
                            )
                            return@setMethodCallHandler
                        }
                        try {
                            val intent = Intent(this, MeetingRecordingService::class.java).apply {
                                action = MeetingRecordingService.ACTION_START
                                putExtra(MeetingRecordingService.EXTRA_OUTPUT_DIR, outputDir)
                                putExtra(MeetingRecordingService.EXTRA_MIC_PROFILE, micProfile)
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error(
                                "START_SERVICE_FAILED",
                                "Không thể khởi chạy ForegroundService: ${e.javaClass.simpleName}: ${e.message}",
                                null
                            )
                        }
                    }
                    "pause" -> {
                        startService(Intent(this, MeetingRecordingService::class.java).apply {
                            action = MeetingRecordingService.ACTION_PAUSE
                        })
                        result.success(true)
                    }
                    "resume" -> {
                        startService(Intent(this, MeetingRecordingService::class.java).apply {
                            action = MeetingRecordingService.ACTION_RESUME
                        })
                        result.success(true)
                    }
                    "stop" -> {
                        // Await worker thread finishing & flushing final WAV header off the UI thread!
                        Thread {
                            val chunks = MeetingRecordingService.stopAndAwaitChunks(applicationContext)
                            mainHandler.post { result.success(chunks) }
                        }.start()
                    }
                    "status" -> {
                        result.success(MeetingRecordingService.currentStatusPayload("status"))
                    }
                    else -> result.notImplemented()
                }
            }

        // In-App Self-Updater native bridge (Android FileProvider + package installer)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, updaterMethodChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canRequestPackageInstalls" -> {
                        val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            packageManager.canRequestPackageInstalls()
                        } else {
                            true
                        }
                        result.success(allowed)
                    }
                    "openInstallSettings" -> {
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
                    }
                    "installApk" -> {
                        val filePath = call.argument<String>("filePath")
                        if (filePath.isNullOrEmpty()) {
                            result.error("INVALID_ARG", "filePath is required", null)
                            return@setMethodCallHandler
                        }
                        val apkFile = File(filePath)
                        if (!apkFile.exists()) {
                            result.error("FILE_NOT_FOUND", "Không tìm thấy file APK tại $filePath", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                apkFile
                            )
                            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(installIntent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error(
                                "INSTALL_FAILED",
                                "Không thể mở trình cài đặt Android: ${e.javaClass.simpleName}: ${e.message}",
                                null
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
