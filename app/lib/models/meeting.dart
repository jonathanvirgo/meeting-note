import 'dart:convert';

enum MeetingStatus {
  recording,
  recorded,
  transcribing,
  diarizing,
  transcribed,
  summarizing,
  completed,
  failed,
}

class TranscriptWord {
  const TranscriptWord({
    required this.text,
    required this.start,
    required this.end,
    this.join = false,
  });

  factory TranscriptWord.fromJson(Map<String, dynamic> json) => TranscriptWord(
        text: json['text'] as String,
        start: (json['start'] as num).toDouble(),
        end: (json['end'] as num).toDouble(),
        join: (json['join'] as bool?) ?? false,
      );

  final String text;
  final double start;
  final double end;
  final bool join;

  Map<String, dynamic> toJson() => {
        'text': text,
        'start': start,
        'end': end,
        if (join) 'join': true,
      };
}

/// Time interval detected by on-device speaker diarization (`sherpa_onnx`).
class SpeakerSegment {
  const SpeakerSegment({
    required this.start,
    required this.end,
    required this.speakerId,
  });

  factory SpeakerSegment.fromJson(Map<String, dynamic> json) => SpeakerSegment(
        start: (json['start'] as num).toDouble(),
        end: (json['end'] as num).toDouble(),
        speakerId: json['speakerId'] as String,
      );

  final double start;
  final double end;
  final String speakerId; // e.g. "speaker_0", "speaker_1"

  Map<String, dynamic> toJson() => {
        'start': start,
        'end': end,
        'speakerId': speakerId,
      };
}

/// A single message-style conversational turn belonging to one speaker.
class TranscriptTurn {
  const TranscriptTurn({
    required this.speakerId,
    required this.start,
    required this.end,
    required this.text,
  });

  final String speakerId;
  final double start;
  final double end;
  final String text;

  TranscriptTurn copyWith({String? speakerId}) => TranscriptTurn(
        speakerId: speakerId ?? this.speakerId,
        start: start,
        end: end,
        text: text,
      );
}

class MeetingBookmark {
  const MeetingBookmark({required this.atSeconds, required this.note});

  factory MeetingBookmark.fromJson(Map<String, dynamic> json) =>
      MeetingBookmark(
        atSeconds: json['atSeconds'] as int,
        note: json['note'] as String,
      );

  final int atSeconds;
  final String note;

  Map<String, dynamic> toJson() => {'atSeconds': atSeconds, 'note': note};
}

class MeetingChatMessage {
  const MeetingChatMessage({
    required this.id,
    required this.meetingId,
    required this.role,
    required this.content,
    required this.createdAt,
  });

  factory MeetingChatMessage.fromDbMap(Map<String, Object?> map) =>
      MeetingChatMessage(
        id: map['id'] as String,
        meetingId: map['meeting_id'] as String,
        role: map['role'] as String,
        content: map['content'] as String,
        createdAt:
            DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
      );

  final String id;
  final String meetingId;
  final String role; // 'user' or 'assistant'
  final String content;
  final DateTime createdAt;

  bool get isUser => role == 'user';

  Map<String, Object?> toDbMap() => {
        'id': id,
        'meeting_id': meetingId,
        'role': role,
        'content': content,
        'created_at': createdAt.millisecondsSinceEpoch,
      };
}

class Meeting {
  const Meeting({
    required this.id,
    required this.title,
    required this.createdAt,
    this.participants = '',
    this.contextNotes = '',
    this.languageMode = 'vi',
    this.durationSeconds = 0,
    this.status = MeetingStatus.recorded,
    this.audioDir = '',
    this.chunkPaths = const [],
    this.bookmarks = const [],
    this.transcriptText = '',
    this.words = const [],
    this.speakerSegments = const [],
    this.speakerNames = const {},
    this.turnSpeakerOverrides = const {},
    this.summaryMarkdown = '',
    this.summaryModelUsed = '',
    this.errorMessage,
  });

  final String id;
  final String title;
  final DateTime createdAt;
  final String participants;
  final String contextNotes;

  /// 'vi' | 'en' | 'zh' | 'ja' | 'ko' | 'fr' | 'de' | 'auto' | 'gemini_audio'
  final String languageMode;
  final int durationSeconds;
  final MeetingStatus status;
  final String audioDir;
  final List<String> chunkPaths;
  final List<MeetingBookmark> bookmarks;
  final String transcriptText;
  final List<TranscriptWord> words;
  final List<SpeakerSegment> speakerSegments;
  final Map<String, String> speakerNames;

