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

/// A merged utterance belonging to one speaker (aligned from tinyasr words + speaker segments).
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
    this.summaryMarkdown = '',
    this.errorMessage,
  });

  final String id;
  final String title;
  final DateTime createdAt;
  final String participants;
  final String contextNotes;
  /// 'vi' | 'en' | 'zh' | 'ja' | 'ko' | 'fr' | 'de' | 'auto' (tinylid bilingual) | 'gemini_audio' (online multimodal)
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
  final String summaryMarkdown;
  final String? errorMessage;

  bool get hasDiarization => speakerSegments.isNotEmpty && words.isNotEmpty;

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

  /// Align word timestamps from `tinyasr` with speaker intervals from `sherpa_onnx`.
  List<TranscriptTurn> get turns =>
      alignWordsToSpeakers(words, speakerSegments);

  /// Transcript formatted with `[MM:SS] Speaker:` lines when diarization is available.
  String get formattedTranscriptForLlm {
    if (!hasDiarization) return transcriptText;
    final sb = StringBuffer();
    for (final turn in turns) {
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
    String? summaryMarkdown,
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
      summaryMarkdown: summaryMarkdown ?? this.summaryMarkdown,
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
        'summary_markdown': summaryMarkdown,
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
      summaryMarkdown: (map['summary_markdown'] as String?) ?? '',
      errorMessage: map['error_message'] as String?,
    );
  }
}

/// Maps word-level timestamps from `tinyasr` onto `sherpa_onnx` speaker segments
/// using maximum temporal overlap (with nearest-segment fallback for edge words),
/// then merges adjacent words from the same speaker into clean [TranscriptTurn]s.
List<TranscriptTurn> alignWordsToSpeakers(
  List<TranscriptWord> words,
  List<SpeakerSegment> segments,
) {
  if (words.isEmpty) return const [];
  if (segments.isEmpty) {
    final sb = StringBuffer();
    for (final w in words) {
      if (sb.isNotEmpty && !w.join && !sb.toString().endsWith('\n')) {
        sb.write(' ');
      }
      sb.write(w.text);
    }
    return [
      TranscriptTurn(
        speakerId: 'speaker_0',
        start: words.first.start,
        end: words.last.end,
        text: sb.toString().trim(),
      ),
    ];
  }

  final sortedSegs = List<SpeakerSegment>.from(segments)
    ..sort((a, b) => a.start.compareTo(b.start));

  String pickSpeaker(TranscriptWord w, String? prevSpeaker) {
    // Paragraph break tokens inherit the previous speaker
    if (w.text.trim().isEmpty) return prevSpeaker ?? sortedSegs.first.speakerId;

    String? bestId;
    var bestOverlap = 0.0;
    for (final seg in sortedSegs) {
      if (seg.end <= w.start) continue;
      if (seg.start >= w.end) break;
      final overlap =
          (w.end < seg.end ? w.end : seg.end) - (w.start > seg.start ? w.start : seg.start);
      if (overlap > bestOverlap) {
        bestOverlap = overlap;
        bestId = seg.speakerId;
      }
    }
    if (bestId != null) return bestId;

    // Fallback: closest segment within 1.5s of word midpoint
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
          speakerId: curSpeaker!,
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

enum LlmProviderType { gemini, openAiCompatible }

class LlmSettings {
  const LlmSettings({
    this.provider = LlmProviderType.gemini,
    this.apiKey = '',
    this.model = 'gemini-2.5-flash',
    this.baseUrl = 'https://api.openai.com/v1',
    this.customPromptHint = '',
  });

  final LlmProviderType provider;
  final String apiKey;
  final String model;
  final String baseUrl;
  final String customPromptHint;

  bool get isConfigured => apiKey.trim().isNotEmpty && model.trim().isNotEmpty;

  LlmSettings copyWith({
    LlmProviderType? provider,
    String? apiKey,
    String? model,
    String? baseUrl,
    String? customPromptHint,
  }) =>
      LlmSettings(
        provider: provider ?? this.provider,
        apiKey: apiKey ?? this.apiKey,
        model: model ?? this.model,
        baseUrl: baseUrl ?? this.baseUrl,
        customPromptHint: customPromptHint ?? this.customPromptHint,
      );
}
