import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:tinyasr_flutter/tinyasr_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/meeting.dart';
import '../services/app_update_service.dart';
import '../services/background_recorder_service.dart';
import '../services/database_service.dart';
import '../services/diarization_service.dart';
import '../services/llm_summarizer_service.dart';
import '../services/model_manager_service.dart';
import '../services/speech_denoiser_service.dart';

final databaseServiceProvider = Provider((ref) => DatabaseService());
final recorderServiceProvider = Provider((ref) => BackgroundRecorderService());
final modelManagerProvider = Provider((ref) => ModelManagerService());
final diarizationServiceProvider = Provider((ref) => DiarizationService());
final speechDenoiserProvider = Provider((ref) => SpeechDenoiserService());
final llmServiceProvider = Provider((ref) => LlmSummarizerService());
final appUpdateServiceProvider = Provider((ref) => AppUpdateService());

final llmSettingsProvider =
    AsyncNotifierProvider<LlmSettingsNotifier, LlmSettings>(
  LlmSettingsNotifier.new,
);

class LlmSettingsNotifier extends AsyncNotifier<LlmSettings> {
  @override
  Future<LlmSettings> build() => ref.read(llmServiceProvider).loadSettings();

  Future<void> save(LlmSettings settings) async {
    await ref.read(llmServiceProvider).saveSettings(settings);
    state = AsyncData(settings);
  }
}

final meetingsProvider =
    AsyncNotifierProvider<MeetingsNotifier, List<Meeting>>(
  MeetingsNotifier.new,
);

class MeetingsNotifier extends AsyncNotifier<List<Meeting>> {
  final Map<String, double> _jobProgress = {};

  double? progressOf(String meetingId) => _jobProgress[meetingId];

  @override
  Future<List<Meeting>> build() => ref.read(databaseServiceProvider).listMeetings();

  Future<void> saveMeeting(Meeting meeting) async {
    await ref.read(databaseServiceProvider).upsertMeeting(meeting);
    state = AsyncData(await ref.read(databaseServiceProvider).listMeetings());
  }

  Future<void> deleteMeeting(Meeting meeting) async {
    if (meeting.audioDir.isNotEmpty) {
      final dir = Directory(meeting.audioDir);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    }
    await ref.read(databaseServiceProvider).deleteMeeting(meeting.id);
    state = AsyncData(await ref.read(databaseServiceProvider).listMeetings());
  }

