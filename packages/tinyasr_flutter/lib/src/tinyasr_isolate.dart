import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'tinyasr_engine.dart';

class TinyAsrProgressEvent {
  const TinyAsrProgressEvent({
    required this.progress,
    required this.newWords,
    this.isDone = false,
  });

  final double progress;
  final List<TinyAsrWord> newWords;
  final bool isDone;
}

class MultilingualSegmentSpec {
  const MultilingualSegmentSpec({required this.start, required this.end});
  final double start;
  final double end;
}

/// Runs `tinyasr` (and optionally `tinylid` for multilingual per-turn routing) in a
/// dedicated background Isolate so Flutter UI stays smooth during long meetings.
class TinyAsrWorker {
  TinyAsrWorker._(this._isolate, this._sendPort);

  final Isolate _isolate;
  final SendPort _sendPort;
  bool _closed = false;

  static Future<TinyAsrWorker> spawn({
    required String asrModelPath,
    required String vadModelPath,
    String? paraModelPath,
    int threads = 4,
    String? libraryPath,
  }) async {
    final readyPort = ReceivePort();
    final isolate = await Isolate.spawn(
      _workerEntry,
      _InitConfig(
        replyPort: readyPort.sendPort,
        asrModelPath: asrModelPath,
        vadModelPath: vadModelPath,
        paraModelPath: paraModelPath,
        threads: threads,
        libraryPath: libraryPath,
      ),
    );

    final response = await readyPort.first;
    readyPort.close();

    if (response is String) {
      isolate.kill(priority: Isolate.immediate);
      throw TinyAsrException(response);
    }
    return TinyAsrWorker._(isolate, response as SendPort);
  }

  /// One-shot multilingual offline transcription in a background Isolate:
  /// - Loads `tinylid.bin` (~4 MB) + Silero VAD
  /// - For each time segment (from speaker diarization, or automatic 20s windows if none),
  ///   detects the spoken language among [langToModelPath.keys] (e.g. `vi`, `en`, `ja`, `ko`, `zh`)
  /// - Lazily caches each `.tzf` model needed and transcribes the segment with accurate
  ///   global timestamps (`word.start + segment.start`).
  static Stream<TinyAsrProgressEvent> transcribeMultilingualWavFiles({
    required List<String> wavPaths,
    required Map<String, String> langToModelPath,
    required String vadModelPath,
    required String lidModelPath,
    String? paraModelPath,
    List<MultilingualSegmentSpec> segments = const [],
    String fallbackLanguage = 'vi',
    int threads = 4,
    TinyAsrContext? context,
    String? libraryPath,
  }) {
    final controller = StreamController<TinyAsrProgressEvent>();
    final port = ReceivePort();

    Isolate.spawn(
      _multilingualIsolateEntry,
      {
        'replyPort': port.sendPort,
        'wavPaths': wavPaths,
        'langToModelPath': langToModelPath,
        'vadModelPath': vadModelPath,
        'lidModelPath': lidModelPath,
        'paraModelPath': paraModelPath,
        'segments': [
          for (final s in segments) {'start': s.start, 'end': s.end},
        ],
        'fallbackLanguage': fallbackLanguage,
        'threads': threads,
        'libraryPath': libraryPath,
        if (context != null)
          'context': {
            'title': context.title,
            'description': context.description,
            'caption': context.caption,
            'score': context.score,
          },
      },
    ).catchError((Object err) {
      controller.addError(err);
      controller.close();
      port.close();
      return Isolate.current;
    });

    port.listen((msg) {
      if (msg is! Map<String, dynamic>) return;
      final type = msg['type'] as String;
      if (type == 'progress') {
        final rawWords = (msg['words'] as List<dynamic>)
            .cast<Map<String, dynamic>>()
            .map(TinyAsrWord.fromJson)
            .toList();
        controller.add(
          TinyAsrProgressEvent(
            progress: (msg['progress'] as num).toDouble(),
            newWords: rawWords,
          ),
        );
      } else if (type == 'done') {
        controller.add(
          const TinyAsrProgressEvent(
            progress: 1.0,
            newWords: [],
            isDone: true,
          ),
        );
        port.close();
        controller.close();
      } else if (type == 'error') {
        controller.addError(TinyAsrException(msg['message'] as String));
        port.close();
        controller.close();
      }
    });

    return controller.stream;
  }

