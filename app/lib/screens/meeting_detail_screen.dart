import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/meeting.dart';
import '../providers/meeting_providers.dart';
import '../services/model_manager_service.dart';
import '../services/speech_denoiser_service.dart';
import 'settings_screen.dart';

class MeetingDetailScreen extends ConsumerStatefulWidget {
  const MeetingDetailScreen({super.key, required this.meetingId});

  final String meetingId;

  @override
  ConsumerState<MeetingDetailScreen> createState() =>
      _MeetingDetailScreenState();
}

class _MeetingDetailScreenState extends ConsumerState<MeetingDetailScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  String? _selectedProfileId; // null = Auto Fallback chain

  @override
  void initState() {
    super.initState();
    // Tab 0 = Bản ghi (default!), Tab 1 = Tóm tắt AI, Tab 2 = Hỏi đáp AI
    _tabController = TabController(length: 3, vsync: this, initialIndex: 0);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final meetingsAsync = ref.watch(meetingsProvider);
    final settingsAsync = ref.watch(llmSettingsProvider);
    final notifier = ref.read(meetingsProvider.notifier);
    final llmSettings = settingsAsync.valueOrNull ?? const LlmSettings();

    // Ensure selected profile still exists in activeProfiles
    final activeProfiles = llmSettings.activeProfiles;
    if (_selectedProfileId != null &&
        !activeProfiles.any((p) => p.id == _selectedProfileId)) {
      _selectedProfileId = null;
    }

    return meetingsAsync.when(
      loading: () => const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      ),
      error: (err, _) => Scaffold(
        appBar: AppBar(),
        body: Center(child: Text('Lỗi: $err')),
      ),
      data: (list) {
        final meeting = list.where((m) => m.id == widget.meetingId).firstOrNull;
        if (meeting == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('Không tìm thấy cuộc họp')),
          );
        }

        final progress = notifier.progressOf(meeting.id);

        return Scaffold(
          appBar: AppBar(
            title: Text(meeting.title),
            actions: [
              IconButton(
                icon: const Icon(Icons.copy_outlined),
                tooltip: 'Sao chép nội dung',
                onPressed: () {
                  final content = _tabController.index == 1 &&
                          meeting.summaryMarkdown.isNotEmpty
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
                    await notifier.transcribeAndSummarize(
                      meeting,
                      autoSummarize: false,
                    );
                  } else if (value == 'retranscribe_auto') {
                    await notifier.transcribeAndSummarize(
                      meeting,
                      autoSummarize: false,
                      overrideLanguageMode: 'auto',
                    );
                  } else if (value == 'retranscribe_gemini') {
                    await notifier.transcribeAndSummarize(
                      meeting,
                      autoSummarize: false,
                      overrideLanguageMode: 'gemini_audio',
                    );
                  } else if (value == 'diarize') {
                    await notifier.diarizeOnly(
                      meeting,
                      autoSummarizeAfter: false,
                    );
                  } else if (value == 'resummarize') {
                    _tabController.animateTo(1);
                    await notifier.summarizeOnly(
                      meeting,
                      overrideProfileId: _selectedProfileId,
                    );
                  } else if (value == 'settings') {
                    await Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const SettingsScreen()),
                    );
                    ref.invalidate(llmSettingsProvider);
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
                    child: Text('Tách người nói theo giọng (sherpa-onnx)'),
                  ),
                  PopupMenuItem(
                    value: 'resummarize',
                    child: Text('Tạo lại tóm tắt AI'),
                  ),
                  PopupMenuItem(
                    value: 'settings',
                    child: Text('Cài đặt & Test Model AI'),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: Text('Xóa cuộc họp'),
                  ),
                ],
              ),
            ],
            bottom: TabBar(
              controller: _tabController,
              tabs: const [
                Tab(icon: Icon(Icons.forum_outlined), text: 'Bản ghi'),
                Tab(icon: Icon(Icons.summarize_outlined), text: 'Tóm tắt AI'),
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
                      'Đang phân tách người nói theo giọng nói (${((progress ?? 0) * 100).toStringAsFixed(0)}%)...',
                  value: progress,
                ),
              if (meeting.status == MeetingStatus.summarizing)
                const _ProgressBarBanner(
                  label: 'Đang gọi AI tạo biên bản cuộc họp (tự động fallback nếu lỗi)...',
                  value: null,
                ),
              if (meeting.errorMessage != null &&
                  meeting.errorMessage!.isNotEmpty)
                Container(
                  width: double.infinity,
                  color: Theme.of(context).colorScheme.errorContainer,
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    meeting.errorMessage!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onErrorContainer,
                      fontSize: 13,
                    ),
                  ),
                ),
              Expanded(
                child: TabBarView(
                  controller: _tabController,
                  children: [
                    _TranscriptMessageTab(
                      meeting: meeting,
                      activeProfiles: activeProfiles,
                      selectedProfileId: _selectedProfileId,
                      onProfileChanged: (id) =>
                          setState(() => _selectedProfileId = id),
                      onTriggerSummarize: () async {
                        _tabController.animateTo(1);
                        await notifier.summarizeOnly(
                          meeting,
                          overrideProfileId: _selectedProfileId,
                        );
                      },
                    ),
                    _SummaryTab(
                      meeting: meeting,
                      activeProfiles: activeProfiles,
                      selectedProfileId: _selectedProfileId,
                      onProfileChanged: (id) =>
                          setState(() => _selectedProfileId = id),
                      onSummarize: () => notifier.summarizeOnly(
                        meeting,
                        overrideProfileId: _selectedProfileId,
                      ),
                    ),
                    _MeetingChatTab(
                      meeting: meeting,
                      selectedProfileId: _selectedProfileId,
                    ),
                  ],
                ),
              ),
            ],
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

