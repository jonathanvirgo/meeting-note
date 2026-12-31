import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class AsrLanguagePack {
  const AsrLanguagePack({
    required this.code,
    required this.label,
    required this.gzFileName,
    required this.sizeHint,
  });

  final String code;
  final String label;
  final String gzFileName;
  final String sizeHint;

  String get extractedFileName => gzFileName.replaceFirst(RegExp(r'\.gz$'), '');
}

class ModelPaths {
  const ModelPaths({
    required this.asrPath,
    required this.vadPath,
    required this.paraPath,
    required this.lidPath,
  });

  final String asrPath;
  final String vadPath;
  final String paraPath;
  final String lidPath;
}

class DiarizationModelPaths {
  const DiarizationModelPaths({
    required this.segmentationPath,
    required this.embeddingPath,
  });

  final String segmentationPath;
  final String embeddingPath;
}

class ModelDownloadProgress {
  const ModelDownloadProgress({
    required this.label,
    required this.fraction,
  });

  final String label;
  final double fraction;
}

/// Manages downloading, validating, and extracting:
/// 1) Core tinyasr bundle (`vi.tzf`, `silero_vad.onnx`, `tinypar.tpar`, `tinylid.bin`)
/// 2) Optional foreign language packs (`en`, `zh`, `ja`, `ko`, `fr`, `de`)
/// 3) Optional Speaker Diarization bundle (`pyannote-segmentation-3-0` + `3dspeaker` embedding, ~45 MB)
class ModelManagerService {
  static const _tinyAsrBaseUrl =
      'https://raw.githubusercontent.com/dkaraush/tinyasr/main/models';
  static const _pyannoteUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2';
  static const _embeddingUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx';
  static const _gtcrnUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/speech-enhancement-models/gtcrn_simple.onnx';

  // Minimum valid extracted file sizes (bytes) to reject 0-byte or truncated files
  static const int minAsrBytes = 10 * 1024 * 1024; // >= 10 MB
  static const int minVadBytes = 500 * 1024; // >= 500 KB
  static const int minParaBytes = 100 * 1024; // >= 100 KB
  static const int minLidBytes = 1 * 1024 * 1024; // >= 1 MB
  static const int minSegBytes = 1 * 1024 * 1024; // >= 1 MB (pyannote model.onnx ~5.9 MB)
  static const int minEmbBytes = 30 * 1024 * 1024; // >= 30 MB (3dspeaker ~39.6 MB)
  static const int minGtcrnBytes = 200 * 1024; // >= 200 KB (gtcrn_simple.onnx ~535 KB)

  /// Prevents concurrent download streams from racing on the same target files.
  static final Set<String> _activeLocks = <String>{};

  static const supportedLanguages = <AsrLanguagePack>[
    AsrLanguagePack(
      code: 'vi',
      label: 'Tiếng Việt',
      gzFileName: 'vi.tzf.gz',
      sizeHint: '35 MB',
    ),
    AsrLanguagePack(
      code: 'en',
      label: 'Tiếng Anh (EN / ES / IT / PT)',
      gzFileName: 'en-es-it-pt.tzf.gz',
      sizeHint: '32 MB',
    ),
    AsrLanguagePack(
      code: 'zh',
      label: 'Tiếng Trung (Mandarin)',
      gzFileName: 'zh.tzf.gz',
      sizeHint: '37 MB',
    ),
    AsrLanguagePack(
      code: 'ja',
      label: 'Tiếng Nhật',
      gzFileName: 'ja.tzf.gz',
      sizeHint: '39 MB',
    ),
    AsrLanguagePack(
      code: 'ko',
      label: 'Tiếng Hàn',
      gzFileName: 'ko.tzf.gz',
      sizeHint: '38 MB',
    ),
    AsrLanguagePack(
      code: 'fr',
      label: 'Tiếng Pháp / Đức (FR / DE)',
      gzFileName: 'fr-de.tzf.gz',
      sizeHint: '32 MB',
    ),
  ];

