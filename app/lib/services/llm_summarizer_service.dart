import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../models/meeting.dart';

class LlmSummarizerService {
  static const _storage = FlutterSecureStorage();
  static const _kProvider = 'llm_provider';
  static const _kApiKey = 'llm_api_key';
  static const _kModel = 'llm_model';
  static const _kBaseUrl = 'llm_base_url';
  static const _kPromptHint = 'llm_prompt_hint';

  Future<LlmSettings> loadSettings() async {
    final providerStr = await _storage.read(key: _kProvider);
    final provider = LlmProviderType.values.firstWhere(
      (p) => p.name == providerStr,
      orElse: () => LlmProviderType.gemini,
    );
    return LlmSettings(
      provider: provider,
      apiKey: (await _storage.read(key: _kApiKey)) ?? '',
      model: (await _storage.read(key: _kModel)) ??
          (provider == LlmProviderType.gemini ? 'gemini-2.5-flash' : 'gpt-4o-mini'),
      baseUrl: (await _storage.read(key: _kBaseUrl)) ?? 'https://api.openai.com/v1',
      customPromptHint: (await _storage.read(key: _kPromptHint)) ?? '',
    );
  }

  Future<void> saveSettings(LlmSettings settings) async {
    await _storage.write(key: _kProvider, value: settings.provider.name);
    await _storage.write(key: _kApiKey, value: settings.apiKey.trim());
    await _storage.write(key: _kModel, value: settings.model.trim());
    await _storage.write(key: _kBaseUrl, value: settings.baseUrl.trim());
    await _storage.write(key: _kPromptHint, value: settings.customPromptHint.trim());
  }

  Future<String> summarizeMeeting({
    required Meeting meeting,
    required LlmSettings settings,
  }) async {
    if (!settings.isConfigured) {
      throw StateError(
        'Chưa cấu hình API Key LLM. Vào mục Cài đặt để nhập Gemini hoặc OpenAI API Key.',
      );
    }
    final transcript = meeting.formattedTranscriptForLlm;
    if (transcript.trim().isEmpty) {
      throw StateError('Chưa có nội dung bản ghi chữ để tóm tắt.');
    }

    final prompt = _buildSummaryPrompt(meeting, transcript, settings.customPromptHint);
    return switch (settings.provider) {
      LlmProviderType.gemini => _callGemini(
          systemPrompt:
              'Bạn là thư ký cuộc họp chuyên nghiệp, tóm tắt chính xác bằng tiếng Việt dựa hoàn toàn trên bản ghi cuộc họp.',
          turns: [
            {'role': 'user', 'text': prompt},
          ],
          settings: settings,
        ),
      LlmProviderType.openAiCompatible => _callOpenAiCompatible(
          systemPrompt:
              'Bạn là thư ký cuộc họp chuyên nghiệp, tóm tắt chính xác bằng tiếng Việt dựa hoàn toàn trên bản ghi cuộc họp.',
          turns: [
            {'role': 'user', 'text': prompt},
          ],
          settings: settings,
        ),
    };
  }

  /// Multi-turn Q&A grounded strictly in the meeting transcript (with speaker names & timestamps),
  /// summary, and user bookmarks.
  Future<String> chatWithMeeting({
    required Meeting meeting,
    required List<MeetingChatMessage> history,
    required String userMessage,
    required LlmSettings settings,
  }) async {
    if (!settings.isConfigured) {
      throw StateError(
        'Chưa cấu hình API Key LLM. Vào mục Cài đặt để nhập Gemini hoặc OpenAI API Key.',
      );
    }
    final transcript = meeting.formattedTranscriptForLlm;
    if (transcript.trim().isEmpty) {
      throw StateError('Cuộc họp chưa có bản ghi chữ để hỏi đáp.');
    }

    final systemPrompt = _buildChatSystemPrompt(meeting, transcript);
    // Keep last 12 turns to stay compact while preserving conversation flow
    final recent = history.length > 12 ? history.sublist(history.length - 12) : history;
    final turns = <Map<String, String>>[
      for (final msg in recent)
        {'role': msg.isUser ? 'user' : 'assistant', 'text': msg.content},
      {'role': 'user', 'text': userMessage},
    ];

    return switch (settings.provider) {
      LlmProviderType.gemini => _callGemini(
          systemPrompt: systemPrompt,
          turns: turns,
          settings: settings,
        ),
      LlmProviderType.openAiCompatible => _callOpenAiCompatible(
          systemPrompt: systemPrompt,
          turns: turns,
          settings: settings,
        ),
    };
  }