  Future<String> createAudioDir(String meetingId) async {
    final docDir = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docDir.path, 'meetings', meetingId));
    await dir.create(recursive: true);
    return dir.path;
  }

  Future<void> renameSpeaker(
    Meeting meeting,
    String speakerId,
    String newName,
  ) async {
    final nextNames = Map<String, String>.from(meeting.speakerNames);
    final trimmed = newName.trim();
    if (trimmed.isEmpty) {
      nextNames.remove(speakerId);
    } else {
      nextNames[speakerId] = trimmed;
    }
    await saveMeeting(meeting.copyWith(speakerNames: nextNames));
  }

  /// Reassign a single message bubble to a different speaker (works for both
  /// local pause-segmented bubbles and sherpa-onnx diarized turns).
  Future<void> reassignTurnSpeaker(
    Meeting meeting,
    int turnIndex,
    String speakerId,
  ) async {
    final nextOverrides = Map<int, String>.from(meeting.turnSpeakerOverrides);
    nextOverrides[turnIndex] = speakerId;
    await saveMeeting(meeting.copyWith(turnSpeakerOverrides: nextOverrides));
  }

  /// Full meeting pipeline supporting 3 modes via `meeting.languageMode`:
  /// By default `autoSummarize = false` so the user inspects the local transcript first
  /// and taps "Tóm tắt bằng AI" when ready.
  /// Automatically applies GTCRN neural speech denoising (~535 KB) before `tinyasr` and
  /// retries with Ultra Far-Field Boost (+34 dB) if pass 1 finds 0 words.
  Future<void> transcribeAndSummarize(
    Meeting meeting, {
    bool autoSummarize = false,
    bool ultraBoost = false,
    String? overrideLanguageMode,
  }) async {
    var current = overrideLanguageMode != null
        ? meeting.copyWith(languageMode: overrideLanguageMode)
        : meeting;

    if (current.languageMode == 'gemini_audio') {
      await _transcribeWithGeminiAudio(current, autoSummarize: autoSummarize);
      return;
    }

    final modelMgr = ref.read(modelManagerProvider);
    final mode = current.languageMode;

    if (mode == 'auto') {
      await _transcribeMultilingualOffline(current, autoSummarize: autoSummarize);
      return;
    }

    // Single-language offline mode
    if (!await modelMgr.isLanguageDownloaded(mode) || !await modelMgr.isReady()) {
      final pack = ModelManagerService.packForCode(mode);
      await saveMeeting(
        current.copyWith(
          status: MeetingStatus.failed,
          errorMessage:
              'Chưa tải gói ngôn ngữ ${pack.label} (${pack.sizeHint}). Vào Cài đặt → Gói ngôn ngữ ngoại tuyến để tải.',
        ),
      );
      return;
    }

    current = current.copyWith(
      status: MeetingStatus.transcribing,
      errorMessage: null,
    );
    _jobProgress[current.id] = 0.0;
    await saveMeeting(current);

    TinyAsrWorker? worker;
    try {
      // Step 1: Run neural speech denoiser (GTCRN ~535 KB) if available to strip
      // AC/fan/room noise so Silero VAD + tinyasr hear distant voices clearly.
      var wavsForAsr = current.chunkPaths;
      AudioLevelStats? audioStats;
      try {
        final gtcrnPath = await modelMgr.ensureDenoiserDownloaded();
        if (gtcrnPath != null && current.chunkPaths.isNotEmpty) {
          _jobProgress[current.id] = 0.08;
          ref.invalidateSelf();
          final denoiseDir = current.audioDir.isNotEmpty
              ? p.join(current.audioDir, 'denoised')
              : p.join(p.dirname(current.chunkPaths.first), 'denoised');
          final denoised = await ref.read(speechDenoiserProvider).denoiseWavFiles(
                wavPaths: current.chunkPaths,
                gtcrnModelPath: gtcrnPath,
                outputDir: denoiseDir,
                numThreads: Platform.numberOfProcessors.clamp(2, 4),
              );
          wavsForAsr = denoised.denoisedWavPaths;
          audioStats = denoised.rawStats;
        }
      } catch (_) {
        // Non-fatal: continue with raw WAVs + Rust DSP enhancer
      }
      audioStats ??= await SpeechDenoiserService.measureStats(current.chunkPaths);

      final paths = await modelMgr.getPaths(languageCode: mode);
      worker = await TinyAsrWorker.spawn(
        asrModelPath: paths.asrPath,
        vadModelPath: paths.vadPath,
        paraModelPath: paths.paraPath,
        threads: Platform.numberOfProcessors.clamp(2, 4),
      );

      final ctx = TinyAsrContext(
        title: current.title,
        description: current.participants,
        caption: current.contextNotes,
      );

      Future<List<TinyAsrWord>> runPass(List<String> files, int enhanceMode) async {
        final out = <TinyAsrWord>[];
        await for (final ev in worker!.transcribeWavFiles(
          files,
          language: mode,
          enhanceMode: enhanceMode,
          context: ctx,
        )) {
          _jobProgress[current.id] = 0.15 + ev.progress * 0.85;
          if (ev.newWords.isNotEmpty) {
            out.addAll(ev.newWords);
          }
          ref.invalidateSelf();
        }
        return out;
      }

      var allWords = await runPass(wavsForAsr, ultraBoost ? 2 : 1);

      // Automatic fallback pass: if 0 words detected on non-empty audio, retry with
      // Ultra Far-Field Boost (+34 dB, lower silence gate) on denoised and raw audio.
      if (allWords.isEmpty && !ultraBoost) {
        allWords = await runPass(wavsForAsr, 2);
      }
      if (allWords.isEmpty && wavsForAsr != current.chunkPaths) {
        allWords = await runPass(current.chunkPaths, 2);
      }

      final transcriptText = TinyAsrEngine.formatWords(allWords);
      final words = allWords
          .map(
            (w) => TranscriptWord(
              text: w.text,
              start: w.start,
              end: w.end,
              join: w.join,
            ),
          )
          .toList();

      _jobProgress.remove(current.id);
      final emptyHint = transcriptText.isEmpty
          ? 'Không nhận diện được lời nói offline (${audioStats.qualityHint}). Hãy bấm "Nghe lại ghi âm" để kiểm tra, hoặc thử "Tách chữ bằng Gemini Audio (Online)" nếu người nói ở xa/phòng vang.'
          : null;
      current = current.copyWith(
        transcriptText: transcriptText,
        words: words,
        status: MeetingStatus.transcribed,
        errorMessage: emptyHint,
      );
      await saveMeeting(current);

      if (await modelMgr.isDiarizationReady() &&
          current.chunkPaths.isNotEmpty &&
          words.isNotEmpty) {
        current = await diarizeOnly(current, autoSummarizeAfter: false);
      }

      if (autoSummarize && current.transcriptText.isNotEmpty) {
        await summarizeOnly(current);
      }
    } catch (e) {
      _jobProgress.remove(current.id);
      await saveMeeting(
        current.copyWith(
          status: MeetingStatus.failed,
          errorMessage: 'Lỗi tách chữ: $e',
        ),
      );
    } finally {
      await worker?.dispose();
    }
  }

  /// Offline bilingual/multilingual pipeline:
  /// 1) Run speaker diarization first (if installed) to obtain clean per-speaker time spans
  /// 2) Run `tinylid` on each speaker span and route it to the matching installed `tinyasr` model
  Future<void> _transcribeMultilingualOffline(
    Meeting meeting, {
    required bool autoSummarize,
  }) async {
    final modelMgr = ref.read(modelManagerProvider);
    final installedMap = await modelMgr.installedLanguageModelPaths();
    if (installedMap.isEmpty || !await modelMgr.isLidReady()) {
      await saveMeeting(
        meeting.copyWith(
          status: MeetingStatus.failed,
          errorMessage:
              'Chế độ tự động đa ngôn ngữ cần model tinylid (~4 MB) và ít nhất 1 gói ngôn ngữ (VD: Việt + Anh). Vào Cài đặt để tải thêm.',
        ),
      );
      return;
    }

    var current = meeting;
    // Step 1: Diarize first so tinylid detects language per speaker turn cleanly
    if (await modelMgr.isDiarizationReady() &&
        current.speakerSegments.isEmpty &&
        current.chunkPaths.isNotEmpty) {
      current = await diarizeOnly(current, autoSummarizeAfter: false);
    }

    current = current.copyWith(
      status: MeetingStatus.transcribing,
      errorMessage: null,
    );
    _jobProgress[current.id] = 0.0;
    await saveMeeting(current);

    try {
      final corePaths = await modelMgr.getPaths(languageCode: 'vi');
      final segSpecs = [
        for (final s in current.speakerSegments)
          MultilingualSegmentSpec(start: s.start, end: s.end),
      ];

      final allWords = <TinyAsrWord>[];
      await for (final ev in TinyAsrWorker.transcribeMultilingualWavFiles(
        wavPaths: current.chunkPaths,
        langToModelPath: installedMap,
        vadModelPath: corePaths.vadPath,
        lidModelPath: corePaths.lidPath,
        paraModelPath: corePaths.paraPath,
        segments: segSpecs,
        fallbackLanguage: installedMap.containsKey('vi') ? 'vi' : installedMap.keys.first,
        threads: Platform.numberOfProcessors.clamp(2, 4),
        context: TinyAsrContext(
          title: current.title,
          description: current.participants,
          caption: current.contextNotes,
        ),
      )) {
        _jobProgress[current.id] = ev.progress;
        if (ev.newWords.isNotEmpty) {
          allWords.addAll(ev.newWords);
        }
        ref.invalidateSelf();
      }

      final transcriptText = TinyAsrEngine.formatWords(allWords);
      final words = allWords
          .map(
            (w) => TranscriptWord(
              text: w.text,
              start: w.start,
              end: w.end,
              join: w.join,
            ),
          )
          .toList();

      _jobProgress.remove(current.id);
      current = current.copyWith(
        transcriptText: transcriptText,
        words: words,
        status: MeetingStatus.transcribed,
      );
      await saveMeeting(current);

      if (autoSummarize && current.transcriptText.isNotEmpty) {
        await summarizeOnly(current);
      }
    } catch (e) {
      _jobProgress.remove(current.id);
      await saveMeeting(
        current.copyWith(
          status: MeetingStatus.failed,
          errorMessage: 'Lỗi tách chữ đa ngôn ngữ: $e',
        ),
      );
    }
  }

  Future<void> _transcribeWithGeminiAudio(
    Meeting meeting, {
    required bool autoSummarize,
  }) async {
    var current = meeting.copyWith(
      status: MeetingStatus.transcribing,
      errorMessage: null,
    );
    _jobProgress[current.id] = 0.0;
    await saveMeeting(current);

    try {
      final settings = await ref.read(llmServiceProvider).loadSettings();
      final text = await ref.read(llmServiceProvider).transcribeWithGeminiAudio(
            meeting: current,
            settings: settings,
            onProgress: (p) {
              _jobProgress[current.id] = p;
              ref.invalidateSelf();
            },
          );
      _jobProgress.remove(current.id);
      current = current.copyWith(
        transcriptText: text,
        words: const [],
        speakerSegments: const [],
        status: MeetingStatus.transcribed,
      );
      await saveMeeting(current);

      if (autoSummarize && text.isNotEmpty) {
        await summarizeOnly(current);
      }
    } catch (e) {
      _jobProgress.remove(current.id);
      await saveMeeting(
        current.copyWith(
          status: MeetingStatus.failed,
          errorMessage: 'Lỗi Gemini Audio: $e',
        ),
      );
    }
  }

  Future<Meeting> diarizeOnly(
    Meeting meeting, {
    int numSpeakers = -1,
    bool autoSummarizeAfter = false,
  }) async {
    final modelMgr = ref.read(modelManagerProvider);
    if (!await modelMgr.isDiarizationReady()) {
      final updated = meeting.copyWith(
        errorMessage:
            'Chưa tải model phân tách người nói (~31 MB). Nhấn "Tải model phân tách người nói" trong Cài đặt hoặc ngay trên tab Bản ghi.',
      );
      await saveMeeting(updated);
      return updated;
    }

    var current = meeting.copyWith(
      status: MeetingStatus.diarizing,
      errorMessage: null,
    );
    _jobProgress[meeting.id] = 0.0;
    await saveMeeting(current);

    try {
      final dPaths = await modelMgr.getDiarizationPaths();
      List<SpeakerSegment> detected = const [];
      await for (final ev in ref.read(diarizationServiceProvider).diarizeWavFiles(
            wavPaths: current.chunkPaths,
            segmentationModelPath: dPaths.segmentationPath,
            embeddingModelPath: dPaths.embeddingPath,
            numSpeakers: numSpeakers,
            numThreads: Platform.numberOfProcessors.clamp(2, 4),
          )) {
        _jobProgress[meeting.id] = ev.progress;
        if (ev.segments != null) {
          detected = ev.segments!;
        }
        ref.invalidateSelf();
      }

      _jobProgress.remove(meeting.id);
      current = current.copyWith(
        speakerSegments: detected,
        status: current.summaryMarkdown.isNotEmpty
            ? MeetingStatus.completed
            : MeetingStatus.transcribed,
      );
      await saveMeeting(current);

      if (autoSummarizeAfter) {
        await summarizeOnly(current);
      }
      return current;
    } catch (e) {
      _jobProgress.remove(meeting.id);
      final failed = current.copyWith(
        status: MeetingStatus.transcribed,
        errorMessage: 'Lỗi phân tách người nói: $e',
      );
      await saveMeeting(failed);
      return failed;
    }
  }

  Future<void> summarizeOnly(
    Meeting meeting, {
    String? overrideProfileId,
  }) async {
    final settings = await ref.read(llmServiceProvider).loadSettings();
    if (!settings.isConfigured) {
      await saveMeeting(
        meeting.copyWith(
          status: MeetingStatus.transcribed,
          errorMessage:
              'Chưa cấu hình nhà cung cấp AI. Vào Cài đặt → Thêm API Key (Gemini, Groq, OpenRouter, DeepSeek, Cloudflare...) rồi bấm Test.',
        ),
      );
      return;
    }

    var current = meeting.copyWith(
      status: MeetingStatus.summarizing,
      errorMessage: null,
    );
    await saveMeeting(current);

    try {
      final result = await ref.read(llmServiceProvider).summarizeMeeting(
            meeting: current,
            settings: settings,
            overrideProfileId: overrideProfileId,
          );
      await saveMeeting(
        current.copyWith(
          summaryMarkdown: result.text,
          summaryModelUsed: result.modelBadge,
          status: MeetingStatus.completed,
        ),
      );
    } catch (e) {
      await saveMeeting(
        current.copyWith(
          status: MeetingStatus.transcribed,
          errorMessage: 'Lỗi tóm tắt AI: $e',
        ),
      );
    }
  }
}