  static AsrLanguagePack packForCode(String code) {
    final lower = code.toLowerCase();
    if (lower == 'de') {
      return supportedLanguages.firstWhere((l) => l.code == 'fr');
    }
    return supportedLanguages.firstWhere(
      (l) => l.code == lower,
      orElse: () => supportedLanguages.first,
    );
  }

  static bool isValidFile(String path, int minBytes) {
    final f = File(path);
    if (!f.existsSync()) return false;
    try {
      return f.lengthSync() >= minBytes;
    } catch (_) {
      return false;
    }
  }

  Future<Directory> _modelsDir() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'tinyasr_models'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<ModelPaths> getPaths({String languageCode = 'vi'}) async {
    final dir = await _modelsDir();
    final pack = packForCode(languageCode);
    return ModelPaths(
      asrPath: p.join(dir.path, pack.extractedFileName),
      vadPath: p.join(dir.path, 'silero_vad.onnx'),
      paraPath: p.join(dir.path, 'tinypar.tpar'),
      lidPath: p.join(dir.path, 'tinylid.bin'),
    );
  }

  Future<DiarizationModelPaths> getDiarizationPaths() async {
    final dir = await _modelsDir();
    return DiarizationModelPaths(
      segmentationPath: p.join(dir.path, 'pyannote_segmentation_3_0.onnx'),
      embeddingPath: p.join(
        dir.path,
        '3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx',
      ),
    );
  }

  Future<bool> isReady() async {
    final paths = await getPaths(languageCode: 'vi');
    return isValidFile(paths.asrPath, minAsrBytes) &&
        isValidFile(paths.vadPath, minVadBytes) &&
        isValidFile(paths.paraPath, minParaBytes);
  }

  Future<bool> isLanguageDownloaded(String code) async {
    final paths = await getPaths(languageCode: code);
    return isValidFile(paths.asrPath, minAsrBytes);
  }

  Future<bool> isLidReady() async {
    final paths = await getPaths();
    return isValidFile(paths.lidPath, minLidBytes) &&
        isValidFile(paths.vadPath, minVadBytes);
  }

  /// Returns map of `{langCode: modelFilePath}` for all valid downloaded ASR language packs.
  Future<Map<String, String>> installedLanguageModelPaths() async {
    final dir = await _modelsDir();
    final result = <String, String>{};
    for (final pack in supportedLanguages) {
      final path = p.join(dir.path, pack.extractedFileName);
      if (isValidFile(path, minAsrBytes)) {
        result[pack.code] = path;
        if (pack.code == 'fr') {
          result['de'] = path;
        }
      }
    }
    return result;
  }

  Future<bool> isDiarizationReady() async {
    final paths = await getDiarizationPaths();
    return isValidFile(paths.segmentationPath, minSegBytes) &&
        isValidFile(paths.embeddingPath, minEmbBytes);
  }

  Future<String> getDenoiserPath() async {
    final dir = await _modelsDir();
    return p.join(dir.path, 'gtcrn_simple.onnx');
  }

  Future<bool> isDenoiserReady() async {
    return isValidFile(await getDenoiserPath(), minGtcrnBytes);
  }

  /// Downloads the ~535 KB GTCRN neural speech denoiser ONNX model if not yet installed.
  Future<String?> ensureDenoiserDownloaded() async {
    final outPath = await getDenoiserPath();
    if (isValidFile(outPath, minGtcrnBytes)) return outPath;
    if (!_activeLocks.add('gtcrn')) return null;

    final client = http.Client();
    final tempPath = _uniqueTempPath(outPath);
    try {
      await for (final _ in _downloadFile(client, _gtcrnUrl, tempPath)) {}
      await _safeReplaceFile(tempPath, outPath, minBytes: minGtcrnBytes);
      return outPath;
    } catch (_) {
      return null;
    } finally {
      await _deleteIfExists(tempPath);
      client.close();
      _activeLocks.remove('gtcrn');
    }
  }