  Stream<TinyAsrProgressEvent> transcribeWavFiles(
    List<String> wavPaths, {
    String language = 'vi',
    int beam = 0,
    int enhanceMode = 1,
    TinyAsrContext? context,
  }) {
    if (_closed) {
      throw StateError('TinyAsrWorker has been closed');
    }
    final controller = StreamController<TinyAsrProgressEvent>();
    final port = ReceivePort();

    port.listen((msg) {
      if (msg is Map<String, dynamic>) {
        final type = msg['type'] as String;
        if (type == 'progress') {
          final rawWords = (msg['words'] as List<dynamic>)
              .cast<Map<String, dynamic>>()
              .map(TinyAsrWord.fromJson)
              .toList();
          controller.add(
            TinyAsrProgressEvent(
              progress: (msg['progress'] as num).toDouble(),
              newWords: rawWords,
            ),
          );
        } else if (type == 'done') {
          controller.add(
            const TinyAsrProgressEvent(
              progress: 1.0,
              newWords: [],
              isDone: true,
            ),
          );
          port.close();
          controller.close();
        } else if (type == 'error') {
          controller.addError(TinyAsrException(msg['message'] as String));
          port.close();
          controller.close();
        }
      }
    });

    _sendPort.send({
      'cmd': 'transcribe',
      'replyPort': port.sendPort,
      'wavPaths': wavPaths,
      'language': language,
      'beam': beam,
      'enhanceMode': enhanceMode,
      if (context != null)
        'context': {
          'title': context.title,
          'description': context.description,
          'caption': context.caption,
          'score': context.score,
        },
    });

    return controller.stream;
  }

  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    _sendPort.send({'cmd': 'dispose'});
    _isolate.kill(priority: Isolate.beforeNextEvent);
  }
}

class _InitConfig {
  const _InitConfig({
    required this.replyPort,
    required this.asrModelPath,
    required this.vadModelPath,
    this.paraModelPath,
    required this.threads,
    this.libraryPath,
  });

  final SendPort replyPort;
  final String asrModelPath;
  final String vadModelPath;
  final String? paraModelPath;
  final int threads;
  final String? libraryPath;
}

void _workerEntry(_InitConfig cfg) {
  final TinyAsrEngine engine;
  try {
    engine = TinyAsrEngine.load(
      asrModelPath: cfg.asrModelPath,
      vadModelPath: cfg.vadModelPath,
      paraModelPath: cfg.paraModelPath,
      threads: cfg.threads,
      libraryPath: cfg.libraryPath,
    );
  } catch (e) {
    cfg.replyPort.send(e.toString());
    return;
  }

  final commandPort = ReceivePort();
  cfg.replyPort.send(commandPort.sendPort);

  commandPort.listen((message) {
    if (message is! Map<String, dynamic>) return;
    final cmd = message['cmd'] as String?;
    if (cmd == 'dispose') {
      engine.dispose();
      commandPort.close();
      return;
    }
    if (cmd == 'transcribe') {
      final replyPort = message['replyPort'] as SendPort;
      final wavPaths = (message['wavPaths'] as List<dynamic>).cast<String>();
      final language = message['language'] as String? ?? 'vi';
      final beam = message['beam'] as int? ?? 0;
      final enhanceMode = message['enhanceMode'] as int? ?? 1;
      final ctxMap = message['context'] as Map<String, dynamic>?;
      final context = ctxMap == null
          ? null
          : TinyAsrContext(
              title: ctxMap['title'] as String?,
              description: ctxMap['description'] as String?,
              caption: ctxMap['caption'] as String?,
              score: (ctxMap['score'] as num?)?.toDouble() ?? 0.0,
            );
      try {
        engine.transcribeWavFiles(
          wavPaths,
          language: language,
          beam: beam,
          enhanceMode: enhanceMode,
          context: context,
          onProgress: (progress, words) {
            replyPort.send({
              'type': 'progress',
              'progress': progress,
              'words': words.map((w) => w.toJson()).toList(),
            });
          },
        );
        replyPort.send({'type': 'done'});
      } catch (e) {
        replyPort.send({'type': 'error', 'message': e.toString()});
      }
    }
  });
}

