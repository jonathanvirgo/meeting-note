import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/meeting.dart';
import '../providers/meeting_providers.dart';
import '../services/model_manager_service.dart';

class MeetingDetailScreen extends ConsumerWidget {
  const MeetingDetailScreen({super.key, required this.meetingId});

  final String meetingId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final meetingsAsync = ref.watch(meetingsProvider);
    final notifier = ref.read(meetingsProvider.notifier);

    return meetingsAsync.when(
      loading: () => const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      ),
      error: (err, _) => Scaffold(
        appBar: AppBar(),
        body: Center(child: Text('Lỗi: $err')),
      ),
      data: (list) {
        final meeting = list.where((m) => m.id == meetingId).firstOrNull;
        if (meeting == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('Không tìm thấy cuộc họp')),
          );
        }

        final progress = notifier.progressOf(meeting.id);

        return DefaultTabController(
          length: 3,
          child: Scaffold(
            appBar: AppBar(
              title: Text(meeting.title),
              actions: [
                IconButton(
                  icon: const Icon(Icons.copy_outlined),
                  tooltip: 'Sao chép biên bản',
                  onPressed: () {
                    final content = meeting.summaryMarkdown.isNotEmpty
                        ? meeting.summaryMarkdown
                        : meeting.formattedTranscriptForLlm;
                    Clipboard.setData(ClipboardData(text: content));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Đã sao chép vào bộ nhớ tạm')),
                    );
                  },
                ),
                PopupMenuButton<String>(
                  onSelected: (value) async {
                    if (value == 'retranscribe') {
                      await notifier.transcribeAndSummarize(meeting);
                    } else if (value == 'retranscribe_auto') {
                      await notifier.transcribeAndSummarize(
                        meeting,
                        overrideLanguageMode: 'auto',
                      );
                    } else if (value == 'retranscribe_gemini') {
                      await notifier.transcribeAndSummarize(
                        meeting,
                        overrideLanguageMode: 'gemini_audio',
                      );
                    } else if (value == 'diarize') {
                      await notifier.diarizeOnly(meeting, autoSummarizeAfter: false);
                    } else if (value == 'resummarize') {
                      await notifier.summarizeOnly(meeting);
                    } else if (value == 'delete') {
                      await notifier.deleteMeeting(meeting);
                      if (context.mounted) Navigator.of(context).pop();
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'retranscribe',
                      child: Text('Chạy lại tách chữ (tinyasr)'),
                    ),
                    PopupMenuItem(
                      value: 'retranscribe_auto',
                      child: Text('Tách chữ tự động đa ngôn ngữ (offline)'),
                    ),
                    PopupMenuItem(
                      value: 'retranscribe_gemini',
                      child: Text('Tách chữ bằng Gemini Audio (online)'),
                    ),
                    PopupMenuItem(
                      value: 'diarize',
                      child: Text('Phân tách người nói (sherpa-onnx)'),
                    ),
                    PopupMenuItem(
                      value: 'resummarize',
                      child: Text('Tạo lại tóm tắt AI'),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: Text('Xóa cuộc họp'),
                    ),
                  ],
                ),
              ],
              bottom: const TabBar(
                tabs: [
                  Tab(icon: Icon(Icons.summarize_outlined), text: 'Tóm tắt'),
                  Tab(icon: Icon(Icons.record_voice_over_outlined), text: 'Bản ghi'),
                  Tab(icon: Icon(Icons.chat_bubble_outline), text: 'Hỏi đáp AI'),
                ],
              ),
            ),
            body: Column(
              children: [
                if (meeting.status == MeetingStatus.transcribing)
                  _ProgressBarBanner(
                    label:
                        'Đang tách chữ trên thiết bị bằng tinyasr (${((progress ?? 0) * 100).toStringAsFixed(0)}%)...',
                    value: progress,
                  ),
                if (meeting.status == MeetingStatus.diarizing)
                  _ProgressBarBanner(
                    label:
                        'Đang phân tách người nói offline (${((progress ?? 0) * 100).toStringAsFixed(0)}%)...',
                    value: progress,
                  ),
                if (meeting.status == MeetingStatus.summarizing)
                  const _ProgressBarBanner(
                    label: 'Đang gọi LLM tạo biên bản cuộc họp...',
                    value: null,
                  ),
                if (meeting.errorMessage != null && meeting.errorMessage!.isNotEmpty)
                  Container(
                    width: double.infinity,
                    color: Theme.of(context).colorScheme.errorContainer,
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      meeting.errorMessage!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                Expanded(
                  child: TabBarView(
                    children: [
                      _SummaryTab(
                        meeting: meeting,
                        onSummarize: () => notifier.summarizeOnly(meeting),
                      ),
                      _TranscriptTab(meeting: meeting),
                      _MeetingChatTab(meeting: meeting),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ProgressBarBanner extends StatelessWidget {
  const _ProgressBarBanner({required this.label, required this.value});
  final String label;
  final double? value;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: Theme.of(context).colorScheme.primaryContainer,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 6),
          LinearProgressIndicator(value: value),
        ],
      ),
    );
  }
}

class _SummaryTab extends StatelessWidget {
  const _SummaryTab({required this.meeting, required this.onSummarize});
  final Meeting meeting;
  final VoidCallback onSummarize;

  @override
  Widget build(BuildContext context) {
    if (meeting.summaryMarkdown.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Chưa có bản tóm tắt AI cho cuộc họp này.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: meeting.transcriptText.isEmpty ? null : onSummarize,
                icon: const Icon(Icons.auto_awesome),
                label: const Text('Tạo tóm tắt ngay'),
              ),
            ],
          ),
        ),
      );
    }

    return Markdown(
      data: meeting.summaryMarkdown,
      selectable: true,
      padding: const EdgeInsets.all(16),
    );
  }
}

