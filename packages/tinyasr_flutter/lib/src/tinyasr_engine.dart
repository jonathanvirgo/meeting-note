import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'tinyasr_bindings.dart';

class TinyAsrException implements Exception {
  TinyAsrException(this.message);
  final String message;

  @override
  String toString() => 'TinyAsrException: $message';
}

/// Optional context biasing hints to improve recognition of proper nouns and jargon.
class TinyAsrContext {
  const TinyAsrContext({
    this.title,
    this.description,
    this.caption,
    this.score = 0.0,
  });

  /// Highest priority (e.g. meeting title).
  final String? title;

  /// Medium priority (e.g. participant names, agenda).
  final String? description;

  /// Extra domain keywords.
  final String? caption;

  /// <= 0 uses tinyasr default (1.5).
  final double score;
}

class TinyAsrWord {
  const TinyAsrWord({
    required this.text,
    required this.start,
    required this.end,
    this.join = false,
  });

  factory TinyAsrWord.fromJson(Map<String, dynamic> json) {
    return TinyAsrWord(
      text: json['text'] as String,
      start: (json['start'] as num).toDouble(),
      end: (json['end'] as num).toDouble(),
      join: (json['join'] as bool?) ?? false,
    );
  }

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

/// Synchronous handle to loaded `tinyasr` models.
/// Prefer using [TinyAsrWorker] so heavy decoding runs in a background Isolate.
class TinyAsrEngine {
  TinyAsrEngine._(this._bindings, this._models);

  final TinyAsrBindings _bindings;
  ffi.Pointer<FfiModels> _models;
  bool _disposed = false;

  static TinyAsrEngine load({
    required String asrModelPath,
    required String vadModelPath,
    String? paraModelPath,
    int threads = 4,
    String? libraryPath,
  }) {
    final bindings = TinyAsrBindings.open(libraryPath: libraryPath);
    return using((arena) {
      final asrPtr = asrModelPath.toNativeUtf8(allocator: arena);
      final vadPtr = vadModelPath.toNativeUtf8(allocator: arena);
      final paraPtr = paraModelPath != null
          ? paraModelPath.toNativeUtf8(allocator: arena)
          : ffi.nullptr;
      const errLen = 512;
      final errPtr = arena<ffi.Uint8>(errLen).cast<Utf8>();

      final ptr = bindings.modelsLoad(
        asrPtr,
        vadPtr,
        paraPtr,
        threads,
        errPtr,
        errLen,
      );
      if (ptr == ffi.nullptr) {
        final msg = errPtr.toDartString();
        throw TinyAsrException(msg.isEmpty ? 'Failed to load tinyasr models' : msg);
      }
      return TinyAsrEngine._(bindings, ptr);
    });
  }

  int get version => _bindings.version();

  List<String> get languages {
    _ensureOpen();
    final ptr = _bindings.modelsLangs(_models);
    if (ptr == ffi.nullptr) return const [];
    try {
      final raw = ptr.toDartString();
      if (raw.isEmpty) return const [];
      return raw.split(',');
    } finally {
      _bindings.stringFree(ptr);
    }
  }