final meetingChatProvider = AsyncNotifierProvider.family<MeetingChatNotifier,
    List<MeetingChatMessage>, String>(
  MeetingChatNotifier.new,
);

class MeetingChatNotifier
    extends FamilyAsyncNotifier<List<MeetingChatMessage>, String> {
  bool _sending = false;
  bool get isSending => _sending;

  @override
  Future<List<MeetingChatMessage>> build(String arg) {
    return ref.read(databaseServiceProvider).listChatMessages(arg);
  }

  Future<String?> sendQuestion(
    Meeting meeting,
    String question, {
    String? overrideProfileId,
  }) async {
    final trimmed = question.trim();
    if (trimmed.isEmpty || _sending) return null;

    _sending = true;
    final db = ref.read(databaseServiceProvider);
    final history = await db.listChatMessages(meeting.id);

    final userMsg = MeetingChatMessage(
      id: const Uuid().v4(),
      meetingId: meeting.id,
      role: 'user',
      content: trimmed,
      createdAt: DateTime.now(),
    );
    await db.insertChatMessage(userMsg);
    state = AsyncData([...history, userMsg]);

    try {
      final settings = await ref.read(llmServiceProvider).loadSettings();
      final result = await ref.read(llmServiceProvider).chatWithMeeting(
            meeting: meeting,
            history: history,
            userMessage: trimmed,
            settings: settings,
            overrideProfileId: overrideProfileId,
          );
      final aiMsg = MeetingChatMessage(
        id: const Uuid().v4(),
        meetingId: meeting.id,
        role: 'assistant',
        content: '${result.text}\n\n*— ${result.modelBadge}*',
        createdAt: DateTime.now(),
      );
      await db.insertChatMessage(aiMsg);
      state = AsyncData(await db.listChatMessages(meeting.id));
      return null;
    } catch (e) {
      return e.toString();
    } finally {
      _sending = false;
    }
  }

  Future<void> clearHistory() async {
    await ref.read(databaseServiceProvider).clearChatMessages(arg);
    state = const AsyncData([]);
  }
}
