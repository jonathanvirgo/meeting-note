import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

class RecorderEvent {
  const RecorderEvent({
    required this.type,
    required this.isRunning,
    required this.isPaused,
    required this.elapsedSeconds,
    required this.amplitude,
    required this.chunks,
    this.message,
  });

  factory RecorderEvent.fromMap(Map<dynamic, dynamic> map) {
    return RecorderEvent(
      type: (map['type'] as String?) ?? 'tick',
      isRunning: (map['isRunning'] as bool?) ?? false,
      isPaused: (map['isPaused'] as bool?) ?? false,
      elapsedSeconds: (map['elapsedSeconds'] as num?)?.toInt() ?? 0,
      amplitude: (map['amplitude'] as num?)?.toDouble() ?? 0.0,
      chunks: ((map['chunks'] as List?) ?? const []).cast<String>(),
      message: map['message'] as String?,
    );
  }

  final String type;
  final bool isRunning;
  final bool isPaused;
  final int elapsedSeconds;
  final double amplitude;
  final List<String> chunks;
  final String? message;
}

/// Bridges Flutter to the native screen-off-capable chunked WAV recorders:
/// - Android: `MeetingRecordingService` (ForegroundService + microphone + WakeLock)
/// - iOS: `MeetingAudioRecorder` (AVAudioSession + UIBackgroundModes=audio)
class BackgroundRecorderService {
  static const _methodChannel = MethodChannel('com.speechtext.app/recorder');
  static const _eventChannel = EventChannel('com.speechtext.app/recorder_events');

  Stream<RecorderEvent>? _eventStream;

  Stream<RecorderEvent> get events {
    _eventStream ??= _eventChannel
        .receiveBroadcastStream()
        .map((raw) => RecorderEvent.fromMap(raw as Map<dynamic, dynamic>));
    return _eventStream!;
  }

  Future<bool> requestPermissions() async {
    final mic = await Permission.microphone.request();
    if (!mic.isGranted) return false;
    if (Platform.isAndroid) {
      // Required on Android 13+ so the foreground recording notification is visible
      await Permission.notification.request();
    }
    return true;
  }

  Future<void> start(String outputDir) async {
    await _methodChannel.invokeMethod('start', {'outputDir': outputDir});
  }

  Future<void> pause() async {
    await _methodChannel.invokeMethod('pause');
  }

  Future<void> resume() async {
    await _methodChannel.invokeMethod('resume');
  }

  Future<List<String>> stop() async {
    final result = await _methodChannel.invokeMethod<List<dynamic>>('stop');
    return (result ?? const []).cast<String>();
  }

  Future<RecorderEvent> status() async {
    final raw = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>('status');
    return RecorderEvent.fromMap(raw ?? const {});
  }
}