  /// Online multimodal fallback for heavily code-switched international meetings
  /// (e.g. Vietnamese + English + Japanese mixed inside the same sentences).
  /// Uses Gemini API inline audio (each 60s 16 kHz WAV chunk is ~1.9 MB).
  Future<String> transcribeWithGeminiAudio({
    required Meeting meeting,
    required LlmSettings settings,
    void Function(double progress)? onProgress,
  }) async {
    if (settings.provider != LlmProviderType.gemini || !settings.isConfigured) {
      throw StateError(
        'Chế độ Gemini Audio cần chọn nhà cung cấp Gemini API và nhập API Key trong Cài đặt.',
      );
    }
    if (meeting.chunkPaths.isEmpty) {
      throw StateError('Không có file ghi âm để gửi lên Gemini.');
    }

    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/${settings.model}:generateContent?key=${Uri.encodeQueryComponent(settings.apiKey)}',
    );

    final partsOut = <String>[];
    final total = meeting.chunkPaths.length;

    for (var i = 0; i < total; i++) {
      final file = File(meeting.chunkPaths[i]);
      if (!await file.exists()) continue;
      final audioBytes = await file.readAsBytes();
      final b64 = base64Encode(audioBytes);
      final chunkStartMin = i; // each chunk is ~60s

      final prompt = '''
Hãy nghe đoạn ghi âm cuộc họp này (bắt đầu khoảng phút thứ $chunkStartMin) và chép lại nguyên văn (verbatim transcript).
Yêu cầu:
- Giữ nguyên ngôn ngữ người nói sử dụng (nếu nói tiếng Việt ghi tiếng Việt, nói tiếng Anh/Nhật/Hàn/Trung giữ nguyên ngôn ngữ đó — không dịch).
- Phân tách các lượt người nói nếu có nhiều giọng (VD: `Người nói 1: ...`, `Người nói 2: ...`).
- Bối cảnh tên/từ khóa để nhận dạng chính xác: Tiêu đề "${meeting.title}", Người tham gia "${meeting.participants}", Từ khóa "${meeting.contextNotes}".
- Nếu đoạn chỉ có tiếng ồn/im lặng thì trả về chuỗi rỗng.
''';

      final resp = await http.post(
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
      );

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception(
          'Gemini Audio lỗi đoạn ${i + 1}/$total (${resp.statusCode}): ${resp.body}',
        );
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final candidates = data['candidates'] as List<dynamic>?;
      if (candidates != null && candidates.isNotEmpty) {
        final parts =
            (candidates.first['content']?['parts'] as List<dynamic>?) ?? const [];
        final text = parts.map((p) => (p['text'] as String?) ?? '').join('\n').trim();
        if (text.isNotEmpty) {
          partsOut.add('[${_fmtTime(chunkStartMin * 60)}]\n$text');
        }
      }
      onProgress?.call((i + 1) / total);
    }

    return partsOut.join('\n\n').trim();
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

    final speakerNote = meeting.hasDiarization
        ? 'Bản ghi đã có phân tách người nói kèm mốc thời gian `[MM:SS] Tên: ...`. Hãy ghi rõ tên người phát biểu / người phụ trách khi tóm tắt.'
        : 'Bản ghi chưa phân tách người nói.';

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
- Nếu cuộc họp có phân tách người nói và mốc thời gian `[MM:SS]`, hãy trích dẫn rõ tên người nói và mốc thời gian liên quan.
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

  Future<String> _callGemini({
    required String systemPrompt,
    required List<Map<String, String>> turns,
    required LlmSettings settings,
  }) async {
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/${settings.model}:generateContent?key=${Uri.encodeQueryComponent(settings.apiKey)}',
    );
    final resp = await http.post(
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
        'generationConfig': {'temperature': 0.2},
      }),
    );

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw Exception('Gemini API lỗi (${resp.statusCode}): ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final candidates = data['candidates'] as List<dynamic>?;
    if (candidates == null || candidates.isEmpty) {
      throw Exception('Gemini không trả về nội dung.');
    }
    final parts = (candidates.first['content']?['parts'] as List<dynamic>?) ?? const [];
    return parts.map((p) => (p['text'] as String?) ?? '').join('\n').trim();
  }

  Future<String> _callOpenAiCompatible({
    required String systemPrompt,
    required List<Map<String, String>> turns,
    required LlmSettings settings,
  }) async {
    final base = settings.baseUrl.replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$base/chat/completions');
    final resp = await http.post(
      uri,
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer ${settings.apiKey}',
      },
      body: jsonEncode({
        'model': settings.model,
        'temperature': 0.2,
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          for (final t in turns)
            {
              'role': t['role'] == 'assistant' ? 'assistant' : 'user',
              'content': t['text'] ?? '',
            },
        ],
      }),
    );

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw Exception('LLM API lỗi (${resp.statusCode}): ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final choices = data['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) {
      throw Exception('API không trả về nội dung.');
    }
    return ((choices.first['message']?['content'] as String?) ?? '').trim();
  }

  String _fmtTime(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}
