import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/meeting.dart';
import '../providers/meeting_providers.dart';
import '../services/app_update_service.dart';
import '../services/llm_summarizer_service.dart';
import '../services/model_manager_service.dart';
import '../widgets/update_dialog.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _promptHintCtrl = TextEditingController();
  List<LlmProviderProfile> _profiles = [];
  bool _initialized = false;

  final Map<String, LlmTestResult> _testResults = {};
  final Set<String> _testingIds = {};

  Map<String, String> _installedLangs = const {};
  bool _diarReady = false;
  int _diarBytes = 0;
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

  @override
  void dispose() {
    _promptHintCtrl.dispose();
    super.dispose();
  }

  void _syncFrom(LlmSettings s) {
    if (_initialized) return;
    _initialized = true;
    _profiles = List<LlmProviderProfile>.from(s.profiles);
    _promptHintCtrl.text = s.customPromptHint;
  }

  Future<void> _persistLlmSettings({bool showToast = false}) async {
    final next = LlmSettings(
      profiles: _profiles,
      customPromptHint: _promptHintCtrl.text.trim(),
    );
    await ref.read(llmSettingsProvider.notifier).save(next);
    if (showToast && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã lưu cài đặt AI')),
      );
    }
  }

  Future<void> _testSingleProvider(LlmProviderProfile profile) async {
    setState(() => _testingIds.add(profile.id));
    final res = await ref.read(llmServiceProvider).testProvider(profile);
    if (mounted) {
      setState(() {
        _testingIds.remove(profile.id);
        _testResults[profile.id] = res;
      });
    }
  }

  Future<void> _openProviderEditor({LlmProviderProfile? existing}) async {
    final edited = await showModalBottomSheet<LlmProviderProfile>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _ProviderEditorSheet(
        existing: existing,
        llmService: ref.read(llmServiceProvider),
      ),
    );
    if (edited == null) return;

    setState(() {
      final idx = _profiles.indexWhere((p) => p.id == edited.id);
      if (idx >= 0) {
        _profiles[idx] = edited;
      } else {
        _profiles.add(edited);
      }
      _testResults.remove(edited.id);
    });
    await _persistLlmSettings(showToast: true);
  }

  Future<void> _moveProfile(int index, int delta) async {
    final target = index + delta;
    if (target < 0 || target >= _profiles.length) return;
    setState(() {
      final item = _profiles.removeAt(index);
      _profiles.insert(target, item);
    });
    await _persistLlmSettings();
  }

  Future<void> _toggleProfile(int index, bool enabled) async {
    setState(() {
      _profiles[index] = _profiles[index].copyWith(enabled: enabled);
    });
    await _persistLlmSettings();
  }

  Future<void> _deleteProfile(int index) async {
    final removed = _profiles[index];
    setState(() {
      _profiles.removeAt(index);
      _testResults.remove(removed.id);
    });
    await _persistLlmSettings();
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
      final res = await svc.checkForUpdates(rethrowErrors: true);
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
      if (mounted) {
        setState(() => _updateStatusMsg = 'Lỗi kiểm tra cập nhật: $e');
      }
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _refreshModels() async {
    final mgr = ref.read(modelManagerProvider);
    final langs = await mgr.installedLanguageModelPaths();
    final diar = await mgr.isDiarizationReady();
    final diarBytes = await mgr.diarizationInstalledBytes();
    if (mounted) {
      setState(() {
        _installedLangs = langs;
        _diarReady = diar;
        _diarBytes = diarBytes;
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
    setState(() {
      _downloadingDiar = true;
      _diarProgress = null;
    });
    try {
      await for (final p
          in ref.read(modelManagerProvider).ensureDiarizationDownloaded()) {
        if (mounted) setState(() => _diarProgress = p);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi tải model phân tách người nói: $e')),
        );
      }
    } finally {
      await _refreshModels();
      if (mounted) setState(() => _downloadingDiar = false);
    }
  }

  Future<void> _resetAndRedownloadDiarization() async {
    await ref.read(modelManagerProvider).clearDiarizationModels();
    await _refreshModels();
    await _downloadDiarization();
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
              // --- SECTION 1: MULTI-PROVIDER LLM & FALLBACK CHAIN ---
              Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Nhà cung cấp AI & Fallback',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Ưu tiên từ trên xuống. Nếu #1 lỗi/hết quota, tự động chuyển sang #2, #3...',
                          style: TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => _openProviderEditor(),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Thêm'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_profiles.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'Chưa có nhà cung cấp AI nào. Bấm "+ Thêm" để cấu hình Gemini, OpenRouter, DeepSeek, Cerebras, Groq, Vercel, xAI, NVIDIA NIM, MiniMax hoặc Cloudflare Workers AI.',
                    ),
                  ),
                )
              else
                for (var i = 0; i < _profiles.length; i++)
                  _buildProviderCard(i, _profiles[i]),
              const SizedBox(height: 12),
              TextField(
                controller: _promptHintCtrl,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: 'Yêu cầu tóm tắt bổ sung (tuỳ chọn)',
                  hintText: 'VD: Luôn tách rõ phần kỹ thuật và kinh doanh...',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.save_outlined),
                    tooltip: 'Lưu ghi chú prompt',
                    onPressed: () => _persistLlmSettings(showToast: true),
                  ),
                ),
              ),

              const SizedBox(height: 24),
              // --- SECTION 2: OFFLINE LANGUAGE PACKS ---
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
              // --- SECTION 3: OFFLINE SPEAKER DIARIZATION ---
              const Text(
                'Phân tách người nói theo giọng nói (Offline)',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: Icon(
                    _diarReady ? Icons.check_circle : Icons.groups_outlined,
                    color: _diarReady ? Colors.green : null,
                  ),
                  title: const Text('sherpa-onnx Pyannote + 3D-Speaker (~45 MB)'),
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
                              ? 'Đã tải hợp lệ (${(_diarBytes / (1024 * 1024)).toStringAsFixed(1)} MB) — Tự động tách Người nói 1, 2...'
                              : 'Chưa tải — Bật để tách người nói theo chất giọng (khi chưa tải app vẫn tự tách đoạn theo nhịp ngắt)',
                        ),
                  trailing: _diarReady
                      ? IconButton(
                          icon: const Icon(Icons.refresh),
                          tooltip: 'Xóa và tải lại model',
                          onPressed: _downloadingDiar
                              ? null
                              : _resetAndRedownloadDiarization,
                        )
                      : TextButton(
                          onPressed:
                              _downloadingDiar ? null : _downloadDiarization,
                          child: Text(_downloadingDiar ? 'Đang tải...' : 'Tải'),
                        ),
                ),
              ),

              const SizedBox(height: 24),
              // --- SECTION 4: APP VERSION & UPDATER ---
              const Text(
                'Phiên bản & Cập nhật ứng dụng',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.system_update_alt_outlined),
                  title:
                      Text(_versionInfo?.displayLabel ?? 'Đang đọc phiên bản...'),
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

  Widget _buildProviderCard(int index, LlmProviderProfile p) {
    final testing = _testingIds.contains(p.id);
    final testRes = _testResults[p.id];
    final roleLabel = index == 0 ? '#1 Chính' : '#${index + 1} Fallback';

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: index == 0
                        ? Theme.of(context).colorScheme.primaryContainer
                        : Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    roleLabel,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    p.name,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Switch(
                  value: p.enabled,
                  onChanged: (v) => _toggleProfile(index, v),
                ),
              ],
            ),
            Text(
              'Model: ${p.model}',
              style: const TextStyle(fontSize: 13),
            ),
            Text(
              p.isConfigured
                  ? 'API Key: ••••••${p.apiKey.length > 4 ? p.apiKey.substring(p.apiKey.length - 4) : ""}'
                  : '⚠️ Chưa nhập đủ API Key / Account ID',
              style: TextStyle(
                fontSize: 12,
                color: p.isConfigured
                    ? Theme.of(context).colorScheme.onSurfaceVariant
                    : Theme.of(context).colorScheme.error,
              ),
            ),
            if (testRes != null) ...[
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: testRes.ok
                      ? Colors.green.withValues(alpha: 0.14)
                      : Theme.of(context).colorScheme.errorContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  testRes.ok
                      ? '✅ OK (${testRes.latencyMs} ms): ${testRes.reply}'
                      : '❌ Lỗi (${testRes.latencyMs} ms): ${testRes.error}',
                  style: TextStyle(
                    fontSize: 12,
                    color: testRes.ok
                        ? Colors.green.shade800
                        : Theme.of(context).colorScheme.onErrorContainer,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 6),
            Row(
              children: [
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: testing ? null : () => _testSingleProvider(p),
                  icon: testing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.bolt, size: 16),
                  label: Text(testing ? 'Đang test...' : 'Test'),
                ),
                const SizedBox(width: 6),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => _openProviderEditor(existing: p),
                  child: const Text('Sửa'),
                ),
                const Spacer(),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Ưu tiên cao hơn',
                  icon: const Icon(Icons.arrow_upward, size: 18),
                  onPressed: index == 0 ? null : () => _moveProfile(index, -1),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Ưu tiên thấp hơn',
                  icon: const Icon(Icons.arrow_downward, size: 18),
                  onPressed: index == _profiles.length - 1
                      ? null
                      : () => _moveProfile(index, 1),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Xóa provider',
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: () => _deleteProfile(index),
                ),
              ],
            ),
          ],
        ),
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
                Text(_langProgress!.label,
                    style: const TextStyle(fontSize: 12)),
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