  /// Returns total size in bytes of installed diarization models (0 if incomplete).
  Future<int> diarizationInstalledBytes() async {
    if (!await isDiarizationReady()) return 0;
    final paths = await getDiarizationPaths();
    return File(paths.segmentationPath).lengthSync() +
        File(paths.embeddingPath).lengthSync();
  }

  /// Deletes diarization files (and leftover temp files) so user can force a clean re-download.
  Future<void> clearDiarizationModels() async {
    final paths = await getDiarizationPaths();
    await _deleteIfExists(paths.segmentationPath);
    await _deleteIfExists(paths.embeddingPath);
    await _cleanupLeftoverTemps();
  }

  /// Downloads core Vietnamese + VAD + Paragrapher + Language ID (`tinylid.bin`) bundle.
  Stream<ModelDownloadProgress> ensureDownloaded() async* {
    if (!_activeLocks.add('core')) {
      throw StateError('Đang có tiến trình tải bộ model tiếng Việt chạy sẵn.');
    }
    final paths = await getPaths(languageCode: 'vi');
    final items = <(String, String, String, int)>[
      ('vi.tzf.gz', paths.asrPath, 'Model tiếng Việt (35 MB)', minAsrBytes),
      ('silero_vad.onnx.gz', paths.vadPath, 'Silero VAD (2 MB)', minVadBytes),
      ('tinypar.tpar.gz', paths.paraPath, 'Chia đoạn văn bản (0.7 MB)', minParaBytes),
      ('tinylid.bin.gz', paths.lidPath, 'Nhận diện ngôn ngữ tinylid (4 MB)', minLidBytes),
    ];

    final client = http.Client();
    try {
      for (var idx = 0; idx < items.length; idx++) {
        final (gzName, outPath, label, minBytes) = items[idx];
        if (isValidFile(outPath, minBytes)) {
          yield ModelDownloadProgress(
            label: '$label (đã có)',
            fraction: (idx + 1) / items.length,
          );
          continue;
        }

        final tempGz = _uniqueTempPath('$outPath.gz');
        try {
          await for (final frac in _downloadFile(
            client,
            '$_tinyAsrBaseUrl/$gzName',
            tempGz,
          )) {
            yield ModelDownloadProgress(
              label: 'Đang tải $label...',
              fraction: ((idx + frac * 0.9) / items.length).clamp(0.0, 1.0),
            );
          }

          yield ModelDownloadProgress(
            label: 'Đang giải nén $label...',
            fraction: ((idx + 0.95) / items.length).clamp(0.0, 1.0),
          );

          await _gunzipAtomic(tempGz, outPath, minBytes: minBytes);
        } finally {
          await _deleteIfExists(tempGz);
        }
      }
      yield const ModelDownloadProgress(label: 'Sẵn sàng', fraction: 1.0);
    } finally {
      client.close();
      _activeLocks.remove('core');
    }
  }

