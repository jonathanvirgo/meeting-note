package com.speechtext.app

import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val methodChannelName = "com.speechtext.app/recorder"
    private val eventChannelName = "com.speechtext.app/recorder_events"
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, eventChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    MeetingRecordingService.onEvent = { payload ->
                        mainHandler.post { events?.success(payload) }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    MeetingRecordingService.onEvent = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, methodChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val outputDir = call.argument<String>("outputDir")
                        if (outputDir.isNullOrEmpty()) {
                            result.error("INVALID_ARG", "outputDir is required", null)
                            return@setMethodCallHandler
                        }
                        val intent = Intent(this, MeetingRecordingService::class.java).apply {
                            action = MeetingRecordingService.ACTION_START
                            putExtra(MeetingRecordingService.EXTRA_OUTPUT_DIR, outputDir)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(true)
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
                        startService(Intent(this, MeetingRecordingService::class.java).apply {
                            action = MeetingRecordingService.ACTION_STOP
                        })
                        result.success(MeetingRecordingService.recordedChunks.toList())
                    }
                    "status" -> {
                        result.success(
                            mapOf(
                                "isRunning" to MeetingRecordingService.isRunning,
                                "isPaused" to MeetingRecordingService.isPaused,
                                "elapsedSeconds" to MeetingRecordingService.elapsedSeconds,
                                "chunks" to MeetingRecordingService.recordedChunks.toList()
                            )
                        )
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
