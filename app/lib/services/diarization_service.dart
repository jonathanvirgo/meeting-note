import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../models/meeting.dart';

class DiarizationProgressEvent {
  const DiarizationProgressEvent({
    required this.progress,
    this.segments,
  });

  final double progress;
  final List<SpeakerSegment>? segments;
}

/// Runs on-device Offline Speaker Diarization (`sherpa_onnx`: Pyannote 3.0 segmentation
/// + 3D-Speaker embedding + fast clustering) in a background Isolate so Flutter UI
/// never drops frames.
class DiarizationService {
  Stream<DiarizationProgressEvent> diarizeWavFiles({
    required List<String> wavPaths,
    required String segmentationModelPath,
    required String embeddingModelPath,
    int numSpeakers = -1, // -1 = auto-detect speaker count
    double clusterThreshold = 0.55,
    int numThreads = 2,
  }) {
    final controller = StreamController<DiarizationProgressEvent>();
    final port = ReceivePort();

    Isolate.spawn(
      _diarizationIsolateEntry,
      {
        'replyPort': port.sendPort,
        'wavPaths': wavPaths,
        'segModel': segmentationModelPath,
        'embModel': embeddingModelPath,
        'numSpeakers': numSpeakers,
        'threshold': clusterThreshold,
        'threads': numThreads,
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
        controller.add(
          DiarizationProgressEvent(
            progress: (msg['progress'] as num).toDouble(),
          ),
        );
      } else if (type == 'done') {
        final raw = (msg['segments'] as List<dynamic>)
            .cast<Map<String, dynamic>>()
            .map(SpeakerSegment.fromJson)
            .toList();
        controller.add(
          DiarizationProgressEvent(progress: 1.0, segments: raw),
        );
        port.close();
        controller.close();
      } else if (type == 'error') {
        controller.addError(Exception(msg['message'] as String));
        port.close();
        controller.close();
      }
    });

    return controller.stream;
  }
}

void _diarizationIsolateEntry(Map<String, dynamic> args) {
  final replyPort = args['replyPort'] as SendPort;
  final wavPaths = (args['wavPaths'] as List<dynamic>).cast<String>();
  final segModel = args['segModel'] as String;
  final embModel = args['embModel'] as String;
  final numSpeakers = args['numSpeakers'] as int;
  final threshold = (args['threshold'] as num).toDouble();
  final threads = args['threads'] as int;

  try {
    sherpa.initBindings();

    final samples = _readSequentialWav16kMono(wavPaths);
    if (samples.isEmpty) {
      replyPort.send({'type': 'done', 'segments': <Map<String, dynamic>>[]});
      return;
    }

    final config = sherpa.OfflineSpeakerDiarizationConfig(
      segmentation: sherpa.OfflineSpeakerSegmentationModelConfig(
        pyannote: sherpa.OfflineSpeakerSegmentationPyannoteModelConfig(
          model: segModel,
        ),
        numThreads: threads,
        debug: false,
      ),
      embedding: sherpa.SpeakerEmbeddingExtractorConfig(
        model: embModel,
        numThreads: threads,
        debug: false,
      ),
      clustering: sherpa.FastClusteringConfig(
        numClusters: numSpeakers,
        threshold: threshold,
      ),
      minDurationOn: 0.3,
      minDurationOff: 0.5,
    );

    final sd = sherpa.OfflineSpeakerDiarization(config);
    try {
      final segments = sd.processWithCallback(
        samples: samples,
        callback: (processed, total) {
          final frac = total > 0 ? (processed / total).clamp(0.0, 0.99) : 0.0;
          replyPort.send({'type': 'progress', 'progress': frac});
          return 0; // 0 = continue
        },
      );

      replyPort.send({
        'type': 'done',
        'segments': segments
            .map(
              (s) => SpeakerSegment(
                start: s.start,
                end: s.end,
                speakerId: 'speaker_${s.speaker}',
              ).toJson(),
            )
            .toList(),
      });
    } finally {
      sd.free();
    }
  } catch (e) {
    replyPort.send({'type': 'error', 'message': e.toString()});
  }
}

/// Concatenates sequential 16 kHz mono PCM16 WAV files into a single Float32List [-1, 1].
Float32List _readSequentialWav16kMono(List<String> wavPaths) {
  final chunks = <Float32List>[];
  var totalSamples = 0;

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

    final sampleCount = dataLen ~/ 2;
    final floats = Float32List(sampleCount);
    for (var i = 0; i < sampleCount; i++) {
      final s = bd.getInt16(dataOffset + i * 2, Endian.little);
      floats[i] = s / 32768.0;
    }
    chunks.add(floats);
    totalSamples += sampleCount;
  }

  final merged = Float32List(totalSamples);
  var offset = 0;
  for (final c in chunks) {
    merged.setAll(offset, c);
    offset += c.length;
  }
  return merged;
}
