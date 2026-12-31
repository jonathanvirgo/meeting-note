import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../models/meeting.dart';

class LlmCallResult {
  const LlmCallResult({
    required this.text,
    required this.providerName,
    required this.modelUsed,
    this.fallbackNotes = const [],
  });

  final String text;
  final String providerName;
  final String modelUsed;
  final List<String> fallbackNotes;

  String get modelBadge => '$providerName • $modelUsed';
}

class LlmTestResult {
  const LlmTestResult({
    required this.ok,
    required this.latencyMs,
    this.reply = '',
    this.error = '',
  });

  final bool ok;
  final int latencyMs;
  final String reply;
  final String error;
}

class LlmSummarizerService {
  static const _storage = FlutterSecureStorage();
  static const _kProfilesJson = 'llm_profiles_v2';
  static const _kPreferredProfileId = 'llm_preferred_profile_id';
  static const _kPromptHint = 'llm_prompt_hint';

  // Legacy single-provider keys (auto-migrated on first load)
  static const _kLegacyProvider = 'llm_provider';
  static const _kLegacyApiKey = 'llm_api_key';
  static const _kLegacyModel = 'llm_model';
  static const _kLegacyBaseUrl = 'llm_base_url';

  Future<LlmSettings> loadSettings() async {
    final rawProfiles = await _storage.read(key: _kProfilesJson);
    final preferredId = await _storage.read(key: _kPreferredProfileId);
    final promptHint = (await _storage.read(key: _kPromptHint)) ?? '';

    if (rawProfiles != null && rawProfiles.trim().isNotEmpty) {
      try {
        final list = (jsonDecode(rawProfiles) as List<dynamic>)
            .cast<Map<String, dynamic>>()
            .map(LlmProviderProfile.fromJson)
            .toList();
        return LlmSettings(
          profiles: list,
          preferredProfileId:
              (preferredId == null || preferredId.isEmpty) ? null : preferredId,
          customPromptHint: promptHint,
        );
      } catch (_) {
        // Fall through to legacy migration / defaults
      }
    }

    // Migrate legacy single-provider settings if present
    final legacyKey = (await _storage.read(key: _kLegacyApiKey)) ?? '';
    final legacyProv = await _storage.read(key: _kLegacyProvider);
    final legacyModel = await _storage.read(key: _kLegacyModel);
    final legacyBaseUrl = await _storage.read(key: _kLegacyBaseUrl);

    if (legacyKey.trim().isNotEmpty) {
      final isGemini = legacyProv == null || legacyProv == 'gemini';
      final preset =
          isGemini ? LlmProviderPreset.gemini : LlmProviderPreset.openaiCustom;
      var migratedModel = (legacyModel ?? '').trim();
      if (migratedModel.isEmpty || migratedModel == 'gemini-2.5-flash') {
        migratedModel = preset.defaultModel;
      }
      final migrated = LlmProviderProfile(
        id: 'migrated_${preset.name}',
        preset: preset,
        name: preset.label,
        apiKey: legacyKey.trim(),
        model: migratedModel,
        baseUrl: (legacyBaseUrl == null || legacyBaseUrl.trim().isEmpty)
            ? preset.defaultBaseUrl
            : legacyBaseUrl.trim(),
      );
      final settings = LlmSettings(
        profiles: [migrated],
        customPromptHint: promptHint,
      );
      await saveSettings(settings);
      return settings;
    }

    // Default starter template (Gemini unconfigured)
    return LlmSettings(
      profiles: [
        LlmProviderProfile.fromPreset(
          LlmProviderPreset.gemini,
          id: 'default_gemini',
        ),
      ],
      customPromptHint: promptHint,
    );
  }

  Future<void> saveSettings(LlmSettings settings) async {
    await _storage.write(
      key: _kProfilesJson,
      value: jsonEncode(settings.profiles.map((p) => p.toJson()).toList()),
    );
    await _storage.write(
      key: _kPreferredProfileId,
      value: settings.preferredProfileId ?? '',
    );
    await _storage.write(
      key: _kPromptHint,
      value: settings.customPromptHint.trim(),
    );
  }

