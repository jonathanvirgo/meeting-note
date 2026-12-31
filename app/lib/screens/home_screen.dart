import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/meeting.dart';
import '../providers/meeting_providers.dart';
import '../services/app_update_service.dart';
import '../services/model_manager_service.dart';
import '../widgets/update_dialog.dart';
import 'meeting_detail_screen.dart';
import 'recording_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  bool _modelReady = false;
  bool _downloading = false;
  ModelDownloadProgress? _downloadProgress;
  String? _downloadError;
  AppUpdateInfo? _pendingApkUpdate;
  bool _otaRestartRequired = false;

  @override
  void initState() {
    super.initState();
    _checkModel();
    _checkUpdatesSilently();
  }

  Future<void> _checkUpdatesSilently() async {
    try {
      final res = await ref.read(appUpdateServiceProvider).checkForUpdates();
      if (!mounted) return;
      if (res.otaRestartRequired || res.hasApkUpdate) {
        setState(() {
          _otaRestartRequired = res.otaRestartRequired;
          _pendingApkUpdate = res.apkUpdate;
        });
      }
    } catch (_) {
      // Never disturb launch if offline
    }
  }

  Future<void> _checkModel() async {
    final ready = await ref.read(modelManagerProvider).isReady();
    if (mounted) setState(() => _modelReady = ready);
  }

  Future<void> _startDownload() async {
    setState(() {
      _downloading = true;
      _downloadError = null;
    });
    try {
      await for (final p in ref.read(modelManagerProvider).ensureDownloaded()) {
        if (mounted) setState(() => _downloadProgress = p);
      }
      if (mounted) {
        setState(() {
          _modelReady = true;
          _downloading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _downloading = false;
          _downloadError = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final meetingsAsync = ref.watch(meetingsProvider);
    final dateFmt = DateFormat('dd/MM/yyyy HH:mm');

    return Scaffold(
      appBar: AppBar(
        title: const Text('Biên bản họp AI'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Cài đặt LLM & Model',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SettingsScreen()),
              );
            },
          ),
        ],
      ),
      body: Column(
        children: [
          if (_otaRestartRequired) _buildOtaBanner(context),
          if (_pendingApkUpdate != null) _buildApkUpdateBanner(context),
          if (!_modelReady) _buildModelBanner(context),
          Expanded(
            child: meetingsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Center(child: Text('Lỗi tải dữ liệu: $err')),
              data: (meetings) {
                if (meetings.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.mic_none_rounded,
                            size: 64,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'Chưa có cuộc họp nào',
                            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Nhấn "Ghi âm cuộc họp" để bắt đầu. Bạn có thể đặt điện thoại lên bàn và tắt màn hình trong lúc họp.',
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: meetings.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final m = meetings[index];
                    return Card(
                      child: ListTile(
                        title: Text(
                          m.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          '${dateFmt.format(m.createdAt)}  •  ${_fmtDuration(m.durationSeconds)}  •  ${_statusLabel(m.status)}',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => MeetingDetailScreen(meetingId: m.id),
                            ),
                          );
                        },
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final createdId = await Navigator.of(context).push<String>(
            MaterialPageRoute(builder: (_) => const RecordingScreen()),
          );
          if (createdId != null && context.mounted) {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => MeetingDetailScreen(meetingId: createdId),
              ),
            );
          }
        },
        icon: const Icon(Icons.fiber_manual_record),
        label: const Text('Ghi âm cuộc họp'),
      ),
    );
  }

  Widget _buildOtaBanner(BuildContext context) {
    return MaterialBanner(
      backgroundColor: Theme.of(context).colorScheme.tertiaryContainer,
      leading: const Icon(Icons.auto_awesome),
      content: const Text(
        'Đã tải bản vá OTA mới — Đóng và mở lại ứng dụng để áp dụng ngay (không cần cài APK).',
        style: TextStyle(fontSize: 13),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(() => _otaRestartRequired = false),
          child: const Text('Đã hiểu'),
        ),
      ],
    );
  }

  Widget _buildApkUpdateBanner(BuildContext context) {
    final info = _pendingApkUpdate!;
    return MaterialBanner(
      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
      leading: const Icon(Icons.system_update_outlined),
      content: Text(
        'Có phiên bản mới v${info.versionName} (build ${info.buildNumber}) — Cập nhật trực tiếp không mất dữ liệu.',
        style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 13),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(() => _pendingApkUpdate = null),
          child: const Text('Để sau'),
        ),
        FilledButton.tonal(
          onPressed: () => showInAppUpdateDialog(
            context,
            updateService: ref.read(appUpdateServiceProvider),
            info: info,
          ),
          child: const Text('Cập nhật'),
        ),
      ],
    );
  }

  Widget _buildModelBanner(BuildContext context) {
    return MaterialBanner(
      backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
      leading: const Icon(Icons.download_for_offline_outlined),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Cần tải model nhận dạng tiếng Việt offline (~39 MB)',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          if (_downloading && _downloadProgress != null) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(value: _downloadProgress!.fraction),
            const SizedBox(height: 4),
            Text(_downloadProgress!.label, style: const TextStyle(fontSize: 12)),
          ],
          if (_downloadError != null)
            Text(
              'Lỗi tải: $_downloadError',
              style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _downloading ? null : _startDownload,
          child: Text(_downloading ? 'Đang tải...' : 'Tải ngay'),
        ),
      ],
    );
  }

  String _fmtDuration(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    if (m >= 60) {
      final h = m ~/ 60;
      final rm = m % 60;
      return '${h}g ${rm}p';
    }
    return '${m}p ${s.toString().padLeft(2, '0')}s';
  }

  String _statusLabel(MeetingStatus status) => switch (status) {
        MeetingStatus.recording => 'Đang ghi',
        MeetingStatus.recorded => 'Chưa tách chữ',
        MeetingStatus.transcribing => 'Đang tách chữ...',
        MeetingStatus.diarizing => 'Đang tách người nói...',
        MeetingStatus.transcribed => 'Đã tách chữ',
        MeetingStatus.summarizing => 'Đang tóm tắt AI...',
        MeetingStatus.completed => 'Hoàn tất',
        MeetingStatus.failed => 'Có lỗi',
      };
}