void _multilingualIsolateEntry(Map<String, dynamic> args) {
  final replyPort = args['replyPort'] as SendPort;
  final wavPaths = (args['wavPaths'] as List<dynamic>).cast<String>();
  final langToModelPath =
      (args['langToModelPath'] as Map).cast<String, String>();
  final vadModelPath = args['vadModelPath'] as String;
  final lidModelPath = args['lidModelPath'] as String;
  final paraModelPath = args['paraModelPath'] as String?;
  final rawSegments = (args['segments'] as List<dynamic>)
      .cast<Map<String, dynamic>>();
  final fallbackLang = args['fallbackLanguage'] as String? ?? 'vi';
  final threads = args['threads'] as int? ?? 4;
  final libraryPath = args['libraryPath'] as String?;
  final ctxMap = args['context'] as Map<String, dynamic>?;
  final context = ctxMap == null
      ? null
      : TinyAsrContext(
          title: ctxMap['title'] as String?,
          description: ctxMap['description'] as String?,
          caption: ctxMap['caption'] as String?,
          score: (ctxMap['score'] as num?)?.toDouble() ?? 0.0,
        );

  final loadedByPath = <String, TinyAsrEngine>{};
  TinyLidEngine? lid;

  try {
    final samples = _readAllWav16kMono(wavPaths);
    if (samples.isEmpty) {
      replyPort.send({'type': 'done'});
      return;
    }

    final totalSec = samples.length / 16000.0;
    final candidates = langToModelPath.keys.toList();
    if (candidates.isEmpty) {
      throw TinyAsrException('No ASR language models available');
    }

    // Build segments: use speaker diarization turns if available, else 20s windows.
    final segs = <(double, double)>[];
    if (rawSegments.isNotEmpty) {
      for (final s in rawSegments) {
        final st = (s['start'] as num).toDouble().clamp(0.0, totalSec);
        final en = (s['end'] as num).toDouble().clamp(st, totalSec);
        if (en - st >= 0.25) segs.add((st, en));
      }
    }
    if (segs.isEmpty) {
      const win = 20.0;
      for (var t = 0.0; t < totalSec; t += win) {
        segs.add((t, (t + win).clamp(0.0, totalSec)));
      }
    }

    lid = TinyLidEngine.load(
      lidModelPath: lidModelPath,
      vadModelPath: vadModelPath,
      threads: threads.clamp(1, 2),
      libraryPath: libraryPath,
    );

    TinyAsrEngine engineForLang(String lang) {
      final path = langToModelPath[lang] ?? langToModelPath[fallbackLang]!;
      return loadedByPath.putIfAbsent(
        path,
        () => TinyAsrEngine.load(
          asrModelPath: path,
          vadModelPath: vadModelPath,
          paraModelPath: paraModelPath,
          threads: threads,
          libraryPath: libraryPath,
        ),
      );
    }

    var lastDetectedLang =
        langToModelPath.containsKey(fallbackLang) ? fallbackLang : candidates.first;

    for (var i = 0; i < segs.length; i++) {
      final (st, en) = segs[i];
      // Add 150ms padding on edges so boundary syllables aren't clipped
      final padStart = (st - 0.15).clamp(0.0, totalSec);
      final padEnd = (en + 0.15).clamp(padStart, totalSec);
      final sIdx = (padStart * 16000).round().clamp(0, samples.length);
      final eIdx = (padEnd * 16000).round().clamp(sIdx, samples.length);
      if (eIdx - sIdx < 1600) continue;

      final slice = Float32List.sublistView(samples, sIdx, eIdx);

      // Detect language for this speaker turn (keep previous lang if clip is very short or low confidence)
      var lang = lastDetectedLang;
      if (candidates.length == 1) {
        lang = candidates.first;
      } else if (slice.length >= 12000) {
        final det = lid.detectF32(slice, candidates: candidates);
        if (det != null &&
            langToModelPath.containsKey(det.language) &&
            det.probability >= 0.35) {
          lang = det.language;
          lastDetectedLang = lang;
        }
      }

      final engine = engineForLang(lang);
      final rawWords = engine.transcribeF32(
        slice,
        language: lang,
        context: context,
      );

      final shifted = [
        for (final w in rawWords)
          TinyAsrWord(
            text: w.text,
            start: w.start + padStart,
            end: w.end + padStart,
            join: w.join,
          ).toJson(),
      ];

      replyPort.send({
        'type': 'progress',
        'progress': ((i + 1) / segs.length).clamp(0.0, 0.99),
        'words': shifted,
      });
    }

    replyPort.send({'type': 'done'});
  } catch (e) {
    replyPort.send({'type': 'error', 'message': e.toString()});
  } finally {
    lid?.dispose();
    for (final e in loadedByPath.values) {
      e.dispose();
    }
  }
}

Float32List _readAllWav16kMono(List<String> wavPaths) {
  final chunks = <Float32List>[];
  var total = 0;
  for (final path in wavPaths) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final bytes = file.readAsBytesSync();
    if (bytes.length < 44) continue;
    final bd = ByteData.sublistView(bytes);
    var pos = 12;
    var dataOffset = 44;
    var dataLen = bytes.length - 44;
    while (pos + 8 <= bytes.length) {
      final id = String.fromCharCodes(bytes.sublist(pos, pos + 4));
      final size = bd.getUint32(pos + 4, Endian.little);
      pos += 8;
      if (id == 'data') {
        dataOffset = pos;
        dataLen = size.clamp(0, bytes.length - pos);
        break;
      }
      pos += size + (size % 2);
    }
    final count = dataLen ~/ 2;
    final floats = Float32List(count);
    for (var i = 0; i < count; i++) {
      floats[i] = bd.getInt16(dataOffset + i * 2, Endian.little) / 32768.0;
    }
    chunks.add(floats);
    total += count;
  }
  final merged = Float32List(total);
  var off = 0;
  for (final c in chunks) {
    merged.setAll(off, c);
    off += c.length;
  }
  return merged;
}