  /// Manual per-message speaker reassignment: `{turnIndex: speakerId}`.
  final Map<int, String> turnSpeakerOverrides;
  final String summaryMarkdown;
  final String summaryModelUsed;
  final String? errorMessage;

  bool get hasVoiceDiarization => speakerSegments.isNotEmpty && words.isNotEmpty;

  /// Human-friendly display name for a speakerId like "speaker_0" -> "Người nói 1" (or renamed).
  String displaySpeakerName(String speakerId) {
    final custom = speakerNames[speakerId];
    if (custom != null && custom.trim().isNotEmpty) return custom.trim();
    final match = RegExp(r'speaker_(\d+)').firstMatch(speakerId);
    if (match != null) {
      final numIdx = int.parse(match.group(1)!) + 1;
      return 'Người nói $numIdx';
    }
    return speakerId;
  }

  /// Message-style turns for the meeting:
  /// 1) If acoustic diarization (`sherpa_onnx`) ran -> align words to voice speaker segments
  /// 2) Else if `tinyasr` word timestamps exist -> automatically split into conversational
  ///    message bubbles by silence pauses (>= 1.2s) & `tinypar` paragraph breaks!
  /// 3) Else if plain text exists (e.g. Gemini Audio) -> split by paragraphs.
  /// Always applies any manual per-turn [turnSpeakerOverrides].
  List<TranscriptTurn> get turns {
    final List<TranscriptTurn> base;
    if (hasVoiceDiarization) {
      base = alignWordsToSpeakers(words, speakerSegments);
    } else if (words.isNotEmpty) {
      base = segmentWordsIntoMessageTurns(words);
    } else if (transcriptText.trim().isNotEmpty) {
      base = _segmentPlainTextIntoTurns(transcriptText);
    } else {
      base = const [];
    }

    if (turnSpeakerOverrides.isEmpty) return base;
    return [
      for (var i = 0; i < base.length; i++)
        turnSpeakerOverrides.containsKey(i)
            ? base[i].copyWith(speakerId: turnSpeakerOverrides[i])
            : base[i],
    ];
  }

  /// Transcript formatted with `[MM:SS] Speaker:` lines for LLM summarization & chat.
  String get formattedTranscriptForLlm {
    final list = turns;
    if (list.isEmpty) return transcriptText;
    final sb = StringBuffer();
    for (final turn in list) {
      final ts = _fmtSeconds(turn.start.round());
      final name = displaySpeakerName(turn.speakerId);
      sb.writeln('[$ts] $name: ${turn.text}');
    }
    return sb.toString().trim();
  }

  Meeting copyWith({
    String? title,
    String? participants,
    String? contextNotes,
    String? languageMode,
    int? durationSeconds,
    MeetingStatus? status,
    String? audioDir,
    List<String>? chunkPaths,
    List<MeetingBookmark>? bookmarks,
    String? transcriptText,
    List<TranscriptWord>? words,
    List<SpeakerSegment>? speakerSegments,
    Map<String, String>? speakerNames,
    Map<int, String>? turnSpeakerOverrides,
    String? summaryMarkdown,
    String? summaryModelUsed,
    String? errorMessage,
  }) {
    return Meeting(
      id: id,
      title: title ?? this.title,
      createdAt: createdAt,
      participants: participants ?? this.participants,
      contextNotes: contextNotes ?? this.contextNotes,
      languageMode: languageMode ?? this.languageMode,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      status: status ?? this.status,
      audioDir: audioDir ?? this.audioDir,
      chunkPaths: chunkPaths ?? this.chunkPaths,
      bookmarks: bookmarks ?? this.bookmarks,
      transcriptText: transcriptText ?? this.transcriptText,
      words: words ?? this.words,
      speakerSegments: speakerSegments ?? this.speakerSegments,
      speakerNames: speakerNames ?? this.speakerNames,
      turnSpeakerOverrides: turnSpeakerOverrides ?? this.turnSpeakerOverrides,
      summaryMarkdown: summaryMarkdown ?? this.summaryMarkdown,
      summaryModelUsed: summaryModelUsed ?? this.summaryModelUsed,
      errorMessage: errorMessage,
    );
  }