class _ProviderPickerRow extends StatelessWidget {
  const _ProviderPickerRow({
    required this.activeProfiles,
    required this.selectedProfileId,
    required this.onChanged,
  });

  final List<LlmProviderProfile> activeProfiles;
  final String? selectedProfileId;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    if (activeProfiles.isEmpty) {
      return OutlinedButton.icon(
        onPressed: () {
          Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const SettingsScreen()),
          );
        },
        icon: const Icon(Icons.key_outlined, size: 18),
        label: const Text('Cài đặt API Key AI'),
      );
    }

    return DropdownButtonFormField<String?>(
      key: ValueKey(selectedProfileId),
      initialValue: selectedProfileId,
      isExpanded: true,
      decoration: const InputDecoration(
        isDense: true,
        contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        border: OutlineInputBorder(),
        labelText: 'Model AI',
      ),
      items: [
        DropdownMenuItem<String?>(
          value: null,
          child: Text(
            'Tự động Fallback (${activeProfiles.length} provider)',
            overflow: TextOverflow.ellipsis,
          ),
        ),
        for (final p in activeProfiles)
          DropdownMenuItem<String?>(
            value: p.id,
            child: Text(
              '${p.name} • ${p.model}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: onChanged,
    );
  }
}

/// Tab 0 (Default): Displays the meeting transcript immediately as a clean chat/message thread
/// (auto-segmented offline by pauses/paragraphs, or upgraded to voice-based speakers via sherpa-onnx),
/// with an explicit "Tóm tắt bằng AI" button at the bottom.
class _TranscriptMessageTab extends ConsumerStatefulWidget {
  const _TranscriptMessageTab({
    required this.meeting,
    required this.activeProfiles,
    required this.selectedProfileId,
    required this.onProfileChanged,
    required this.onTriggerSummarize,
  });

  final Meeting meeting;
  final List<LlmProviderProfile> activeProfiles;
  final String? selectedProfileId;
  final ValueChanged<String?> onProfileChanged;
  final VoidCallback onTriggerSummarize;

  @override
  ConsumerState<_TranscriptMessageTab> createState() =>
      _TranscriptMessageTabState();
}

class _TranscriptMessageTabState extends ConsumerState<_TranscriptMessageTab> {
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
  bool _isPlaying = false;
  AudioLevelStats? _audioStats;

  @override
  void initState() {
    super.initState();
    _loadAudioStats();
  }

  @override
  void dispose() {
    if (_isPlaying) {
      ref.read(recorderServiceProvider).stopAudioPlayback();
    }
    super.dispose();
  }

  Future<void> _loadAudioStats() async {
    if (widget.meeting.chunkPaths.isEmpty) return;
    try {
      final stats =
          await SpeechDenoiserService.measureStats(widget.meeting.chunkPaths);
      if (mounted) setState(() => _audioStats = stats);
    } catch (_) {}
  }

  Future<void> _togglePlayback() async {
    final svc = ref.read(recorderServiceProvider);
    if (_isPlaying) {
      await svc.stopAudioPlayback();
      if (mounted) setState(() => _isPlaying = false);
      return;
    }
    final ok = await svc.playAudioFiles(widget.meeting.chunkPaths);
    if (mounted) {
      setState(() => _isPlaying = ok);
      if (!ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Không phát được file ghi âm trên thiết bị này.')),
        );
      }
    }
  }

  int _speakerIndex(String speakerId) {
    final m = RegExp(r'(\d+)$').firstMatch(speakerId);
    return m != null ? int.parse(m.group(1)!) : speakerId.hashCode.abs();
  }

  Color _colorForSpeaker(String speakerId) {
    return _speakerColors[_speakerIndex(speakerId) % _speakerColors.length];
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
        }
        return;
      }
      if (mounted) setState(() => _downloadingDiar = false);
    }

    if (!await mgr.isDiarizationReady()) return;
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

  Future<void> _showBubbleSpeakerSheet(
    int turnIndex,
    String currentSpeakerId,
    List<String> allSpeakerIds,
  ) async {
    final m = widget.meeting;
    final nextSpeakerIdx = allSpeakerIds.isEmpty
        ? 0
        : allSpeakerIds.map(_speakerIndex).reduce((a, b) => a > b ? a : b) + 1;
    final newSpeakerId = 'speaker_$nextSpeakerIdx';

    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Đoạn hội thoại #${turnIndex + 1} (${m.displaySpeakerName(currentSpeakerId)})',
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              const Text(
                'Gán đoạn tin nhắn này cho người nói:',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final spk in allSpeakerIds)
                    ChoiceChip(
                      selected: spk == currentSpeakerId,
                      avatar: CircleAvatar(
                        backgroundColor: _colorForSpeaker(spk),
                        radius: 8,
                      ),
                      label: Text(m.displaySpeakerName(spk)),
                      onSelected: (_) async {
                        Navigator.pop(ctx);
                        await ref
                            .read(meetingsProvider.notifier)
                            .reassignTurnSpeaker(m, turnIndex, spk);
                      },
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.person_add_alt_1, size: 16),
                    label: Text('+ ${m.displaySpeakerName(newSpeakerId)}'),
                    onPressed: () async {
                      Navigator.pop(ctx);
                      await ref
                          .read(meetingsProvider.notifier)
                          .reassignTurnSpeaker(m, turnIndex, newSpeakerId);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Divider(),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.edit_outlined),
                title: Text(
                  'Đổi tên toàn bộ "${m.displaySpeakerName(currentSpeakerId)}"',
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _showRenameDialog(currentSpeakerId);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.meeting;

    if (m.transcriptText.isEmpty && m.words.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.hearing_outlined, size: 48),
              const SizedBox(height: 10),
              Text(
                'Đã lưu ${m.chunkPaths.length} đoạn ghi âm WAV 16 kHz.',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (_audioStats != null) ...[
                const SizedBox(height: 6),
                Text(
                  'Âm lượng thu được: ${_audioStats!.qualityHint}',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              if (m.chunkPaths.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: _togglePlayback,
                  icon: Icon(_isPlaying ? Icons.stop : Icons.play_arrow),
                  label: Text(
                    _isPlaying ? 'Dừng nghe lại' : 'Nghe lại file ghi âm gốc',
                  ),
                ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: m.chunkPaths.isEmpty ||
                        m.status == MeetingStatus.transcribing
                    ? null
                    : () => ref
                        .read(meetingsProvider.notifier)
                        .transcribeAndSummarize(
                          m,
                          autoSummarize: false,
                          ultraBoost: true,
                        ),
                icon: const Icon(Icons.graphic_eq),
                label: const Text('Khử ồn AI (GTCRN) & tách lại (+34 dB)'),
              ),
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: m.chunkPaths.isEmpty ||
                        m.status == MeetingStatus.transcribing
                    ? null
                    : () => ref
                        .read(meetingsProvider.notifier)
                        .transcribeAndSummarize(
                          m,
                          autoSummarize: false,
                          overrideLanguageMode: 'gemini_audio',
                        ),
                icon: const Icon(Icons.cloud_outlined),
                label: const Text('Tách bằng Gemini Audio (nghe giọng xa rất tốt)'),
              ),
            ],
          ),
        ),
      );
    }

    final turns = m.turns;
    final uniqueSpeakers = turns.map((t) => t.speakerId).toSet().toList()
      ..sort((a, b) => _speakerIndex(a).compareTo(_speakerIndex(b)));

    return Column(
      children: [
        // Top speaker bar + voice diarization upgrade chip
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    m.hasVoiceDiarization
                        ? Icons.record_voice_over
                        : Icons.chat_outlined,
                    size: 16,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      m.hasVoiceDiarization
                          ? 'Đã tách theo giọng nói (sherpa-onnx)'
                          : 'Tách đoạn hội thoại local theo nhịp ngắt',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (m.chunkPaths.isNotEmpty)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: _isPlaying ? 'Dừng nghe' : 'Nghe lại ghi âm',
                      icon: Icon(
                        _isPlaying ? Icons.stop_circle_outlined : Icons.play_circle_outline,
                        size: 20,
                      ),
                      onPressed: _togglePlayback,
                    ),
                  if (!m.hasVoiceDiarization && m.chunkPaths.isNotEmpty)
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: (_downloadingDiar ||
                              m.status == MeetingStatus.diarizing)
                          ? null
                          : _downloadAndDiarize,
                      icon: const Icon(Icons.groups_outlined, size: 16),
                      label: Text(
                        _downloadingDiar ? 'Đang tải...' : 'Tách theo giọng',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
              if (_downloadingDiar && _downloadProgress != null) ...[
                const SizedBox(height: 4),
                LinearProgressIndicator(value: _downloadProgress!.fraction),
                Text(
                  _downloadProgress!.label,
                  style: const TextStyle(fontSize: 11),
                ),
              ],
              const SizedBox(height: 4),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final spk in uniqueSpeakers) ...[
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          visualDensity: VisualDensity.compact,
                          avatar: CircleAvatar(
                            backgroundColor: _colorForSpeaker(spk),
                            radius: 7,
                          ),
                          label: Text(
                            m.displaySpeakerName(spk),
                            style: const TextStyle(fontSize: 12),
                          ),
                          onPressed: () => _showRenameDialog(spk),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),

        // Chat/Message bubble list
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            itemCount: turns.length,
            itemBuilder: (context, idx) {
              final turn = turns[idx];
              final spkIdx = _speakerIndex(turn.speakerId);
              final color = _colorForSpeaker(turn.speakerId);
              final alignRight = spkIdx % 2 == 1;

              return Align(
                alignment:
                    alignRight ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.of(context).size.width * 0.88,
                  ),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.only(
                      topLeft: const Radius.circular(14),
                      topRight: const Radius.circular(14),
                      bottomLeft: Radius.circular(alignRight ? 14 : 4),
                      bottomRight: Radius.circular(alignRight ? 4 : 14),
                    ),
                    border: Border.all(color: color.withValues(alpha: 0.30)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => _showBubbleSpeakerSheet(
                              idx,
                              turn.speakerId,
                              uniqueSpeakers,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                CircleAvatar(
                                  radius: 8,
                                  backgroundColor: color,
                                  child: Text(
                                    '${spkIdx + 1}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  m.displaySpeakerName(turn.speakerId),
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13,
                                    color: color,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(Icons.edit_outlined,
                                    size: 13, color: color),
                              ],
                            ),
                          ),
                          const Spacer(),
                          Text(
                            _fmtSec(turn.start.round()),
                            style: TextStyle(
                              fontSize: 11,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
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
                ),
              );
            },
          ),
        ),

        // Sticky bottom bar: choose AI provider + 1-tap "Tóm tắt bằng AI" button
        SafeArea(
          top: false,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              border: Border(
                top: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _ProviderPickerRow(
                    activeProfiles: widget.activeProfiles,
                    selectedProfileId: widget.selectedProfileId,
                    onChanged: widget.onProfileChanged,
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: (m.status == MeetingStatus.summarizing ||
                          m.status == MeetingStatus.transcribing)
                      ? null
                      : widget.onTriggerSummarize,
                  icon: const Icon(Icons.auto_awesome, size: 18),
                  label: Text(
                    m.summaryMarkdown.isEmpty ? 'Tóm tắt AI' : 'Tóm tắt lại',
                  ),
                ),
              ],
            ),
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