  /// Transcribe one or more sequential 16 kHz mono PCM16 WAV files (e.g. 60s chunks from
  /// a long meeting) in a single continuous full-context pass (~2-3 MiB RAM).
  List<TinyAsrWord> transcribeWavFiles(
    List<String> wavPaths, {
    String language = 'vi',
    int beam = 0,
    int enhanceMode = 1,
    TinyAsrContext? context,
    void Function(double progress, List<TinyAsrWord> newWords)? onProgress,
  }) {
    _ensureOpen();
    return using((arena) {
      const errLen = 512;
      final errPtr = arena<ffi.Uint8>(errLen).cast<Utf8>();
      final langPtr = language.toNativeUtf8(allocator: arena);

      final job = _bindings.fileNew(_models, langPtr, beam, errPtr, errLen);
      if (job == ffi.nullptr) {
        final msg = errPtr.toDartString();
        throw TinyAsrException(msg.isEmpty ? 'Failed to create file job' : msg);
      }

      try {
        _bindings.fileSetEnhance(job, enhanceMode);
        if (context != null) {
          final titlePtr = context.title != null
              ? context.title!.toNativeUtf8(allocator: arena)
              : ffi.nullptr;
          final descPtr = context.description != null
              ? context.description!.toNativeUtf8(allocator: arena)
              : ffi.nullptr;
          final capPtr = context.caption != null
              ? context.caption!.toNativeUtf8(allocator: arena)
              : ffi.nullptr;
          _bindings.fileSetContext(job, titlePtr, descPtr, capPtr, context.score);
        }

        final allWords = <TinyAsrWord>[];
        final totalFiles = wavPaths.isEmpty ? 1 : wavPaths.length;

        for (var idx = 0; idx < wavPaths.length; idx++) {
          final pathPtr = wavPaths[idx].toNativeUtf8(allocator: arena);
          final ok = _bindings.filePushWavFile(job, pathPtr, errPtr, errLen);
          if (ok == 0) {
            final msg = errPtr.toDartString();
            throw TinyAsrException(
              msg.isEmpty ? 'Failed pushing WAV ${wavPaths[idx]}' : msg,
            );
          }

          final batch = _drainNext(job);
          if (batch.isNotEmpty) {
            allWords.addAll(batch);
          }
          final fileFrac = (idx + 1) / totalFiles;
          final decodeFrac = _bindings.fileProgress(job).clamp(0.0, 1.0);
          onProgress?.call((fileFrac * decodeFrac).clamp(0.0, 0.98), batch);
        }

        _bindings.fileFinish(job);
        final tail = _drainNext(job);
        if (tail.isNotEmpty) {
          allWords.addAll(tail);
        }
        onProgress?.call(1.0, tail);
        return allWords;
      } finally {
        _bindings.fileFree(job);
      }
    });
  }

  /// Transcribe raw 16 kHz mono float32 samples in [-1.0, 1.0] directly from memory.
  List<TinyAsrWord> transcribeF32(
    Float32List samples, {
    String language = 'vi',
    int beam = 0,
    TinyAsrContext? context,
  }) {
    _ensureOpen();
    if (samples.isEmpty) return const [];
    return using((arena) {
      const errLen = 512;
      final errPtr = arena<ffi.Uint8>(errLen).cast<Utf8>();
      final langPtr = language.toNativeUtf8(allocator: arena);
      final job = _bindings.fileNew(_models, langPtr, beam, errPtr, errLen);
      if (job == ffi.nullptr) {
        throw TinyAsrException(errPtr.toDartString());
      }
      try {
        if (context != null) {
          _bindings.fileSetContext(
            job,
            context.title?.toNativeUtf8(allocator: arena) ?? ffi.nullptr,
            context.description?.toNativeUtf8(allocator: arena) ?? ffi.nullptr,
            context.caption?.toNativeUtf8(allocator: arena) ?? ffi.nullptr,
            context.score,
          );
        }
        final buf = arena<ffi.Float>(samples.length);
        buf.asTypedList(samples.length).setAll(0, samples);
        _bindings.filePushF32(job, buf, samples.length);
        final words = _drainNext(job);
        _bindings.fileFinish(job);
        words.addAll(_drainNext(job));
        return words;
      } finally {
        _bindings.fileFree(job);
      }
    });
  }

  /// Transcribe raw 16 kHz mono signed 16-bit PCM samples directly from memory.
  List<TinyAsrWord> transcribePcm16(
    Int16List pcm16, {
    String language = 'vi',
    int beam = 0,
    TinyAsrContext? context,
  }) {
    _ensureOpen();
    return using((arena) {
      const errLen = 512;
      final errPtr = arena<ffi.Uint8>(errLen).cast<Utf8>();
      final langPtr = language.toNativeUtf8(allocator: arena);
      final job = _bindings.fileNew(_models, langPtr, beam, errPtr, errLen);
      if (job == ffi.nullptr) {
        throw TinyAsrException(errPtr.toDartString());
      }
      try {
        if (context != null) {
          _bindings.fileSetContext(
            job,
            context.title?.toNativeUtf8(allocator: arena) ?? ffi.nullptr,
            context.description?.toNativeUtf8(allocator: arena) ?? ffi.nullptr,
            context.caption?.toNativeUtf8(allocator: arena) ?? ffi.nullptr,
            context.score,
          );
        }
        final buf = arena<ffi.Int16>(pcm16.length);
        buf.asTypedList(pcm16.length).setAll(0, pcm16);
        _bindings.filePushPcm16(job, buf, pcm16.length);
        final words = _drainNext(job);
        _bindings.fileFinish(job);
        words.addAll(_drainNext(job));
        return words;
      } finally {
        _bindings.fileFree(job);
      }
    });
  }