/// Shows speaker-attributed turns (tap any speaker chip to rename!) or plain transcript,
/// plus a 1-tap button to download models & run offline speaker diarization.
class _TranscriptTab extends ConsumerStatefulWidget {
  const _TranscriptTab({required this.meeting});
  final Meeting meeting;

  @override
  ConsumerState<_TranscriptTab> createState() => _TranscriptTabState();
}

class _TranscriptTabState extends ConsumerState<_TranscriptTab> {
  static const _speakerColors = <Color>[
    Color(0xFF1A73E8),
    Color(0xFF0F9D58),
    Color(0xFFE37400),
    Color(0xFF9334E6),
    Color(0xFFD93025),
    Color(0xFF00897B),
  ];

  bool _downloadingDiar = false;
  ModelDownloadProgress? _downloadProgress;

  Color _colorForSpeaker(String speakerId) {
    final m = RegExp(r'(\d+)$').firstMatch(speakerId);
    final idx = m != null ? int.parse(m.group(1)!) : speakerId.hashCode.abs();
    return _speakerColors[idx % _speakerColors.length];
  }

  Future<void> _downloadAndDiarize() async {
    final mgr = ref.read(modelManagerProvider);
    final notifier = ref.read(meetingsProvider.notifier);

    if (!await mgr.isDiarizationReady()) {
      setState(() => _downloadingDiar = true);
      try {
        await for (final p in mgr.ensureDiarizationDownloaded()) {
          if (mounted) setState(() => _downloadProgress = p);
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Lỗi tải model phân tách người nói: $e')),
          );
          setState(() => _downloadingDiar = false);
          return;
        }
      }
      if (mounted) setState(() => _downloadingDiar = false);
    }