  Map<String, Object?> toDbMap() => {
        'id': id,
        'title': title,
        'created_at': createdAt.millisecondsSinceEpoch,
        'participants': participants,
        'context_notes': contextNotes,
        'language_mode': languageMode,
        'duration_seconds': durationSeconds,
        'status': status.name,
        'audio_dir': audioDir,
        'chunk_paths_json': jsonEncode(chunkPaths),
        'bookmarks_json':
            jsonEncode(bookmarks.map((b) => b.toJson()).toList()),
        'transcript_text': transcriptText,
        'words_json': jsonEncode(words.map((w) => w.toJson()).toList()),
        'speaker_segments_json':
            jsonEncode(speakerSegments.map((s) => s.toJson()).toList()),
        'speaker_names_json': jsonEncode(speakerNames),
        'turn_overrides_json': jsonEncode(
          turnSpeakerOverrides.map((k, v) => MapEntry(k.toString(), v)),
        ),
        'summary_markdown': summaryMarkdown,
        'summary_model_used': summaryModelUsed,
        'error_message': errorMessage,
      };

  factory Meeting.fromDbMap(Map<String, Object?> map) {
    final chunkList =
        (jsonDecode((map['chunk_paths_json'] as String?) ?? '[]') as List)
            .cast<String>();
    final bookmarkList =
        (jsonDecode((map['bookmarks_json'] as String?) ?? '[]') as List)
            .cast<Map<String, dynamic>>()
            .map(MeetingBookmark.fromJson)
            .toList();
    final wordList =
        (jsonDecode((map['words_json'] as String?) ?? '[]') as List)
            .cast<Map<String, dynamic>>()
            .map(TranscriptWord.fromJson)
            .toList();
    final speakerSegList =
        (jsonDecode((map['speaker_segments_json'] as String?) ?? '[]') as List)
            .cast<Map<String, dynamic>>()
            .map(SpeakerSegment.fromJson)
            .toList();
    final rawNames =
        (jsonDecode((map['speaker_names_json'] as String?) ?? '{}') as Map)
            .map((k, v) => MapEntry(k.toString(), v.toString()));
    final rawOverrides =
        (jsonDecode((map['turn_overrides_json'] as String?) ?? '{}') as Map)
            .map((k, v) => MapEntry(int.parse(k.toString()), v.toString()));

    return Meeting(
      id: map['id'] as String,
      title: map['title'] as String,
      createdAt:
          DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
      participants: (map['participants'] as String?) ?? '',
      contextNotes: (map['context_notes'] as String?) ?? '',
      languageMode: (map['language_mode'] as String?) ?? 'vi',
      durationSeconds: (map['duration_seconds'] as int?) ?? 0,
      status: MeetingStatus.values.firstWhere(
        (s) => s.name == map['status'],
        orElse: () => MeetingStatus.recorded,
      ),
      audioDir: (map['audio_dir'] as String?) ?? '',
      chunkPaths: chunkList,
      bookmarks: bookmarkList,
      transcriptText: (map['transcript_text'] as String?) ?? '',
      words: wordList,
      speakerSegments: speakerSegList,
      speakerNames: rawNames,
      turnSpeakerOverrides: rawOverrides,
      summaryMarkdown: (map['summary_markdown'] as String?) ?? '',
      summaryModelUsed: (map['summary_model_used'] as String?) ?? '',
      errorMessage: map['error_message'] as String?,
    );
  }
}

/// Zero-download local turn segmenter: splits `tinyasr` word-level timestamps into
/// conversational message bubbles whenever a silence pause >= [pauseThresholdSec] or
/// a `tinypar` paragraph break occurs. Alternates `speaker_0` / `speaker_1` on long pauses
/// (>= [speakerSwitchGapSec]) as an initial chat-like layout that users can refine or upgrade
/// with `sherpa_onnx` acoustic diarization.
List<TranscriptTurn> segmentWordsIntoMessageTurns(
  List<TranscriptWord> words, {
  double pauseThresholdSec = 1.1,
  double speakerSwitchGapSec = 1.6,
}) {
  if (words.isEmpty) return const [];

  final turns = <TranscriptTurn>[];
  final buf = StringBuffer();
  var turnStart = words.first.start;
  var prevEnd = words.first.start;
  var speakerIdx = 0;

  void flush() {
    final text = buf.toString().trim();
    if (text.isNotEmpty) {
      turns.add(
        TranscriptTurn(
          speakerId: 'speaker_$speakerIdx',
          start: turnStart,
          end: prevEnd,
          text: text,
        ),
      );
    }
    buf.clear();
  }

  for (final w in words) {
    final isParaBreak = w.text.contains('\n');
    final cleaned = w.text.replaceAll('\n', ' ').trim();
    final gap = buf.isEmpty ? 0.0 : (w.start - prevEnd);

    if (buf.isNotEmpty && (isParaBreak || gap >= pauseThresholdSec)) {
      flush();
      if (gap >= speakerSwitchGapSec || isParaBreak) {
        speakerIdx = (speakerIdx + 1) % 2;
      }
      turnStart = w.start;
    }

    if (cleaned.isEmpty) continue;
    if (buf.isEmpty) {
      turnStart = w.start;
    } else if (!w.join) {
      buf.write(' ');
    }
    buf.write(cleaned);
    prevEnd = w.end;
  }
  flush();

  return turns;
}

