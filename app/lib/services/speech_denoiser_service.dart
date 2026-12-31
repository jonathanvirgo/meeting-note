import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

class AudioLevelStats {
  const AudioLevelStats({
    required this.peakDb,
    required this.rmsDb,
    required this.durationSeconds,
  });

  final double peakDb;
  final double rmsDb;
  final double durationSeconds;

  String get qualityHint {
    if (rmsDb < -45) return 'Rất nhỏ (${rmsDb.toStringAsFixed(0)} dB) — giọng quá xa hoặc bị lọc mạnh';
    if (rmsDb < -32) return 'Hơi nhỏ (${rmsDb.toStringAsFixed(0)} dB) — nên bật khử ồn GTCRN';
    return 'Rõ ràng (${rmsDb.toStringAsFixed(0)} dB)';
  }
}

class DenoiseResult {
  const DenoiseResult({
    required this.denoisedWavPaths,
    required this.rawStats,
  });

  final List<String> denoisedWavPaths;
  final AudioLevelStats rawStats;
}

/// Runs neural speech enhancement (`gtcrn_simple.onnx`, ~535 KB via `sherpa_onnx`)
/// in a background Isolate to strip air-conditioner/fan/room noise from far-field
/// conference recordings BEFORE feeding `tinyasr`.
class SpeechDenoiserService {
  Future<DenoiseResult> denoiseWavFiles({
    required List<String> wavPaths,
    required String gtcrnModelPath,
    required String outputDir,
    int numThreads = 2,
  }) {
    return Isolate.run(
      () => _denoiseIsolateEntry(
        wavPaths: wavPaths,
        gtcrnModelPath: gtcrnModelPath,
        outputDir: outputDir,
        numThreads: numThreads,
      ),
    );
  }

  /// Quickly inspects recorded 16 kHz mono WAV chunks and returns peak/RMS dBFS.
  static Future<AudioLevelStats> measureStats(List<String> wavPaths) {
    return Isolate.run(() => _measureStatsSync(wavPaths));
  }
}

DenoiseResult _denoiseIsolateEntry({
  required List<String> wavPaths,
  required String gtcrnModelPath,
  required String outputDir,
  required int numThreads,
}) {
  final rawStats = _measureStatsSync(wavPaths);
  if (wavPaths.isEmpty || !File(gtcrnModelPath).existsSync()) {
    return DenoiseResult(denoisedWavPaths: wavPaths, rawStats: rawStats);
  }

  sherpa.initBindings();
  final config = sherpa.OfflineSpeechDenoiserConfig(
    model: sherpa.OfflineSpeechDenoiserModelConfig(
      gtcrn: sherpa.OfflineSpeechDenoiserGtcrnModelConfig(
        model: gtcrnModelPath,
      ),
      numThreads: numThreads,
      debug: false,
    ),
  );
  final denoiser = sherpa.OfflineSpeechDenoiser(config);
  final outDir = Directory(outputDir);
  if (!outDir.existsSync()) {
    outDir.createSync(recursive: true);
  }

  final outPaths = <String>[];
  try {
    for (var i = 0; i < wavPaths.length; i++) {
      final srcPath = wavPaths[i];
      final samples = _readWav16kMonoF32(srcPath);
      if (samples.isEmpty) continue;

      // Pre-boost very quiet recordings slightly BEFORE GTCRN so the neural network
      // sees speech well above floating-point noise floor.
      var sumSq = 0.0;
      var peak = 0.0;
      for (final s in samples) {
        sumSq += s * s;
        final a = s.abs();
        if (a > peak) peak = a;
      }
      final rms = math.sqrt(sumSq / samples.length);
      if (rms > 0.00005 && rms < 0.05 && peak > 0.0002) {
        final gain = math.min((0.08 / rms).clamp(1.0, 20.0), (0.85 / peak).clamp(1.0, 20.0));
        for (var j = 0; j < samples.length; j++) {
          samples[j] = (samples[j] * gain).clamp(-0.98, 0.98);
        }
      }

      // Run GTCRN neural speech denoiser (processes 16 kHz mono float32)
      final cleaned = denoiser.run(samples: samples, sampleRate: 16000);
      final dstPath = p.join(outDir.path, 'denoised_${i.toString().padLeft(4, '0')}.wav');
      _writeWav16kMonoFromF32(dstPath, cleaned.samples);
      outPaths.add(dstPath);
    }
  } finally {
    denoiser.free();
  }

  return DenoiseResult(
    denoisedWavPaths: outPaths.isNotEmpty ? outPaths : wavPaths,
    rawStats: rawStats,
  );
}

AudioLevelStats _measureStatsSync(List<String> wavPaths) {
  var totalSamples = 0;
  var sumSq = 0.0;
  var peak = 0.0;

  for (final path in wavPaths) {
    final samples = _readWav16kMonoF32(path);
    totalSamples += samples.length;
    for (final s in samples) {
      sumSq += s * s;
      final a = s.abs();
      if (a > peak) peak = a;
    }
  }

  if (totalSamples == 0) {
    return const AudioLevelStats(peakDb: -96, rmsDb: -96, durationSeconds: 0);
  }
  final rms = math.sqrt(sumSq / totalSamples);
  double toDb(double v) => v <= 1e-6 ? -96.0 : (20.0 * math.log(v) / math.ln10);
  return AudioLevelStats(
    peakDb: toDb(peak),
    rmsDb: toDb(rms),
    durationSeconds: totalSamples / 16000.0,
  );
}

Float32List _readWav16kMonoF32(String path) {
  final file = File(path);
  if (!file.existsSync()) return Float32List(0);
  final bytes = file.readAsBytesSync();
  if (bytes.length < 44) return Float32List(0);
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
  final out = Float32List(count);
  for (var i = 0; i < count; i++) {
    out[i] = bd.getInt16(dataOffset + i * 2, Endian.little) / 32768.0;
  }
  return out;
}

void _writeWav16kMonoFromF32(String path, Float32List samples) {
  final dataLen = samples.length * 2;
  final bytes = Uint8List(44 + dataLen);
  final bd = ByteData.sublistView(bytes);

  // RIFF header
  bytes.setRange(0, 4, 'RIFF'.codeUnits);
  bd.setUint32(4, 36 + dataLen, Endian.little);
  bytes.setRange(8, 12, 'WAVE'.codeUnits);
  bytes.setRange(12, 16, 'fmt '.codeUnits);
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little); // PCM
  bd.setUint16(22, 1, Endian.little); // mono
  bd.setUint32(24, 16000, Endian.little); // 16 kHz
  bd.setUint32(28, 32000, Endian.little); // byte rate
  bd.setUint16(32, 2, Endian.little); // block align
  bd.setUint16(34, 16, Endian.little); // 16-bit
  bytes.setRange(36, 40, 'data'.codeUnits);
  bd.setUint32(40, dataLen, Endian.little);

  for (var i = 0; i < samples.length; i++) {
    final s = (samples[i].clamp(-1.0, 1.0) * 32767.0).round().clamp(-32768, 32767);
    bd.setInt16(44 + i * 2, s, Endian.little);
  }
  File(path).writeAsBytesSync(bytes, flush: true);
}