  /// Downloads an additional foreign language ASR pack (e.g. `en`, `zh`, `ja`, `ko`, `fr`)
  /// plus `tinylid.bin` if not yet present.
  Stream<ModelDownloadProgress> downloadLanguagePack(String code) async* {
    final pack = packForCode(code);
    final lockKey = 'lang_${pack.code}';
    if (!_activeLocks.add(lockKey)) {
      throw StateError('Đang tải gói ${pack.label}, vui lòng chờ hoàn tất.');
    }
    final paths = await getPaths(languageCode: pack.code);
    final client = http.Client();
    try {
      if (!isValidFile(paths.lidPath, minLidBytes)) {
        final tempLid = _uniqueTempPath('${paths.lidPath}.gz');
        try {
          await for (final frac in _downloadFile(
            client,
            '$_tinyAsrBaseUrl/tinylid.bin.gz',
            tempLid,
          )) {
            yield ModelDownloadProgress(
              label: 'Đang tải tinylid (~4 MB)...',
              fraction: frac * 0.15,
            );
          }
          await _gunzipAtomic(tempLid, paths.lidPath, minBytes: minLidBytes);
        } finally {
          await _deleteIfExists(tempLid);
        }
      }

      if (!isValidFile(paths.asrPath, minAsrBytes)) {
        final tempAsr = _uniqueTempPath('${paths.asrPath}.gz');
        try {
          await for (final frac in _downloadFile(
            client,
            '$_tinyAsrBaseUrl/${pack.gzFileName}',
            tempAsr,
          )) {
            yield ModelDownloadProgress(
              label: 'Đang tải ${pack.label} (${pack.sizeHint})...',
              fraction: 0.15 + frac * 0.8,
            );
          }
          yield ModelDownloadProgress(
            label: 'Đang giải nén ${pack.label}...',
            fraction: 0.97,
          );
          await _gunzipAtomic(tempAsr, paths.asrPath, minBytes: minAsrBytes);
        } finally {
          await _deleteIfExists(tempAsr);
        }
      }

      yield ModelDownloadProgress(
        label: 'Đã tải ${pack.label}',
        fraction: 1.0,
      );
    } finally {
      client.close();
      _activeLocks.remove(lockKey);
    }
  }

  /// Downloads and extracts the offline speaker diarization models (~45 MB total).
  Stream<ModelDownloadProgress> ensureDiarizationDownloaded() async* {
    if (!_activeLocks.add('diarization')) {
      throw StateError('Đang tải model phân tách người nói, vui lòng chờ hoàn tất.');
    }
    final paths = await getDiarizationPaths();
    final client = http.Client();
    try {
      // 1) Pyannote 3.0 segmentation (~6.6 MB .tar.bz2 -> ~5.9 MB model.onnx)
      if (!isValidFile(paths.segmentationPath, minSegBytes)) {
        await _deleteIfExists(paths.segmentationPath);
        final tempTar = _uniqueTempPath('${paths.segmentationPath}.tar.bz2');
        final tempSeg = _uniqueTempPath('${paths.segmentationPath}.tmp');
        try {
          await for (final frac in _downloadFile(client, _pyannoteUrl, tempTar)) {
            yield ModelDownloadProgress(
              label: 'Đang tải Pyannote Segmentation (~7 MB)...',
              fraction: frac * 0.30,
            );
          }

          yield const ModelDownloadProgress(
            label: 'Đang giải nén Pyannote Segmentation...',
            fraction: 0.35,
          );

          // Decode bzip2 + tar off the UI thread so the screen stays responsive
          await Isolate.run(() => _extractPyannoteOnnxSync(tempTar, tempSeg));
          await _safeReplaceFile(tempSeg, paths.segmentationPath, minBytes: minSegBytes);
        } finally {
          await _deleteIfExists(tempTar);
          await _deleteIfExists(tempSeg);
        }
      }

      // 2) 3D-Speaker embedding model (~38 MB .onnx)
      if (!isValidFile(paths.embeddingPath, minEmbBytes)) {
        await _deleteIfExists(paths.embeddingPath);
        final tempEmb = _uniqueTempPath('${paths.embeddingPath}.part');
        try {
          await for (final frac in _downloadFile(client, _embeddingUrl, tempEmb)) {
            yield ModelDownloadProgress(
              label: 'Đang tải Speaker Embedding (~38 MB)...',
              fraction: 0.40 + frac * 0.58,
            );
          }
          await _safeReplaceFile(tempEmb, paths.embeddingPath, minBytes: minEmbBytes);
        } finally {
          await _deleteIfExists(tempEmb);
        }
      }

      // Final integrity check before reporting ready
      if (!await isDiarizationReady()) {
        throw Exception('File model phân tách người nói không đạt dung lượng hợp lệ sau khi tải.');
      }

      yield const ModelDownloadProgress(
        label: 'Model phân tách người nói sẵn sàng',
        fraction: 1.0,
      );
    } finally {
      client.close();
      _activeLocks.remove('diarization');
    }
  }