List<TranscriptTurn> _segmentPlainTextIntoTurns(String text) {
  final blocks = text
      .split(RegExp(r'\n{2,}'))
      .map((b) => b.trim())
      .where((b) => b.isNotEmpty)
      .toList();
  return [
    for (var i = 0; i < blocks.length; i++)
      TranscriptTurn(
        speakerId: 'speaker_${i % 2}',
        start: (i * 30).toDouble(),
        end: ((i + 1) * 30).toDouble(),
        text: blocks[i],
      ),
  ];
}

/// Maps word-level timestamps from `tinyasr` onto `sherpa_onnx` speaker segments
/// using maximum temporal overlap (with nearest-segment fallback for edge words),
/// then merges adjacent words from the same speaker into clean [TranscriptTurn]s.
List<TranscriptTurn> alignWordsToSpeakers(
  List<TranscriptWord> words,
  List<SpeakerSegment> segments,
) {
  if (words.isEmpty) return const [];
  if (segments.isEmpty) return segmentWordsIntoMessageTurns(words);

  final sortedSegs = List<SpeakerSegment>.from(segments)
    ..sort((a, b) => a.start.compareTo(b.start));

  String pickSpeaker(TranscriptWord w, String? prevSpeaker) {
    if (w.text.trim().isEmpty) return prevSpeaker ?? sortedSegs.first.speakerId;

    String? bestId;
    var bestOverlap = 0.0;
    for (final seg in sortedSegs) {
      if (seg.end <= w.start) continue;
      if (seg.start >= w.end) break;
      final overlap = (w.end < seg.end ? w.end : seg.end) -
          (w.start > seg.start ? w.start : seg.start);
      if (overlap > bestOverlap) {
        bestOverlap = overlap;
        bestId = seg.speakerId;
      }
    }
    if (bestId != null) return bestId;

    final mid = (w.start + w.end) * 0.5;
    String? nearestId;
    var nearestDist = double.infinity;
    for (final seg in sortedSegs) {
      final dist = mid < seg.start
          ? seg.start - mid
          : (mid > seg.end ? mid - seg.end : 0.0);
      if (dist < nearestDist) {
        nearestDist = dist;
        nearestId = seg.speakerId;
      }
    }
    if (nearestId != null && nearestDist <= 1.5) return nearestId;
    return prevSpeaker ?? sortedSegs.first.speakerId;
  }

  final turns = <TranscriptTurn>[];
  String? curSpeaker;
  var curStart = 0.0;
  var curEnd = 0.0;
  final buf = StringBuffer();

  void flush() {
    final text = buf.toString().trim();
    if (curSpeaker != null && text.isNotEmpty) {
      turns.add(
        TranscriptTurn(
          speakerId: curSpeaker,
          start: curStart,
          end: curEnd,
          text: text,
        ),
      );
    }
    buf.clear();
  }

  for (final w in words) {
    final spk = pickSpeaker(w, curSpeaker);
    if (curSpeaker != null && spk != curSpeaker) {
      flush();
      curSpeaker = spk;
      curStart = w.start;
    }
    if (curSpeaker == null) {
      curSpeaker = spk;
      curStart = w.start;
    }
    curEnd = w.end;

    final cleaned = w.text.replaceAll('\n', ' ').trim();
    if (cleaned.isEmpty) continue;
    if (buf.isNotEmpty && !w.join) {
      buf.write(' ');
    }
    buf.write(cleaned);
  }
  flush();

  return turns;
}

