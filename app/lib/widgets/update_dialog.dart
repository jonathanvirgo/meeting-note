import 'package:flutter/material.dart';

import '../services/app_update_service.dart';

/// Shows an in-app download + SHA-256 verification + Android package installer dialog.
Future<void> showInAppUpdateDialog(
  BuildContext context, {
  required AppUpdateService updateService,
  required AppUpdateInfo info,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _InAppUpdateDialog(
      updateService: updateService,
      info: info,
    ),
  );
}

class _InAppUpdateDialog extends StatefulWidget {
  const _InAppUpdateDialog({
    required this.updateService,
    required this.info,
  });

  final AppUpdateService updateService;
  final AppUpdateInfo info;

  @override
  State<_InAppUpdateDialog> createState() => _InAppUpdateDialogState();
}

class _InAppUpdateDialogState extends State<_InAppUpdateDialog> {
  bool _downloading = false;
  double _progress = 0.0;
  String _status = '';
  String? _downloadedPath;
  String? _error;

  Future<void> _startUpdate() async {
    setState(() {
      _downloading = true;
      _error = null;
      _status = 'Đang kiểm tra quyền cài đặt...';
    });

    try {
      final allowed = await widget.updateService.canRequestPackageInstalls();
      if (!allowed) {
        setState(() {
          _downloading = false;
          _error =
              'Cần bật quyền "Cài đặt ứng dụng không rõ nguồn gốc" cho Meeting Note AI để cập nhật trực tiếp mà không mất dữ liệu.';
        });
        return;
      }

      if (_downloadedPath == null) {
        await for (final ev in widget.updateService.downloadAndVerifyApk(widget.info)) {
          if (!mounted) return;
          setState(() {
            _progress = ev.fraction;
            _status = ev.totalBytes > 0
                ? '${ev.statusLabel} (${(ev.receivedBytes / (1024 * 1024)).toStringAsFixed(1)} / ${(ev.totalBytes / (1024 * 1024)).toStringAsFixed(1)} MB)'
                : ev.statusLabel;
            if (ev.filePath != null) {
              _downloadedPath = ev.filePath;
            }
          });
        }
      }

      if (_downloadedPath != null) {
        await widget.updateService.installApk(_downloadedPath!);
        if (mounted) Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _downloading = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    return AlertDialog(
      title: Text('Có phiên bản mới v${info.versionName} (build ${info.buildNumber})'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Cập nhật trực tiếp trong ứng dụng — giữ nguyên toàn bộ cuộc họp, model offline và API Key.',
            style: TextStyle(fontSize: 13),
          ),
          if (info.releaseNotes.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              constraints: const BoxConstraints(maxHeight: 140),
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SingleChildScrollView(
                child: Text(
                  info.releaseNotes.trim(),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ],
          if (_downloading) ...[
            const SizedBox(height: 14),
            LinearProgressIndicator(value: _progress > 0 ? _progress : null),
            const SizedBox(height: 6),
            Text(_status, style: const TextStyle(fontSize: 12)),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 12,
              ),
            ),
          ],
        ],
      ),
      actions: [
        if (!_downloading)
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Để sau'),
          ),
        if (!_downloading && _error != null && _error!.contains('nguồn gốc'))
          FilledButton.tonal(
            onPressed: () => widget.updateService.openInstallSettings(),
            child: const Text('Mở Cài đặt quyền'),
          ),
        FilledButton(
          onPressed: _downloading ? null : _startUpdate,
          child: Text(_downloading ? 'Đang tải...' : 'Cập nhật ngay'),
        ),
      ],
    );
  }
}