/// Modal editor to add/edit any of the 11 supported LLM providers and test connection live.
class _ProviderEditorSheet extends StatefulWidget {
  const _ProviderEditorSheet({
    this.existing,
    required this.llmService,
  });

  final LlmProviderProfile? existing;
  final LlmSummarizerService llmService;

  @override
  State<_ProviderEditorSheet> createState() => _ProviderEditorSheetState();
}

class _ProviderEditorSheetState extends State<_ProviderEditorSheet> {
  late LlmProviderPreset _preset;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _apiKeyCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _baseUrlCtrl;
  late final TextEditingController _accountIdCtrl;
  bool _obscureKey = true;
  bool _testing = false;
  LlmTestResult? _testResult;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _preset = e?.preset ?? LlmProviderPreset.gemini;
    _nameCtrl = TextEditingController(text: e?.name ?? _preset.label);
    _apiKeyCtrl = TextEditingController(text: e?.apiKey ?? '');
    _modelCtrl = TextEditingController(text: e?.model ?? _preset.defaultModel);
    _baseUrlCtrl =
        TextEditingController(text: e?.baseUrl ?? _preset.defaultBaseUrl);
    _accountIdCtrl = TextEditingController(text: e?.accountId ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _apiKeyCtrl.dispose();
    _modelCtrl.dispose();
    _baseUrlCtrl.dispose();
    _accountIdCtrl.dispose();
    super.dispose();
  }