String _fmtSeconds(int sec) {
  final h = sec ~/ 3600;
  final m = (sec % 3600) ~/ 60;
  final s = sec % 60;
  if (h > 0) {
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

// --- Multi-Provider LLM & Fallback Chain Models ---

enum LlmProviderPreset {
  gemini(
    label: 'Google Gemini',
    defaultBaseUrl: 'https://generativelanguage.googleapis.com/v1beta',
    defaultModel: 'gemini-3.5-flash-lite',
    suggestedModels: [
      'gemini-3.5-flash-lite',
      'gemini-3.5-flash',
      'gemini-2.5-pro',
    ],
    isGeminiNative: true,
  ),
  openRouter(
    label: 'OpenRouter',
    defaultBaseUrl: 'https://openrouter.ai/api/v1',
    defaultModel: 'google/gemini-3.5-flash-lite',
    suggestedModels: [
      'google/gemini-3.5-flash-lite',
      'deepseek/deepseek-chat-v3-0324:free',
      'meta-llama/llama-3.3-70b-instruct:free',
      'qwen/qwen3-32b',
    ],
  ),
  deepseek(
    label: 'DeepSeek',
    defaultBaseUrl: 'https://api.deepseek.com/v1',
    defaultModel: 'deepseek-chat',
    suggestedModels: ['deepseek-chat', 'deepseek-reasoner'],
  ),
  cerebras(
    label: 'Cerebras',
    defaultBaseUrl: 'https://api.cerebras.ai/v1',
    defaultModel: 'llama-3.3-70b',
    suggestedModels: ['llama-3.3-70b', 'qwen-3-32b', 'llama3.1-8b'],
  ),
  groq(
    label: 'Groq',
    defaultBaseUrl: 'https://api.groq.com/openai/v1',
    defaultModel: 'llama-3.3-70b-versatile',
    suggestedModels: [
      'llama-3.3-70b-versatile',
      'qwen/qwen3-32b',
      'llama-3.1-8b-instant',
    ],
  ),
  vercel(
    label: 'Vercel AI Gateway',
    defaultBaseUrl: 'https://ai-gateway.vercel.sh/v1',
    defaultModel: 'google/gemini-3.5-flash-lite',
    suggestedModels: [
      'google/gemini-3.5-flash-lite',
      'openai/gpt-4o-mini',
      'anthropic/claude-3.7-sonnet',
    ],
  ),
  xai(
    label: 'xAI (Grok)',
    defaultBaseUrl: 'https://api.x.ai/v1',
    defaultModel: 'grok-3-mini',
    suggestedModels: ['grok-3-mini', 'grok-3', 'grok-2-latest'],
  ),
  nvidiaNim(
    label: 'NVIDIA NIM',
    defaultBaseUrl: 'https://integrate.api.nvidia.com/v1',
    defaultModel: 'meta/llama-3.3-70b-instruct',
    suggestedModels: [
      'meta/llama-3.3-70b-instruct',
      'deepseek-ai/deepseek-r1',
      'qwen/qwen2.5-72b-instruct',
    ],
  ),
  minimax(
    label: 'MiniMax',
    defaultBaseUrl: 'https://api.minimax.io/v1',
    defaultModel: 'MiniMax-M1',
    suggestedModels: ['MiniMax-M1', 'MiniMax-Text-01'],
  ),
  cloudflare(
    label: 'Cloudflare Workers AI',
    defaultBaseUrl:
        'https://api.cloudflare.com/client/v4/accounts/{account_id}/ai/v1',
    defaultModel: '@cf/meta/llama-3.3-70b-instruct-fp8-fast',
    suggestedModels: [
      '@cf/meta/llama-3.3-70b-instruct-fp8-fast',
      '@cf/qwen/qwen2.5-72b-instruct',
      '@cf/deepseek-ai/deepseek-r1-distill-qwen-32b',
    ],
    needsAccountId: true,
  ),
  openaiCustom(
    label: 'OpenAI / Custom URL',
    defaultBaseUrl: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4o-mini',
    suggestedModels: ['gpt-4o-mini', 'gpt-4.1-mini', 'gpt-4o'],
  );

  const LlmProviderPreset({
    required this.label,
    required this.defaultBaseUrl,
    required this.defaultModel,
    required this.suggestedModels,
    this.isGeminiNative = false,
    this.needsAccountId = false,
  });

  final String label;
  final String defaultBaseUrl;
  final String defaultModel;
  final List<String> suggestedModels;
  final bool isGeminiNative;
  final bool needsAccountId;
}

class LlmProviderProfile {
  const LlmProviderProfile({
    required this.id,
    required this.preset,
    required this.name,
    required this.apiKey,
    required this.model,
    required this.baseUrl,
    this.accountId = '',
    this.enabled = true,
  });

  factory LlmProviderProfile.fromPreset(
    LlmProviderPreset preset, {
    required String id,
    String apiKey = '',
  }) =>
      LlmProviderProfile(
        id: id,
        preset: preset,
        name: preset.label,
        apiKey: apiKey,
        model: preset.defaultModel,
        baseUrl: preset.defaultBaseUrl,
      );

  factory LlmProviderProfile.fromJson(Map<String, dynamic> json) {
    final preset = LlmProviderPreset.values.firstWhere(
      (p) => p.name == json['preset'],
      orElse: () => LlmProviderPreset.openaiCustom,
    );
    return LlmProviderProfile(
      id: (json['id'] as String?) ?? 'default_${preset.name}',
      preset: preset,
      name: (json['name'] as String?) ?? preset.label,
      apiKey: (json['apiKey'] as String?) ?? '',
      model: (json['model'] as String?) ?? preset.defaultModel,
      baseUrl: (json['baseUrl'] as String?) ?? preset.defaultBaseUrl,
      accountId: (json['accountId'] as String?) ?? '',
      enabled: (json['enabled'] as bool?) ?? true,
    );
  }

  final String id;
  final LlmProviderPreset preset;
  final String name;
  final String apiKey;
  final String model;
  final String baseUrl;
  final String accountId;
  final bool enabled;

  bool get isConfigured {
    if (apiKey.trim().isEmpty || model.trim().isEmpty) return false;
    if (preset.needsAccountId &&
        baseUrl.contains('{account_id}') &&
        accountId.trim().isEmpty) {
      return false;
    }
    return true;
  }

  String get effectiveBaseUrl {
    var url = baseUrl.trim();
    if (accountId.trim().isNotEmpty) {
      url = url.replaceAll('{account_id}', accountId.trim());
    }
    return url.replaceAll(RegExp(r'/+$'), '');
  }

  LlmProviderProfile copyWith({
    LlmProviderPreset? preset,
    String? name,
    String? apiKey,
    String? model,
    String? baseUrl,
    String? accountId,
    bool? enabled,
  }) =>
      LlmProviderProfile(
        id: id,
        preset: preset ?? this.preset,
        name: name ?? this.name,
        apiKey: apiKey ?? this.apiKey,
        model: model ?? this.model,
        baseUrl: baseUrl ?? this.baseUrl,
        accountId: accountId ?? this.accountId,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'preset': preset.name,
        'name': name,
        'apiKey': apiKey,
        'model': model,
        'baseUrl': baseUrl,
        'accountId': accountId,
        'enabled': enabled,
      };
}

class LlmSettings {
  const LlmSettings({
    this.profiles = const [],
    this.preferredProfileId,
    this.customPromptHint = '',
  });

  /// Ordered list of LLM providers; first enabled & configured runs first,
  /// remaining enabled & configured profiles act as automatic fallbacks.
  final List<LlmProviderProfile> profiles;

  /// If null, tries all enabled configured profiles in priority order (auto fallback).
  /// If set, tries that profile first, then falls back to other enabled profiles.
  final String? preferredProfileId;
  final String customPromptHint;

  List<LlmProviderProfile> get activeProfiles =>
      profiles.where((p) => p.enabled && p.isConfigured).toList();

  bool get isConfigured => activeProfiles.isNotEmpty;

  /// Returns ordered execution chain for a call (optionally preferring [overrideProfileId]).
  List<LlmProviderProfile> resolveChain({String? overrideProfileId}) {
    final active = activeProfiles;
    if (active.isEmpty) return const [];
    final targetId = overrideProfileId ?? preferredProfileId;
    if (targetId == null || targetId.isEmpty) return active;

    final primary = active.where((p) => p.id == targetId).toList();
    final rest = active.where((p) => p.id != targetId).toList();
    return [...primary, ...rest];
  }

  LlmSettings copyWith({
    List<LlmProviderProfile>? profiles,
    String? preferredProfileId,
    bool clearPreferredProfile = false,
    String? customPromptHint,
  }) =>
      LlmSettings(
        profiles: profiles ?? this.profiles,
        preferredProfileId: clearPreferredProfile
            ? null
            : (preferredProfileId ?? this.preferredProfileId),
        customPromptHint: customPromptHint ?? this.customPromptHint,
      );
}