  /// Sends a lightweight connectivity & model check to a specific provider profile.
  Future<LlmTestResult> testProvider(LlmProviderProfile profile) async {
    if (!profile.isConfigured) {
      final missing = profile.preset.needsAccountId &&
              profile.accountId.trim().isEmpty &&
              profile.baseUrl.contains('{account_id}')
          ? 'Thiếu Cloudflare Account ID hoặc API Key.'
          : 'Thiếu API Key hoặc tên model.';
      return LlmTestResult(ok: false, latencyMs: 0, error: missing);
    }

    final sw = Stopwatch()..start();
    try {
      final reply = await _invokeProfile(
        profile: profile,
        systemPrompt: 'Reply concisely.',
        turns: const [
          {'role': 'user', 'text': 'Trả lời đúng 1 chữ: OK'},
        ],
        maxTokens: 24,
        timeout: const Duration(seconds: 20),
      );
      sw.stop();
      return LlmTestResult(
        ok: true,
        latencyMs: sw.elapsedMilliseconds,
        reply: reply.trim(),
      );
    } catch (e) {
      sw.stop();
      return LlmTestResult(
        ok: false,
        latencyMs: sw.elapsedMilliseconds,
        error: e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<LlmCallResult> summarizeMeeting({
    required Meeting meeting,
    required LlmSettings settings,
    String? overrideProfileId,
  }) async {
    final transcript = meeting.formattedTranscriptForLlm;
    if (transcript.trim().isEmpty) {
      throw StateError('Chưa có nội dung bản ghi chữ để tóm tắt.');
    }

    final prompt =
        _buildSummaryPrompt(meeting, transcript, settings.customPromptHint);
    return _executeWithFallback(
      settings: settings,
      overrideProfileId: overrideProfileId,
      systemPrompt:
          'Bạn là thư ký cuộc họp chuyên nghiệp, tóm tắt chính xác bằng tiếng Việt dựa hoàn toàn trên bản ghi cuộc họp.',
      turns: [
        {'role': 'user', 'text': prompt},
      ],
    );
  }

  /// Multi-turn Q&A grounded strictly in the meeting transcript (with speaker names & timestamps),
  /// summary, and user bookmarks, with automatic provider fallback.
  Future<LlmCallResult> chatWithMeeting({
    required Meeting meeting,
    required List<MeetingChatMessage> history,
    required String userMessage,
    required LlmSettings settings,
    String? overrideProfileId,
  }) async {
    final transcript = meeting.formattedTranscriptForLlm;
    if (transcript.trim().isEmpty) {
      throw StateError('Cuộc họp chưa có bản ghi chữ để hỏi đáp.');
    }

    final systemPrompt = _buildChatSystemPrompt(meeting, transcript);
    final recent =
        history.length > 12 ? history.sublist(history.length - 12) : history;
    final turns = <Map<String, String>>[
      for (final msg in recent)
        {'role': msg.isUser ? 'user' : 'assistant', 'text': msg.content},
      {'role': 'user', 'text': userMessage},
    ];

    return _executeWithFallback(
      settings: settings,
      overrideProfileId: overrideProfileId,
      systemPrompt: systemPrompt,
      turns: turns,
    );
  }

  /// Online multimodal fallback for heavily code-switched international meetings.
  /// Uses the first configured Google Gemini profile from [settings].
  Future<String> transcribeWithGeminiAudio({
    required Meeting meeting,
    required LlmSettings settings,
    void Function(double progress)? onProgress,
  }) async {
    final geminiProfile = settings.activeProfiles
        .where((p) => p.preset.isGeminiNative)
        .firstOrNull;
    if (geminiProfile == null) {
      throw StateError(
        'Chế độ Gemini Audio cần thêm và bật ít nhất 1 cấu hình Google Gemini trong Cài đặt.',
      );
    }
    if (meeting.chunkPaths.isEmpty) {
      throw StateError('Không có file ghi âm để gửi lên Gemini.');
    }

    final base = geminiProfile.effectiveBaseUrl;
    final uri = Uri.parse(
      '$base/models/${geminiProfile.model}:generateContent?key=${Uri.encodeQueryComponent(geminiProfile.apiKey)}',
    );

    final partsOut = <String>[];
    final total = meeting.chunkPaths.length;

    for (var i = 0; i < total; i++) {
      final file = File(meeting.chunkPaths[i]);
      if (!await file.exists()) continue;
      final audioBytes = await file.readAsBytes();
      final b64 = base64Encode(audioBytes);
      final chunkStartMin = i;

      final prompt = '''
Hãy nghe đoạn ghi âm cuộc họp này (bắt đầu khoảng phút thứ $chunkStartMin) và chép lại nguyên văn (verbatim transcript).
Yêu cầu:
- Giữ nguyên ngôn ngữ người nói sử dụng (nếu nói tiếng Việt ghi tiếng Việt, nói tiếng Anh/Nhật/Hàn/Trung giữ nguyên ngôn ngữ đó — không dịch).
- Phân tách các lượt người nói nếu có nhiều giọng (VD: `Người nói 1: ...`, `Người nói 2: ...`).
- Bối cảnh tên/từ khóa để nhận dạng chính xác: Tiêu đề "${meeting.title}", Người tham gia "${meeting.participants}", Từ khóa "${meeting.contextNotes}".
- Nếu đoạn chỉ có tiếng ồn/im lặng thì trả về chuỗi rỗng.
''';

      final resp = await http
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'contents': [
                {
                  'role': 'user',
                  'parts': [
                    {'text': prompt},
                    {
                      'inlineData': {
                        'mimeType': 'audio/wav',
                        'data': b64,
                      },
                    },
                  ],
                },
              ],
              'generationConfig': {'temperature': 0.1},
            }),
          )
          .timeout(const Duration(seconds: 90));

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception(
          'Gemini Audio lỗi đoạn ${i + 1}/$total (${resp.statusCode}): ${_compactError(resp.body)}',
        );
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final candidates = data['candidates'] as List<dynamic>?;
      if (candidates != null && candidates.isNotEmpty) {
        final parts =
            (candidates.first['content']?['parts'] as List<dynamic>?) ??
                const [];
        final text =
            parts.map((p) => (p['text'] as String?) ?? '').join('\n').trim();
        if (text.isNotEmpty) {
          partsOut.add('[${_fmtTime(chunkStartMin * 60)}]\n$text');
        }
      }
      onProgress?.call((i + 1) / total);
    }

    return partsOut.join('\n\n').trim();
  }