  List<TinyAsrWord> _drainNext(ffi.Pointer<FfiFileJob> job) {
    final result = <TinyAsrWord>[];
    while (true) {
      final jsonPtr = _bindings.fileNext(job);
      if (jsonPtr == ffi.nullptr) break;
      final decoded = jsonDecode(jsonPtr.toDartString()) as List<dynamic>;
      for (final item in decoded) {
        result.add(TinyAsrWord.fromJson(item as Map<String, dynamic>));
      }
    }
    return result;
  }

  /// Join words into readable text respecting `join` flags and `\n` / `\n\n` markers from tinypar.
  static String formatWords(List<TinyAsrWord> words) {
    final sb = StringBuffer();
    for (final w in words) {
      final s = sb.toString();
      if (s.isNotEmpty && !w.join && !s.endsWith('\n')) {
        sb.write(' ');
      }
      sb.write(w.text);
    }
    return sb.toString().trim();
  }

  void _ensureOpen() {
    if (_disposed || _models == ffi.nullptr) {
      throw StateError('TinyAsrEngine has been disposed');
    }
  }

  void dispose() {
    if (!_disposed && _models != ffi.nullptr) {
      _bindings.modelsFree(_models);
      _models = ffi.nullptr;
      _disposed = true;
    }
  }
}

class TinyLidResult {
  const TinyLidResult({required this.language, required this.probability});
  final String language;
  final double probability;
}

/// Spoken language identification (`tinylid`, 78 languages, ~4 MB) with Silero VAD filtering.
class TinyLidEngine {
  TinyLidEngine._(this._bindings, this._lid);

  final TinyAsrBindings _bindings;
  ffi.Pointer<FfiLid> _lid;
  bool _disposed = false;

  static TinyLidEngine load({
    required String lidModelPath,
    String? vadModelPath,
    int threads = 2,
    String? libraryPath,
  }) {
    final bindings = TinyAsrBindings.open(libraryPath: libraryPath);
    return using((arena) {
      final lidPtr = lidModelPath.toNativeUtf8(allocator: arena);
      final vadPtr = vadModelPath != null
          ? vadModelPath.toNativeUtf8(allocator: arena)
          : ffi.nullptr;
      const errLen = 512;
      final errPtr = arena<ffi.Uint8>(errLen).cast<Utf8>();
      final ptr = bindings.lidLoad(lidPtr, vadPtr, threads, errPtr, errLen);
      if (ptr == ffi.nullptr) {
        final msg = errPtr.toDartString();
        throw TinyAsrException(msg.isEmpty ? 'Failed to load tinylid' : msg);
      }
      return TinyLidEngine._(bindings, ptr);
    });
  }

  /// Detects the spoken language among [candidates] (e.g. `['vi', 'en', 'ja']`) in 16 kHz mono float32 audio.
  /// Returns null if only silence/noise is present.
  TinyLidResult? detectF32(
    Float32List samples, {
    required List<String> candidates,
  }) {
    if (_disposed || _lid == ffi.nullptr || samples.isEmpty) return null;
    return using((arena) {
      final buf = arena<ffi.Float>(samples.length);
      buf.asTypedList(samples.length).setAll(0, samples);
      final candPtr = candidates.join(',').toNativeUtf8(allocator: arena);
      const outLen = 64;
      final outPtr = arena<ffi.Uint8>(outLen).cast<Utf8>();
      final probPtr = arena<ffi.Float>();

      final rc = _bindings.lidDetectF32(
        _lid,
        buf,
        samples.length,
        candPtr,
        outPtr,
        outLen,
        probPtr,
      );
      if (rc != 1) return null;
      return TinyLidResult(
        language: outPtr.toDartString(),
        probability: probPtr.value,
      );
    });
  }

  void dispose() {
    if (!_disposed && _lid != ffi.nullptr) {
      _bindings.lidFree(_lid);
      _lid = ffi.nullptr;
      _disposed = true;
    }
  }
}