    await notifier.diarizeOnly(widget.meeting);
  }

  Future<void> _showRenameDialog(String speakerId) async {
    final m = widget.meeting;
    final ctrl = TextEditingController(text: m.speakerNames[speakerId] ?? '');
    final suggestions = m.participants
        .split(RegExp(r'[,;\n]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Đổi tên ${m.displaySpeakerName(speakerId)}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Tên thật của người nói',
                hintText: 'VD: Anh Minh, Chị Lan...',
                border: OutlineInputBorder(),
              ),
            ),
            if (suggestions.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'Chọn nhanh từ danh sách tham gia:',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final name in suggestions)
                    ActionChip(
                      label: Text(name),
                      onPressed: () => Navigator.pop(ctx, name),
                    ),
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Lưu tên'),
          ),
        ],
      ),
    );

    if (newName != null) {
      await ref
          .read(meetingsProvider.notifier)
          .renameSpeaker(m, speakerId, newName);
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.meeting;

    if (m.transcriptText.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Đã lưu ${m.chunkPaths.length} đoạn ghi âm WAV 16 kHz.'),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: m.chunkPaths.isEmpty
                  ? null
                  : () => ref
                      .read(meetingsProvider.notifier)
                      .transcribeAndSummarize(m),
              icon: const Icon(Icons.transcribe),
              label: const Text('Tách chữ bằng tinyasr'),
            ),
          ],
        ),
      );
    }

    if (!m.hasDiarization) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Phân tách người nói (Offline)',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Tự động tách Người nói 1, Người nói 2... để biết ai nói câu nào và ai nhận việc gì.',
                    style: TextStyle(fontSize: 13),
                  ),
                  if (_downloadingDiar && _downloadProgress != null) ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: _downloadProgress!.fraction),
                    const SizedBox(height: 4),
                    Text(
                      _downloadProgress!.label,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                  const SizedBox(height: 8),
                  FilledButton.tonalIcon(
                    onPressed: (_downloadingDiar ||
                            m.status == MeetingStatus.diarizing ||
                            m.chunkPaths.isEmpty)
                        ? null
                        : _downloadAndDiarize,
                    icon: const Icon(Icons.groups_outlined),
                    label: Text(
                      _downloadingDiar
                          ? 'Đang tải model (~31 MB)...'
                          : 'Chạy phân tách người nói',
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          SelectableText(
            m.transcriptText,
            style: const TextStyle(fontSize: 15, height: 1.6),
          ),
        ],
      );
    }

    final turns = m.turns;
    final uniqueSpeakers = turns.map((t) => t.speakerId).toSet().toList()..sort();

    return Column(
      children: [
        // Speaker legend bar (tap any chip to rename speaker globally)
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                const Text(
                  'Chạm để đổi tên: ',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                ),
                for (final spk in uniqueSpeakers) ...[
                  const SizedBox(width: 6),
                  ActionChip(
                    avatar: CircleAvatar(
                      backgroundColor: _colorForSpeaker(spk),
                      radius: 8,
                    ),
                    label: Text(m.displaySpeakerName(spk)),
                    onPressed: () => _showRenameDialog(spk),
                  ),
                ],
              ],
            ),
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.all(14),
            itemCount: turns.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, idx) {
              final turn = turns[idx];
              final color = _colorForSpeaker(turn.speakerId);
              return Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: color.withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        InkWell(
                          onTap: () => _showRenameDialog(turn.speakerId),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: color,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                m.displaySpeakerName(turn.speakerId),
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: color,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(Icons.edit_outlined, size: 14, color: color),
                            ],
                          ),
                        ),
                        const Spacer(),
                        Text(
                          _fmtSec(turn.start.round()),
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    SelectableText(
                      turn.text,
                      style: const TextStyle(fontSize: 15, height: 1.5),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  String _fmtSec(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

/// Multi-turn Q&A Chat grounded in the current meeting's transcript & summary.
class _MeetingChatTab extends ConsumerStatefulWidget {
  const _MeetingChatTab({required this.meeting});
  final Meeting meeting;

  @override
  ConsumerState<_MeetingChatTab> createState() => _MeetingChatTabState();
}

class _MeetingChatTabState extends ConsumerState<_MeetingChatTab> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  bool _sending = false;

  static const _quickPrompts = <String>[
    'Liệt kê việc cần làm (Action Items) theo từng người phụ trách',
    'Viết email follow-up gửi cho mọi người sau cuộc họp này',
    'Những vấn đề nào vẫn còn bỏ ngỏ hoặc chưa thống nhất?',
    'Tóm tắt quan điểm chính của từng người nói',
  ];

  @override
  void dispose() {
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _send(String text) async {
    final q = text.trim();
    if (q.isEmpty || _sending) return;
    _inputCtrl.clear();
    setState(() => _sending = true);

    final err = await ref
        .read(meetingChatProvider(widget.meeting.id).notifier)
        .sendQuestion(widget.meeting, q);

    if (mounted) {
      setState(() => _sending = false);
      if (err != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(err)),
        );
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollCtrl.hasClients) {
          _scrollCtrl.animateTo(
            _scrollCtrl.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.meeting;
    if (m.transcriptText.trim().isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Hãy tách chữ cuộc họp trước để có thể hỏi đáp với AI.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    final chatAsync = ref.watch(meetingChatProvider(m.id));
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        Expanded(
          child: chatAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (err, _) => Center(child: Text('Lỗi tải lịch sử chat: $err')),
            data: (messages) {
              if (messages.isEmpty) {
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    const SizedBox(height: 12),
                    Icon(
                      Icons.forum_outlined,
                      size: 48,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Hỏi đáp mọi chi tiết trong cuộc họp',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'AI chỉ trả lời dựa trên bản ghi cuộc họp và trích dẫn tên người nói + mốc thời gian.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'Gợi ý hỏi nhanh:',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    for (final prompt in _quickPrompts)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            alignment: Alignment.centerLeft,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                          ),
                          onPressed: _sending ? null : () => _send(prompt),
                          child: Text(prompt),
                        ),
                      ),
                  ],
                );
              }

              return Column(
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => ref
                          .read(meetingChatProvider(m.id).notifier)
                          .clearHistory(),
                      icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                      label: const Text('Xóa lịch sử chat'),
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      controller: _scrollCtrl,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      itemCount: messages.length + (_sending ? 1 : 0),
                      itemBuilder: (context, idx) {
                        if (_sending && idx == messages.length) {
                          return const Padding(
                            padding: EdgeInsets.all(12),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                ),
                                SizedBox(width: 10),
                                Text('AI đang đọc lại cuộc họp...'),
                              ],
                            ),
                          );
                        }
                        final msg = messages[idx];
                        return Align(
                          alignment: msg.isUser
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(12),
                            constraints: BoxConstraints(
                              maxWidth:
                                  MediaQuery.of(context).size.width * 0.86,
                            ),
                            decoration: BoxDecoration(
                              color: msg.isUser
                                  ? colorScheme.primaryContainer
                                  : colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: msg.isUser
                                ? Text(
                                    msg.content,
                                    style: TextStyle(
                                      color: colorScheme.onPrimaryContainer,
                                    ),
                                  )
                                : Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      MarkdownBody(
                                        data: msg.content,
                                        selectable: true,
                                      ),
                                      Align(
                                        alignment: Alignment.centerRight,
                                        child: IconButton(
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.copy, size: 16),
                                          tooltip: 'Sao chép câu trả lời',
                                          onPressed: () {
                                            Clipboard.setData(
                                              ClipboardData(text: msg.content),
                                            );
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                              const SnackBar(
                                                content: Text('Đã sao chép'),
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _inputCtrl,
                    minLines: 1,
                    maxLines: 3,
                    textInputAction: TextInputAction.send,
                    onSubmitted: _send,
                    decoration: const InputDecoration(
                      hintText: 'Hỏi về nội dung cuộc họp...',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: _sending ? null : () => _send(_inputCtrl.text),
                  icon: const Icon(Icons.send_rounded),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