  Future<LlmCallResult> _executeWithFallback({
    required LlmSettings settings,
    required String systemPrompt,
    required List<Map<String, String>> turns,
    String? overrideProfileId,
  }) async {
    final chain = settings.resolveChain(overrideProfileId: overrideProfileId);
    if (chain.isEmpty) {
      throw StateError(
        'Chưa cấu hình nhà cung cấp AI nào. Vào Cài đặt → Thêm & Test nhà cung cấp AI (Gemini, Groq, OpenRouter, DeepSeek, Cloudflare...).',
      );
    }

    final failures = <String>[];
    for (final profile in chain) {
      try {
        final text = await _invokeProfile(
          profile: profile,
          systemPrompt: systemPrompt,
          turns: turns,
        );
        return LlmCallResult(
          text: text,
          providerName: profile.name,
          modelUsed: profile.model,
          fallbackNotes: failures,
        );
      } catch (e) {
        final clean = e.toString().replaceFirst('Exception: ', '');
        failures.add('${profile.name} (${profile.model}): $clean');
      }
    }

    throw Exception(
      'Tất cả ${chain.length} nhà cung cấp AI đều lỗi:\n• ${failures.join('\n• ')}',
    );
  }

  Future<String> _invokeProfile({
    required LlmProviderProfile profile,
    required String systemPrompt,
    required List<Map<String, String>> turns,
    int? maxTokens,
    Duration timeout = const Duration(seconds: 90),
  }) {
    if (profile.preset.isGeminiNative) {
      return _callGemini(
        profile: profile,
        systemPrompt: systemPrompt,
        turns: turns,
        maxTokens: maxTokens,
        timeout: timeout,
      );
    }
    return _callOpenAiCompatible(
      profile: profile,
      systemPrompt: systemPrompt,
      turns: turns,
      maxTokens: maxTokens,
      timeout: timeout,
    );
  }