class _SummaryTab extends StatelessWidget {
  const _SummaryTab({
    required this.meeting,
    required this.activeProfiles,
    required this.selectedProfileId,
    required this.onProfileChanged,
    required this.onSummarize,
  });

  final Meeting meeting;
  final List<LlmProviderProfile> activeProfiles;
  final String? selectedProfileId;
  final ValueChanged<String?> onProfileChanged;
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
                'Chưa tạo bản tóm tắt AI cho cuộc họp này.\nBạn có thể xem và chỉnh tên người nói ở tab Bản ghi trước khi tóm tắt.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: 280,
                child: _ProviderPickerRow(
                  activeProfiles: activeProfiles,
                  selectedProfileId: selectedProfileId,
                  onChanged: onProfileChanged,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: (meeting.transcriptText.isEmpty &&
                            meeting.words.isEmpty) ||
                        meeting.status == MeetingStatus.summarizing
                    ? null
                    : onSummarize,
                icon: const Icon(Icons.auto_awesome),
                label: const Text('Tóm tắt bằng AI'),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      children: [
        if (meeting.summaryModelUsed.isNotEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Row(
              children: [
                const Icon(Icons.auto_awesome, size: 15),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Tạo bởi: ${meeting.summaryModelUsed}',
                    style: const TextStyle(fontSize: 12),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: meeting.status == MeetingStatus.summarizing
                      ? null
                      : onSummarize,
                  child: const Text('Tóm tắt lại'),
                ),
              ],
            ),
          ),
        Expanded(
          child: Markdown(
            data: meeting.summaryMarkdown,
            selectable: true,
            padding: const EdgeInsets.all(16),
          ),
        ),
      ],
    );
  }
}

class _MeetingChatTab extends ConsumerStatefulWidget {
  const _MeetingChatTab({
    required this.meeting,
    required this.selectedProfileId,
  });

  final Meeting meeting;
  final String? selectedProfileId;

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
        .sendQuestion(
          widget.meeting,
          q,
          overrideProfileId: widget.selectedProfileId,
        );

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
    if (m.transcriptText.trim().isEmpty && m.words.isEmpty) {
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
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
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
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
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
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      MarkdownBody(
                                        data: msg.content,
                                        selectable: true,
                                      ),
                                      Align(
                                        alignment: Alignment.centerRight,
                                        child: IconButton(
                                          visualDensity: VisualDensity.compact,
                                          icon:
                                              const Icon(Icons.copy, size: 16),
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
