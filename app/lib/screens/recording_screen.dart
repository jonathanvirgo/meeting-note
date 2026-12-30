import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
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
  String? _meetingId;
  String? _audioDir;
  String _languageMode = 'vi';
  bool _isRecording = false;
  bool _isPaused = false;
  int _elapsedSeconds = 0;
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
    _sub?.cancel();
    _titleController.dispose();
    _participantsController.dispose();
    _contextController.dispose();
    super.dispose();
  }

  Future<void> _startRecording() async {
    final recorder = ref.read(recorderServiceProvider);
    final granted = await recorder.requestPermissions();
    if (!granted) {
      setState(() => _error = 'Cần cấp quyền Micro để ghi âm cuộc họp.');
      return;
    }

    final id = const Uuid().v4();
    final dir = await ref.read(meetingsProvider.notifier).createAudioDir(id);

    _sub?.cancel();
    _sub = recorder.events.listen((ev) {
      if (!mounted) return;
      setState(() {
        _isRecording = ev.isRunning;
        _isPaused = ev.isPaused;
        _elapsedSeconds = ev.elapsedSeconds;
        _amplitude = ev.amplitude;
        _chunks = ev.chunks;
        if (ev.type == 'error') _error = ev.message;
      });
    });

    try {
      await recorder.start(dir);
      setState(() {
        _meetingId = id;
        _audioDir = dir;
        _isRecording = true;
        _isPaused = false;
        _error = null;
      });
    } catch (e) {
      setState(() => _error = 'Không thể bắt đầu ghi âm: $e');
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
    final recorder = ref.read(recorderServiceProvider);
    final finalChunks = await recorder.stop();
    await _sub?.cancel();

    final chunks = finalChunks.isNotEmpty ? finalChunks : _chunks;
    final meeting = Meeting(
      id: _meetingId ?? const Uuid().v4(),
      title: _titleController.text.trim().isEmpty
          ? 'Cuộc họp không tiêu đề'
          : _titleController.text.trim(),
      createdAt: DateTime.now(),
      participants: _participantsController.text.trim(),
      contextNotes: _contextController.text.trim(),
      languageMode: _languageMode,
      durationSeconds: _elapsedSeconds,
      status: MeetingStatus.recorded,
      audioDir: _audioDir ?? '',
      chunkPaths: chunks,
      bookmarks: List.unmodifiable(_bookmarks),
    );

    final notifier = ref.read(meetingsProvider.notifier);
    await notifier.saveMeeting(meeting);

    // Kick off on-device tinyasr transcription + LLM summary asynchronously
    if (chunks.isNotEmpty) {
      // ignore: unawaited_futures
      notifier.transcribeAndSummarize(meeting);
    }

    if (mounted) {
      Navigator.of(context).pop(meeting.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return PopScope(
      canPop: !_isRecording,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Ghi âm cuộc họp'),
          automaticallyImplyLeading: !_isRecording,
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
                            ? (_amplitude * 3.0).clamp(0.05, 1.0)
                            : 0.0,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _isRecording
                          ? (_isPaused
                              ? 'Đang tạm dừng'
                              : 'Đang ghi nền (${_chunks.length} đoạn đã lưu) — Bạn có thể tắt màn hình')
                          : 'Sẵn sàng ghi âm 16 kHz mono (lưu từng đoạn 60 giây)',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: colorScheme.error)),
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
                onPressed: _startRecording,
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
                      onPressed: _togglePause,
                      icon: Icon(_isPaused ? Icons.play_arrow : Icons.pause),
                      label: Text(_isPaused ? 'Tiếp tục' : 'Tạm dừng'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    onPressed: _addBookmark,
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
                      onPressed: _stopAndProcess,
                      icon: const Icon(Icons.stop),
                      label: const Text('Kết thúc'),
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