  void _selectPreset(LlmProviderPreset preset) {
    setState(() {
      _preset = preset;
      _nameCtrl.text = preset.label;
      _modelCtrl.text = preset.defaultModel;
      _baseUrlCtrl.text = preset.defaultBaseUrl;
      _testResult = null;
    });
  }

  LlmProviderProfile _buildDraft() {
    return LlmProviderProfile(
      id: widget.existing?.id ?? const Uuid().v4(),
      preset: _preset,
      name: _nameCtrl.text.trim().isEmpty ? _preset.label : _nameCtrl.text.trim(),
      apiKey: _apiKeyCtrl.text.trim(),
      model: _modelCtrl.text.trim(),
      baseUrl: _baseUrlCtrl.text.trim(),
      accountId: _accountIdCtrl.text.trim(),
      enabled: widget.existing?.enabled ?? true,
    );
  }

  Future<void> _runTest() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final res = await widget.llmService.testProvider(_buildDraft());
    if (mounted) {
      setState(() {
        _testing = false;
        _testResult = res;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, bottomInset + 16),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.existing == null
                  ? 'Thêm nhà cung cấp AI'
                  : 'Chỉnh sửa ${_preset.label}',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<LlmProviderPreset>(
              initialValue: _preset,
              decoration: const InputDecoration(
                labelText: 'Chọn Provider',
                border: OutlineInputBorder(),
              ),
              items: [
                for (final preset in LlmProviderPreset.values)
                  DropdownMenuItem(
                    value: preset,
                    child: Text(preset.label),
                  ),
              ],
              onChanged: (v) {
                if (v != null) _selectPreset(v);
              },
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: 'Tên hiển thị',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _apiKeyCtrl,
              obscureText: _obscureKey,
              decoration: InputDecoration(
                labelText: _preset == LlmProviderPreset.cloudflare
                    ? 'Cloudflare API Token (Workers AI)'
                    : 'API Key',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureKey ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () => setState(() => _obscureKey = !_obscureKey),
                ),
              ),
            ),
            if (_preset.needsAccountId) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _accountIdCtrl,
                decoration: const InputDecoration(
                  labelText: 'Cloudflare Account ID',
                  hintText: 'Lấy trong Cloudflare Dashboard → Workers AI',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _modelCtrl,
              decoration: const InputDecoration(
                labelText: 'Tên model',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final m in _preset.suggestedModels)
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(m, style: const TextStyle(fontSize: 11)),
                    onPressed: () => setState(() => _modelCtrl.text = m),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _baseUrlCtrl,
              decoration: const InputDecoration(
                labelText: 'Base URL',
                border: OutlineInputBorder(),
              ),
            ),
            if (_testResult != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _testResult!.ok
                      ? Colors.green.withValues(alpha: 0.14)
                      : Theme.of(context).colorScheme.errorContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _testResult!.ok
                      ? '✅ Kết nối thành công (${_testResult!.latencyMs} ms): ${_testResult!.reply}'
                      : '❌ Thất bại (${_testResult!.latencyMs} ms): ${_testResult!.error}',
                  style: TextStyle(
                    fontSize: 12,
                    color: _testResult!.ok
                        ? Colors.green.shade800
                        : Theme.of(context).colorScheme.onErrorContainer,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _testing ? null : _runTest,
                  icon: _testing
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.bolt),
                  label: Text(_testing ? 'Đang test...' : 'Test model'),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Hủy'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => Navigator.pop(context, _buildDraft()),
                  child: const Text('Lưu'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
