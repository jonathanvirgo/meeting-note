import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

import '../models/meeting.dart';
import '../providers/meeting_providers.dart';
import '../services/background_recorder_service.dart';

class RecordingScreen extends ConsumerStatefulWidget {
  const RecordingScreen({super.key});

  @override
  ConsumerState<RecordingScreen> createState() => _RecordingScreenState();
}

class _RecordingScreenState extends ConsumerState<RecordingScreen> {
  final _titleController = TextEditingController();
  final _participantsController = TextEditingController();
  final _contextController = TextEditingController();
  final _bookmarks = <MeetingBookmark>[];

  StreamSubscription<RecorderEvent>? _sub;
  Timer? _watchdogTimer;
  String? _meetingId;
  String? _audioDir;
  String _languageMode = 'vi';
  String _micProfile = 'meeting_room';
  bool _isRecording = false;
  bool _isPaused = false;
  bool _isStopping = false;
  int _elapsedSeconds = 0;
  int _totalBytes = 0;
  double _amplitude = 0.0;
  List<String> _chunks = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    final nowLabel = DateFormat('dd/MM HH:mm').format(DateTime.now());
    _titleController.text = 'Cuộc họp $nowLabel';
  }

  @override
  void dispose() {
    _watchdogTimer?.cancel();
    _sub?.cancel();
    _titleController.dispose();
    _participantsController.dispose();
    _contextController.dispose();
    super.dispose();
  }

  Future<void> _startRecording() async {
    setState(() => _error = null);

    final recorder = ref.read(recorderServiceProvider);
    final permErr = await recorder.requestPermissions();
    if (permErr != null) {
      setState(() => _error = permErr);
      return;
    }

    final id = const Uuid().v4();
    final dir = await ref.read(meetingsProvider.notifier).createAudioDir(id);

    await _sub?.cancel();
    _sub = recorder.events.listen(
      (ev) {
        if (!mounted) return;
        setState(() {
          _isRecording = ev.isRunning;
          _isPaused = ev.isPaused;
          _elapsedSeconds = ev.elapsedSeconds;
          _totalBytes = ev.totalBytes;
          _amplitude = ev.amplitude;
          _chunks = ev.chunks;
          if (ev.type == 'error' && ev.message != null) {
            _error = ev.message;
          }
        });
      },
      onError: (Object err) {
        if (!mounted) return;
        setState(() {
          _isRecording = false;
          _error = 'Lỗi luồng sự kiện ghi âm: $err';
        });
      },
    );

    try {
      setState(() {
        _meetingId = id;
        _audioDir = dir;
        _elapsedSeconds = 0;
        _totalBytes = 0;
        _chunks = const [];
        _isRecording = true;
        _isPaused = false;
      });
      await recorder.start(dir, micProfile: _micProfile);

      // Watchdog: verify after 2s that native AudioRecord is actually receiving bytes
      _watchdogTimer?.cancel();
      _watchdogTimer = Timer(const Duration(seconds: 2), () async {
        if (!mounted || !_isRecording || _isPaused) return;
        try {
          final st = await recorder.status();
          if (!mounted) return;
          if (st.message != null && st.message!.isNotEmpty) {
            setState(() {
              _isRecording = st.isRunning;
              _error = st.message;
            });
          } else if (!st.isRunning) {
            setState(() {
              _isRecording = false;
              _error =
                  'Dịch vụ ghi âm nền không chạy được. Hãy kiểm tra quyền Micro và tắt tối ưu pin cho ứng dụng.';
            });
          } else if (st.totalBytes == 0 && _totalBytes == 0) {
            setState(() {
              _error =
                  'Chưa nhận được tín hiệu âm thanh từ micro (0 byte). Có thể ứng dụng khác đang dùng micro.';
            });
          }
        } catch (e) {
          if (mounted) {
            setState(() => _error = 'Không kiểm tra được trạng thái ghi âm: $e');
          }
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _isRecording = false;
          _error = 'Không thể bắt đầu ghi âm: $e';
        });
      }
    }
  }

  Future<void> _togglePause() async {
    final recorder = ref.read(recorderServiceProvider);
    if (_isPaused) {
      await recorder.resume();
    } else {
      await recorder.pause();
    }
  }

  Future<void> _addBookmark() async {
    final noteCtrl = TextEditingController();
    final atSec = _elapsedSeconds;
    final note = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Đánh dấu mốc ${_fmtTimer(atSec)}'),
        content: TextField(
          controller: noteCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'VD: Chốt deadline tuần sau, vấn đề ngân sách...',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, noteCtrl.text.trim()),
            child: const Text('Lưu mốc'),
          ),
        ],
      ),
    );
    if (note != null && note.isNotEmpty) {
      setState(() {
        _bookmarks.add(MeetingBookmark(atSeconds: atSec, note: note));
      });
    }
  }

  Future<void> _stopAndProcess() async {
    if (_isStopping) return;
    setState(() => _isStopping = true);
    _watchdogTimer?.cancel();

    try {
      final recorder = ref.read(recorderServiceProvider);
      final finalChunks = await recorder.stop();
      await _sub?.cancel();

      // Merge returned chunks + any finalized .wav files on disk in _audioDir
      final chunkSet = <String>{...finalChunks, ..._chunks};
      if (_audioDir != null && _audioDir!.isNotEmpty) {
        final dir = Directory(_audioDir!);
        if (await dir.exists()) {
          final files = dir
              .listSync()
              .whereType<File>()
              .where((f) => f.path.endsWith('.wav') && f.lengthSync() > 44)
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));
          for (final f in files) {
            chunkSet.add(f.path);
          }
        }
      }
      final chunks = chunkSet.toList()..sort();

      if (chunks.isEmpty) {
        if (mounted) {
          setState(() {
            _isRecording = false;
            _isStopping = false;
            _error ??=
                'Không lưu được đoạn ghi âm nào (0 file WAV). Hãy kiểm tra quyền Micro hoặc thử ghi âm dài hơn 2 giây.';
          });
        }
        return;
      }

      final meeting = Meeting(
        id: _meetingId ?? const Uuid().v4(),
        title: _titleController.text.trim().isEmpty
            ? 'Cuộc họp không tiêu đề'
            : _titleController.text.trim(),
        createdAt: DateTime.now(),
        participants: _participantsController.text.trim(),
        contextNotes: _contextController.text.trim(),
        languageMode: _languageMode,
        durationSeconds: _elapsedSeconds > 0 ? _elapsedSeconds : 1,
        status: MeetingStatus.recorded,
        audioDir: _audioDir ?? '',
        chunkPaths: chunks,
        bookmarks: List.unmodifiable(_bookmarks),
      );

      final notifier = ref.read(meetingsProvider.notifier);
      await notifier.saveMeeting(meeting);

      // Kick off on-device tinyasr transcription (do NOT auto-summarize; let user inspect text first)
      // ignore: unawaited_futures
      notifier.transcribeAndSummarize(meeting, autoSummarize: false);

      if (mounted) {
        Navigator.of(context).pop(meeting.id);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isStopping = false;
          _isRecording = false;
          _error = 'Lỗi khi kết thúc ghi âm: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final kbLabel = _totalBytes >= 1024 * 1024
        ? '${(_totalBytes / (1024 * 1024)).toStringAsFixed(1)} MB'
        : '${(_totalBytes / 1024).toStringAsFixed(0)} KB';

    return PopScope(
      canPop: !_isRecording && !_isStopping,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Ghi âm cuộc họp'),
          automaticallyImplyLeading: !_isRecording && !_isStopping,
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              color: colorScheme.primaryContainer.withValues(alpha: 0.45),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                child: Column(
                  children: [
                    Text(
                      _fmtTimer(_elapsedSeconds),
                      style: const TextStyle(
                        fontSize: 44,
                        fontWeight: FontWeight.bold,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 12),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        minHeight: 10,
                        value: _isRecording && !_isPaused
                            ? (_amplitude * 4.0).clamp(0.05, 1.0)
                            : 0.0,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _isStopping
                          ? 'Đang đóng gói file ghi âm...'
                          : _isRecording
                              ? (_isPaused
                                  ? 'Đang tạm dừng ($kbLabel đã thu)'
                                  : 'Đang ghi nền • $kbLabel (${_chunks.length} đoạn đã đóng) — Có thể tắt màn hình')
                              : 'Sẵn sàng ghi âm 16 kHz mono (lưu cuốn chiếu 60 giây/đoạn)',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Card(
                color: colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _error!,
                        style: TextStyle(color: colorScheme.onErrorContainer),
                      ),
                      if (_error!.contains('Cài đặt')) ...[
                        const SizedBox(height: 8),
                        TextButton.icon(
                          onPressed: openAppSettings,
                          icon: const Icon(Icons.settings),
                          label: const Text('Mở Cài đặt ứng dụng'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            TextField(
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: 'Tiêu đề cuộc họp',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _languageMode,
              decoration: const InputDecoration(
                labelText: 'Ngôn ngữ cuộc họp',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(
                  value: 'vi',
                  child: Text('Tiếng Việt (offline — nhanh nhất)'),
                ),
                DropdownMenuItem(
                  value: 'auto',
                  child: Text('Tự động đa ngôn ngữ (offline — Việt/Anh/Nhật/Hàn/Trung)'),
                ),
                DropdownMenuItem(
                  value: 'en',
                  child: Text('Tiếng Anh (offline)'),
                ),
                DropdownMenuItem(
                  value: 'zh',
                  child: Text('Tiếng Trung (offline)'),
                ),
                DropdownMenuItem(
                  value: 'ja',
                  child: Text('Tiếng Nhật (offline)'),
                ),
                DropdownMenuItem(
                  value: 'ko',
                  child: Text('Tiếng Hàn (offline)'),
                ),
                DropdownMenuItem(
                  value: 'gemini_audio',
                  child: Text('Gemini Audio đa ngôn ngữ (Online — pha trộn trong câu)'),
                ),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _languageMode = v);
              },
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _micProfile,
              decoration: const InputDecoration(
                labelText: 'Độ nhạy Micro (phòng họp)',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(
                  value: 'meeting_room',
                  child: Text('Phòng họp rộng — bắt giọng xa (Khuyên dùng)'),
                ),
                DropdownMenuItem(
                  value: 'near_mic',
                  child: Text('Gần micro (1–2 người nói gần máy)'),
                ),
                DropdownMenuItem(
                  value: 'raw',
                  child: Text('Thu âm thô (Unprocessed — ít lọc hãng)'),
                ),
              ],
              onChanged: _isRecording
                  ? null
                  : (v) {
                      if (v != null) setState(() => _micProfile = v);
                    },
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _participantsController,
              decoration: const InputDecoration(
                labelText: 'Người tham gia (giúp tinyasr nhận dạng đúng tên riêng)',
                hintText: 'VD: Anh Minh, Chị Lan, Tuấn',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _contextController,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Từ khóa / Thuật ngữ chuyên ngành (tuỳ chọn)',
                hintText: 'VD: KPI Q4, Flutter, Kubernetes, khách hàng ABC...',
                border: OutlineInputBorder(),
              ),
            ),
            if (_bookmarks.isNotEmpty) ...[
              const SizedBox(height: 16),
              const Text(
                'Các mốc đã đánh dấu',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              for (final b in _bookmarks)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.bookmark_outline),
                  title: Text(b.note),
                  trailing: Text(_fmtTimer(b.atSeconds)),
                ),
            ],
            const SizedBox(height: 24),
            if (!_isRecording)
              FilledButton.icon(
                onPressed: _isStopping ? null : _startRecording,
                icon: const Icon(Icons.mic),
                label: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('Bắt đầu ghi âm'),
                ),
              )
            else
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _isStopping ? null : _togglePause,
                      icon: Icon(_isPaused ? Icons.play_arrow : Icons.pause),
                      label: Text(_isPaused ? 'Tiếp tục' : 'Tạm dừng'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    onPressed: _isStopping ? null : _addBookmark,
                    tooltip: 'Đánh dấu ý quan trọng',
                    icon: const Icon(Icons.bookmark_add_outlined),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: colorScheme.error,
                        foregroundColor: colorScheme.onError,
                      ),
                      onPressed: _isStopping ? null : _stopAndProcess,
                      icon: _isStopping
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.stop),
                      label: Text(_isStopping ? 'Đang lưu...' : 'Kết thúc'),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  String _fmtTimer(int totalSeconds) {
    final h = totalSeconds ~/ 3600;
    final m = (totalSeconds % 3600) ~/ 60;
    final s = totalSeconds % 60;
    if (h > 0) {
      return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}