  Future<String> _callGemini({
    required LlmProviderProfile profile,
    required String systemPrompt,
    required List<Map<String, String>> turns,
    int? maxTokens,
    required Duration timeout,
  }) async {
    final base = profile.effectiveBaseUrl;
    final uri = Uri.parse(
      '$base/models/${profile.model}:generateContent?key=${Uri.encodeQueryComponent(profile.apiKey)}',
    );
    final genCfg = <String, dynamic>{'temperature': 0.2};
    if (maxTokens != null) genCfg['maxOutputTokens'] = maxTokens;

    final resp = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'systemInstruction': {
              'parts': [
                {'text': systemPrompt},
              ],
            },
            'contents': [
              for (final t in turns)
                {
                  'role': t['role'] == 'assistant' ? 'model' : 'user',
                  'parts': [
                    {'text': t['text'] ?? ''},
                  ],
                },
            ],
            'generationConfig': genCfg,
          }),
        )
        .timeout(timeout);

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw Exception('HTTP ${resp.statusCode}: ${_compactError(resp.body)}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final candidates = data['candidates'] as List<dynamic>?;
    if (candidates == null || candidates.isEmpty) {
      throw Exception('Gemini không trả về nội dung.');
    }
    final parts =
        (candidates.first['content']?['parts'] as List<dynamic>?) ?? const [];
    final out = parts.map((p) => (p['text'] as String?) ?? '').join('\n').trim();
    if (out.isEmpty) throw Exception('Gemini trả về chuỗi rỗng.');
    return out;
  }

  Future<String> _callOpenAiCompatible({
    required LlmProviderProfile profile,
    required String systemPrompt,
    required List<Map<String, String>> turns,
    int? maxTokens,
    required Duration timeout,
  }) async {
    final base = profile.effectiveBaseUrl;
    final uri = Uri.parse('$base/chat/completions');
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Authorization': 'Bearer ${profile.apiKey}',
    };
    if (profile.preset == LlmProviderPreset.openRouter) {
      headers['HTTP-Referer'] = 'https://github.com/jonathanvirgo/meeting-note';
      headers['X-Title'] = 'Meeting Note AI';
    }

    final body = <String, dynamic>{
      'model': profile.model,
      'temperature': 0.2,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        for (final t in turns)
          {
            'role': t['role'] == 'assistant' ? 'assistant' : 'user',
            'content': t['text'] ?? '',
          },
      ],
    };
    if (maxTokens != null) body['max_tokens'] = maxTokens;

    final resp = await http
        .post(uri, headers: headers, body: jsonEncode(body))
        .timeout(timeout);

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw Exception('HTTP ${resp.statusCode}: ${_compactError(resp.body)}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final choices = data['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) {
      throw Exception('API không trả về choices.');
    }
    final content = ((choices.first['message']?['content'] as String?) ?? '').trim();
    if (content.isEmpty) throw Exception('API trả về nội dung rỗng.');
    return content;
  }

  String _compactError(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final err = decoded['error'];
        if (err is Map && err['message'] != null) {
          return err['message'].toString();
        }
        if (err is String) return err;
        if (decoded['message'] != null) return decoded['message'].toString();
        if (decoded['errors'] is List && (decoded['errors'] as List).isNotEmpty) {
          return decoded['errors'].first.toString();
        }
      }
    } catch (_) {}
    final trimmed = body.trim();
    return trimmed.length > 260 ? '${trimmed.substring(0, 260)}...' : trimmed;
  }

  String _buildSummaryPrompt(
    Meeting meeting,
    String transcript,
    String extraHint,
  ) {
    final bookmarksText = meeting.bookmarks.isEmpty
        ? 'Không có'
        : meeting.bookmarks
            .map((b) => '- [${_fmtTime(b.atSeconds)}] ${b.note}')
            .join('\n');

    final speakerNote = meeting.hasVoiceDiarization
        ? 'Bản ghi đã phân tách người nói theo giọng nói kèm mốc `[MM:SS] Tên: ...`. Hãy ghi rõ tên người phát biểu / người phụ trách khi tóm tắt.'
        : 'Bản ghi được chia đoạn theo nhịp ngắt hội thoại kèm mốc `[MM:SS]`.';

    return '''
Hãy đọc bản ghi cuộc họp dưới đây và lập **Biên bản tóm tắt cuộc họp** bằng tiếng Việt, rõ ràng, súc tích, KHÔNG bịa thêm thông tin không có trong bản ghi.

### Thông tin cuộc họp
- Tiêu đề: ${meeting.title}
- Người tham gia: ${meeting.participants.isEmpty ? 'Chưa ghi rõ' : meeting.participants}
- Ghi chú bối cảnh: ${meeting.contextNotes.isEmpty ? 'Không có' : meeting.contextNotes}
- Phân tách người nói: $speakerNote
- Các mốc đánh dấu quan trọng lúc họp:
$bookmarksText
${extraHint.isNotEmpty ? '\n- Yêu cầu bổ sung: $extraHint' : ''}

### Định dạng đầu ra (Markdown)
1. **Tóm tắt tổng quan** (3–5 câu ngắn gọn)
2. **Các nội dung thảo luận chính** (gạch đầu dòng theo chủ đề, ghi tên người nói nếu có)
3. **Các quyết định đã thống nhất** (nếu không có ghi "Chưa có quyết định cụ thể")
4. **Danh sách việc cần làm (Action Items)** (dạng bảng hoặc checkbox: Việc cần làm | Người phụ trách | Thời hạn nếu có)
5. **Các điểm mở / rủi ro cần theo dõi tiếp**

### Bản ghi văn bản cuộc họp (Transcript)
$transcript
''';
  }

  String _buildChatSystemPrompt(Meeting meeting, String transcript) {
    final bookmarksText = meeting.bookmarks.isEmpty
        ? 'Không có'
        : meeting.bookmarks
            .map((b) => '- [${_fmtTime(b.atSeconds)}] ${b.note}')
            .join('\n');

    return '''
Bạn là trợ lý AI hỏi đáp cho một cuộc họp cụ thể. Hãy trả lời bằng tiếng Việt (trừ khi người dùng yêu cầu ngôn ngữ khác), sử dụng Markdown gọn gàng.

Quy tắc bắt buộc:
- Chỉ trả lời dựa trên thông tin trong **Bản ghi cuộc họp**, **Tóm tắt**, và **Mốc đánh dấu** bên dưới.
- Nếu cuộc họp có tên người nói và mốc thời gian `[MM:SS]`, hãy trích dẫn rõ tên người nói và mốc thời gian liên quan.
- Nếu thông tin không được nhắc tới trong cuộc họp, hãy nói thẳng "Nội dung này không được đề cập trong cuộc họp" — tuyệt đối không suy đoán hay bịa đặt.
- Nếu người dùng nhờ soạn email follow-up, biên bản, hay checklist công việc từ cuộc họp, hãy viết sẵn sạch đẹp để sao chép dùng ngay.

### Thông tin cuộc họp
- Tiêu đề: ${meeting.title}
- Người tham gia: ${meeting.participants.isEmpty ? 'Chưa ghi rõ' : meeting.participants}
- Ghi chú bối cảnh: ${meeting.contextNotes.isEmpty ? 'Không có' : meeting.contextNotes}
- Mốc đánh dấu:
$bookmarksText

### Tóm tắt hiện có
${meeting.summaryMarkdown.isEmpty ? '(Chưa có)' : meeting.summaryMarkdown}

### Bản ghi đầy đủ cuộc họp
$transcript
''';
  }

  String _fmtTime(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}
