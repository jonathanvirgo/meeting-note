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
    required this.totalBytes,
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
      totalBytes: (map['totalBytes'] as num?)?.toInt() ?? 0,
      amplitude: (map['amplitude'] as num?)?.toDouble() ?? 0.0,
      chunks: ((map['chunks'] as List?) ?? const []).cast<String>(),
      message: map['message'] as String?,
    );
  }

  final String type;
  final bool isRunning;
  final bool isPaused;
  final int elapsedSeconds;
  final int totalBytes;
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

  /// Returns null if granted, or a human-readable error message explaining why not.
  Future<String?> requestPermissions() async {
    var mic = await Permission.microphone.status;
    if (!mic.isGranted) {
      mic = await Permission.microphone.request();
    }
    if (mic.isPermanentlyDenied) {
      return 'Quyền Micro đang bị từ chối vĩnh viễn. Hãy mở Cài đặt của điện thoại → Ứng dụng → Meeting Note AI → Cấp quyền Micro.';
    }
    if (!mic.isGranted) {
      return 'Cần cấp quyền Micro để ghi âm cuộc họp (trạng thái: ${mic.name}).';
    }
    if (Platform.isAndroid) {
      // Required on Android 13+ so the foreground recording notification is visible
      await Permission.notification.request();
    }
    return null;
  }

  Future<void> start(
    String outputDir, {
    String micProfile = 'meeting_room',
  }) async {
    await _methodChannel.invokeMethod('start', {
      'outputDir': outputDir,
      'micProfile': micProfile,
    });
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

  Future<bool> playAudioFiles(List<String> paths) async {
    if (!Platform.isAndroid) return false;
    final ok = await _methodChannel.invokeMethod<bool>('playAudio', {'paths': paths});
    return ok ?? false;
  }

  Future<void> stopAudioPlayback() async {
    if (!Platform.isAndroid) return;
    await _methodChannel.invokeMethod('stopAudio');
  }
}
