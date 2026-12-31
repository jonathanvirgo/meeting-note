import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/meeting.dart';
import '../providers/meeting_providers.dart';
import '../services/app_update_service.dart';
import '../services/model_manager_service.dart';
import '../widgets/update_dialog.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _apiKeyCtrl = TextEditingController();
  final _modelCtrl = TextEditingController();
  final _baseUrlCtrl = TextEditingController();
  final _promptHintCtrl = TextEditingController();
  LlmProviderType _provider = LlmProviderType.gemini;
  bool _initialized = false;
  bool _obscureKey = true;

  Map<String, String> _installedLangs = const {};
  bool _diarReady = false;
  bool _downloadingDiar = false;
  ModelDownloadProgress? _diarProgress;
  String? _downloadingLangCode;
  ModelDownloadProgress? _langProgress;
  AppVersionInfo? _versionInfo;
  bool _checkingUpdate = false;
  String? _updateStatusMsg;

  @override
  void initState() {
    super.initState();
    _refreshModels();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await ref.read(appUpdateServiceProvider).getCurrentVersion();
      if (mounted) setState(() => _versionInfo = info);
    } catch (_) {}
  }

  Future<void> _checkUpdateManually() async {
    setState(() {
      _checkingUpdate = true;
      _updateStatusMsg = null;
    });
    try {
      final svc = ref.read(appUpdateServiceProvider);
      final res = await svc.checkForUpdates();
      if (!mounted) return;
      setState(() => _versionInfo = res.currentVersion);
      if (res.hasApkUpdate) {
        await showInAppUpdateDialog(
          context,
          updateService: svc,
          info: res.apkUpdate!,
        );
      } else if (res.otaRestartRequired) {
        setState(() {
          _updateStatusMsg =
              'Đã tải bản vá OTA mới! Đóng và mở lại ứng dụng để áp dụng.';
        });
      } else {
        setState(() {
          _updateStatusMsg = 'Bạn đang dùng phiên bản mới nhất.';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _updateStatusMsg = 'Lỗi kiểm tra cập nhật: $e');
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _refreshModels() async {
    final mgr = ref.read(modelManagerProvider);
    final langs = await mgr.installedLanguageModelPaths();
    final diar = await mgr.isDiarizationReady();
    if (mounted) {
      setState(() {
        _installedLangs = langs;
        _diarReady = diar;
      });
    }
  }

  Future<void> _downloadLanguage(String code) async {
    setState(() {
      _downloadingLangCode = code;
      _langProgress = null;
    });
    try {
      await for (final p
          in ref.read(modelManagerProvider).downloadLanguagePack(code)) {
        if (mounted) setState(() => _langProgress = p);
      }
      await _refreshModels();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi tải gói ngôn ngữ $code: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _downloadingLangCode = null);
    }
  }

  Future<void> _downloadDiarization() async {
    setState(() => _downloadingDiar = true);
    try {
      await for (final p
          in ref.read(modelManagerProvider).ensureDiarizationDownloaded()) {
        if (mounted) setState(() => _diarProgress = p);
      }
      await _refreshModels();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi tải model phân tách người nói: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _downloadingDiar = false);
    }
  }

  @override
  void dispose() {
    _apiKeyCtrl.dispose();
    _modelCtrl.dispose();
    _baseUrlCtrl.dispose();
    _promptHintCtrl.dispose();
    super.dispose();
  }

  void _syncFrom(LlmSettings s) {
    if (_initialized) return;
    _initialized = true;
    _provider = s.provider;
    _apiKeyCtrl.text = s.apiKey;
    _modelCtrl.text = s.model;
    _baseUrlCtrl.text = s.baseUrl;
    _promptHintCtrl.text = s.customPromptHint;
  }

  Future<void> _save() async {
    final next = LlmSettings(
      provider: _provider,
      apiKey: _apiKeyCtrl.text.trim(),
      model: _modelCtrl.text.trim(),
      baseUrl: _baseUrlCtrl.text.trim(),
      customPromptHint: _promptHintCtrl.text.trim(),
    );
    await ref.read(llmSettingsProvider.notifier).save(next);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã lưu cài đặt LLM')),
      );
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(llmSettingsProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Cài đặt AI & Model Offline')),
      body: settingsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('Lỗi: $err')),
        data: (settings) {
          _syncFrom(settings);
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                'Gói ngôn ngữ ngoại tuyến (tinyasr + tinylid)',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              const Text(
                'Tải thêm tiếng Anh, Trung, Nhật, Hàn để họp quốc tế hoàn toàn offline.',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 8),
              Card(
                child: Column(
                  children: [
                    for (var i = 0;
                        i < ModelManagerService.supportedLanguages.length;
                        i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _buildLanguageTile(
                        ModelManagerService.supportedLanguages[i],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Phân tách người nói (Offline)',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: Icon(
                    _diarReady ? Icons.check_circle : Icons.groups_outlined,
                    color: _diarReady ? Colors.green : null,
                  ),
                  title: const Text('sherpa-onnx Pyannote + 3D-Speaker (~31 MB)'),
                  subtitle: _downloadingDiar && _diarProgress != null
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 4),
                            LinearProgressIndicator(
                              value: _diarProgress!.fraction,
                            ),
                            const SizedBox(height: 4),
                            Text(_diarProgress!.label),
                          ],
                        )
                      : Text(
                          _diarReady
                              ? 'Đã tải — Tự động tách Người nói 1, 2... & nhận diện ngôn ngữ từng lượt'
                              : 'Chưa tải — Bật để biết ai nói câu nào & tách ngôn ngữ theo từng người',
                        ),
                  trailing: _diarReady
                      ? null
                      : TextButton(
                          onPressed:
                              _downloadingDiar ? null : _downloadDiarization,
                          child: Text(_downloadingDiar ? 'Đang tải...' : 'Tải'),
                        ),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Nhà cung cấp LLM (BYOK — Tóm tắt, Hỏi đáp AI & Gemini Audio)',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              SegmentedButton<LlmProviderType>(
                segments: const [
                  ButtonSegment(
                    value: LlmProviderType.gemini,
                    label: Text('Gemini API'),
                  ),
                  ButtonSegment(
                    value: LlmProviderType.openAiCompatible,
                    label: Text('OpenAI / Compatible'),
                  ),
                ],
                selected: {_provider},
                onSelectionChanged: (selected) {
                  setState(() {
                    _provider = selected.first;
                    if (_provider == LlmProviderType.gemini &&
                        _modelCtrl.text.startsWith('gpt-')) {
                      _modelCtrl.text = 'gemini-2.5-flash';
                    } else if (_provider == LlmProviderType.openAiCompatible &&
                        _modelCtrl.text.startsWith('gemini-')) {
                      _modelCtrl.text = 'gpt-4o-mini';
                    }
                  });
                },
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _apiKeyCtrl,
                obscureText: _obscureKey,
                decoration: InputDecoration(
                  labelText: 'API Key',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureKey ? Icons.visibility : Icons.visibility_off,
                    ),
                    onPressed: () => setState(() => _obscureKey = !_obscureKey),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _modelCtrl,
                decoration: InputDecoration(
                  labelText: 'Tên model',
                  hintText: _provider == LlmProviderType.gemini
                      ? 'gemini-2.5-flash'
                      : 'gpt-4o-mini',
                  border: const OutlineInputBorder(),
                ),
              ),
              if (_provider == LlmProviderType.openAiCompatible) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _baseUrlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Base URL (OpenAI / OpenRouter / Ollama / Groq)',
                    hintText: 'https://api.openai.com/v1',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _promptHintCtrl,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Yêu cầu tóm tắt bổ sung (tuỳ chọn)',
                  hintText: 'VD: Luôn tách rõ phần kỹ thuật và phần kinh doanh...',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _save,
                icon: const Icon(Icons.save_outlined),
                label: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('Lưu cài đặt'),
                ),
              ),
              const SizedBox(height: 24),
              const Text(
                'Phiên bản & Cập nhật ứng dụng',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.system_update_alt_outlined),
                  title: Text(_versionInfo?.displayLabel ?? 'Đang đọc phiên bản...'),
                  subtitle: Text(
                    _updateStatusMsg ??
                        (_versionInfo?.shorebirdAvailable == true
                            ? 'OTA Shorebird đang bật + In-App Updater qua GitHub Releases'
                            : 'In-App Updater qua GitHub Releases (cập nhật đè không mất dữ liệu)'),
                  ),
                  trailing: TextButton(
                    onPressed: _checkingUpdate ? null : _checkUpdateManually,
                    child: Text(_checkingUpdate ? 'Đang kiểm...' : 'Kiểm tra'),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildLanguageTile(AsrLanguagePack pack) {
    final installed = _installedLangs.containsKey(pack.code);
    final downloadingThis = _downloadingLangCode == pack.code;
    return ListTile(
      leading: Icon(
        installed ? Icons.check_circle : Icons.translate,
        color: installed ? Colors.green : null,
      ),
      title: Text('${pack.label} (${pack.sizeHint})'),
      subtitle: downloadingThis && _langProgress != null
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 4),
                LinearProgressIndicator(value: _langProgress!.fraction),
                const SizedBox(height: 2),
                Text(_langProgress!.label, style: const TextStyle(fontSize: 12)),
              ],
            )
          : Text(installed ? 'Đã tải sẵn sàng' : 'Chưa tải'),
      trailing: installed
          ? null
          : TextButton(
              onPressed: _downloadingLangCode != null
                  ? null
                  : () => _downloadLanguage(pack.code),
              child: Text(downloadingThis ? 'Đang tải...' : 'Tải'),
            ),
    );
  }
}
