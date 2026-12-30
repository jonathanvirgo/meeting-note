import 'dart:io';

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

/// Manages downloading and extracting:
/// 1) Core tinyasr bundle (`vi.tzf`, `silero_vad.onnx`, `tinypar.tpar`, `tinylid.bin`)
/// 2) Optional foreign language packs (`en`, `zh`, `ja`, `ko`, `fr`, `de`) for international meetings
/// 3) Optional Speaker Diarization bundle (`pyannote-segmentation-3-0` + `3dspeaker` embedding)
class ModelManagerService {
  static const _tinyAsrBaseUrl =
      'https://raw.githubusercontent.com/dkaraush/tinyasr/main/models';
  static const _pyannoteUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2';
  static const _embeddingUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx';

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
    return File(paths.asrPath).existsSync() &&
        File(paths.vadPath).existsSync() &&
        File(paths.paraPath).existsSync();
  }

  Future<bool> isLanguageDownloaded(String code) async {
    final paths = await getPaths(languageCode: code);
    return File(paths.asrPath).existsSync();
  }

  Future<bool> isLidReady() async {
    final paths = await getPaths();
    return File(paths.lidPath).existsSync() && File(paths.vadPath).existsSync();
  }

  /// Returns map of `{langCode: modelFilePath}` for all downloaded ASR language packs.
  Future<Map<String, String>> installedLanguageModelPaths() async {
    final dir = await _modelsDir();
    final result = <String, String>{};
    for (final pack in supportedLanguages) {
      final path = p.join(dir.path, pack.extractedFileName);
      if (File(path).existsSync()) {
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
    return File(paths.segmentationPath).existsSync() &&
        File(paths.embeddingPath).existsSync();
  }

  /// Downloads core Vietnamese + VAD + Paragrapher + Language ID (`tinylid.bin`) bundle.
  Stream<ModelDownloadProgress> ensureDownloaded() async* {
    final paths = await getPaths(languageCode: 'vi');
    final items = <(String, String, String)>[
      ('vi.tzf.gz', paths.asrPath, 'Model tiếng Việt (35 MB)'),
      ('silero_vad.onnx.gz', paths.vadPath, 'Silero VAD (2 MB)'),
      ('tinypar.tpar.gz', paths.paraPath, 'Chia đoạn văn bản (0.7 MB)'),
      ('tinylid.bin.gz', paths.lidPath, 'Nhận diện ngôn ngữ tinylid (4 MB)'),
    ];

    final client = http.Client();
    try {
      for (var idx = 0; idx < items.length; idx++) {
        final (gzName, outPath, label) = items[idx];
        final outFile = File(outPath);
        if (await outFile.exists()) {
          yield ModelDownloadProgress(
            label: '$label (đã có)',
            fraction: (idx + 1) / items.length,
          );
          continue;
        }

        await for (final frac in _downloadFile(
          client,
          '$_tinyAsrBaseUrl/$gzName',
          '$outPath.gz.part',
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

        await _gunzipAtomic('$outPath.gz.part', outPath);
      }
      yield const ModelDownloadProgress(label: 'Sẵn sàng', fraction: 1.0);
    } finally {
      client.close();
    }
  }

  /// Downloads an additional foreign language ASR pack (e.g. `en`, `zh`, `ja`, `ko`, `fr`)
  /// plus `tinylid.bin` if not yet present.
  Stream<ModelDownloadProgress> downloadLanguagePack(String code) async* {
    final pack = packForCode(code);
    final paths = await getPaths(languageCode: pack.code);
    final client = http.Client();
    try {
      if (!File(paths.lidPath).existsSync()) {
        await for (final frac in _downloadFile(
          client,
          '$_tinyAsrBaseUrl/tinylid.bin.gz',
          '${paths.lidPath}.gz.part',
        )) {
          yield ModelDownloadProgress(
            label: 'Đang tải tinylid (~4 MB)...',
            fraction: frac * 0.15,
          );
        }
        await _gunzipAtomic('${paths.lidPath}.gz.part', paths.lidPath);
      }

      if (!File(paths.asrPath).existsSync()) {
        await for (final frac in _downloadFile(
          client,
          '$_tinyAsrBaseUrl/${pack.gzFileName}',
          '${paths.asrPath}.gz.part',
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
        await _gunzipAtomic('${paths.asrPath}.gz.part', paths.asrPath);
      }

      yield ModelDownloadProgress(
        label: 'Đã tải ${pack.label}',
        fraction: 1.0,
      );
    } finally {
      client.close();
    }
  }

  /// Downloads and extracts the offline speaker diarization models (~31 MB total).
  Stream<ModelDownloadProgress> ensureDiarizationDownloaded() async* {
    final paths = await getDiarizationPaths();
    final client = http.Client();
    try {
      if (!File(paths.segmentationPath).existsSync()) {
        final tarPath = '${paths.segmentationPath}.tar.bz2.part';
        await for (final frac in _downloadFile(client, _pyannoteUrl, tarPath)) {
          yield ModelDownloadProgress(
            label: 'Đang tải Pyannote Segmentation (~6 MB)...',
            fraction: frac * 0.35,
          );
        }

        yield const ModelDownloadProgress(
          label: 'Đang giải nén Pyannote Segmentation...',
          fraction: 0.4,
        );
        final bz2Bytes = await File(tarPath).readAsBytes();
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
        final tmpSeg = File('${paths.segmentationPath}.tmp');
        await tmpSeg.writeAsBytes(onnxEntry.content as List<int>, flush: true);
        await tmpSeg.rename(paths.segmentationPath);
        await File(tarPath).delete();
      }

      if (!File(paths.embeddingPath).existsSync()) {
        final partPath = '${paths.embeddingPath}.part';
        await for (final frac in _downloadFile(client, _embeddingUrl, partPath)) {
          yield ModelDownloadProgress(
            label: 'Đang tải Speaker Embedding (~25 MB)...',
            fraction: 0.45 + frac * 0.55,
          );
        }
        await File(partPath).rename(paths.embeddingPath);
      }

      yield const ModelDownloadProgress(
        label: 'Model phân tách người nói sẵn sàng',
        fraction: 1.0,
      );
    } finally {
      client.close();
    }
  }

  Future<void> _gunzipAtomic(String gzPartPath, String outPath) async {
    final gzFile = File(gzPartPath);
    final decompressed = gzip.decode(await gzFile.readAsBytes());
    final tmpOut = File('$outPath.tmp');
    await tmpOut.writeAsBytes(decompressed, flush: true);
    await tmpOut.rename(outPath);
    await gzFile.delete();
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

    await for (final chunk in response.stream) {
      sink.add(chunk);
      received += chunk.length;
      yield total > 0 ? (received / total).clamp(0.0, 1.0) : 0.5;
    }
    await sink.close();
  }
}
