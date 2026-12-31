import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:speech_text_meeting/services/model_manager_service.dart';

void main() {
  test('ModelManagerService.isValidFile rejects missing, empty, or truncated files', () async {
    final tmpDir = await Directory.systemTemp.createTemp('model_mgr_test_');
    try {
      final missing = '${tmpDir.path}/missing.onnx';
      expect(ModelManagerService.isValidFile(missing, 100), isFalse);

      final empty = File('${tmpDir.path}/empty.onnx');
      await empty.writeAsBytes(const []);
      expect(ModelManagerService.isValidFile(empty.path, 100), isFalse);

      final truncated = File('${tmpDir.path}/truncated.onnx');
      await truncated.writeAsBytes(List.filled(50, 1));
      expect(ModelManagerService.isValidFile(truncated.path, 100), isFalse);

      final valid = File('${tmpDir.path}/valid.onnx');
      await valid.writeAsBytes(List.filled(200, 1));
      expect(ModelManagerService.isValidFile(valid.path, 100), isTrue);
    } finally {
      await tmpDir.delete(recursive: true);
    }
  });
}