  String _uniqueTempPath(String prefix) =>
      '$prefix.${DateTime.now().microsecondsSinceEpoch}.tmp';

  Future<void> _gunzipAtomic(
    String gzPath,
    String outPath, {
    required int minBytes,
  }) async {
    final tmpOut = _uniqueTempPath(outPath);
    try {
      await Isolate.run(() {
        final compressed = File(gzPath).readAsBytesSync();
        final decompressed = gzip.decode(compressed);
        File(tmpOut).writeAsBytesSync(decompressed, flush: true);
      });
      await _safeReplaceFile(tmpOut, outPath, minBytes: minBytes);
    } finally {
      await _deleteIfExists(tmpOut);
    }
  }

  /// Moves [srcPath] to [destPath] safely after verifying file size, falling back to
  /// copy+delete if the OS filesystem rejects atomic rename.
  Future<void> _safeReplaceFile(
    String srcPath,
    String destPath, {
    required int minBytes,
  }) async {
    final src = File(srcPath);
    if (!await src.exists()) {
      throw FileSystemException('File tạm không tồn tại sau khi tải', srcPath);
    }
    final size = await src.length();
    if (size < minBytes) {
      throw FormatException(
        'File tải về chưa đủ dung lượng ($size bytes < tối thiểu $minBytes bytes).',
      );
    }

    final dest = File(destPath);
    if (await dest.exists()) {
      await dest.delete();
    }

    try {
      await src.rename(destPath);
    } on FileSystemException {
      // Fallback for filesystems where rename fails across mounts or locked handles
      await src.copy(destPath);
      await _deleteIfExists(srcPath);
    }
  }

  Future<void> _deleteIfExists(String path) async {
    try {
      final f = File(path);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
  }

  Future<void> _cleanupLeftoverTemps() async {
    try {
      final dir = await _modelsDir();
      for (final entity in dir.listSync()) {
        if (entity is File &&
            (entity.path.endsWith('.tmp') || entity.path.endsWith('.part'))) {
          await _deleteIfExists(entity.path);
        }
      }
    } catch (_) {}
  }

  Stream<double> _downloadFile(
    http.Client client,
    String url,
    String destPath,
  ) async* {
    final request = http.Request('GET', Uri.parse(url));
    final response = await client.send(request);
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode} khi tải $url');
    }
    final total = response.contentLength ?? 0;
    final outFile = File(destPath);
    final sink = outFile.openWrite();
    var received = 0;

    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        yield total > 0 ? (received / total).clamp(0.0, 1.0) : 0.5;
      }
      await sink.flush();
      await sink.close();
    } catch (e) {
      try {
        await sink.close();
      } catch (_) {}
      await _deleteIfExists(destPath);
      rethrow;
    }

    if (total > 0 && received != total) {
      await _deleteIfExists(destPath);
      throw HttpException(
        'Kết nối bị ngắt giữa chừng khi tải ($received / $total bytes). Vui lòng thử lại.',
      );
    }
    if (received == 0) {
      await _deleteIfExists(destPath);
      throw const HttpException('Server trả về file rỗng (0 bytes).');
    }
  }
}

void _extractPyannoteOnnxSync(String tarBz2Path, String outPath) {
  final bz2Bytes = File(tarBz2Path).readAsBytesSync();
  final tarBytes = BZip2Decoder().decodeBytes(bz2Bytes);
  final archive = TarDecoder().decodeBytes(tarBytes);
  ArchiveFile? onnxEntry;
  for (final f in archive.files) {
    if (f.isFile && f.name.endsWith('model.onnx')) {
      onnxEntry = f;
      break;
    }
  }
  if (onnxEntry == null) {
    throw Exception('Không tìm thấy model.onnx trong gói Pyannote');
  }
  File(outPath).writeAsBytesSync(onnxEntry.content as List<int>, flush: true);
}
