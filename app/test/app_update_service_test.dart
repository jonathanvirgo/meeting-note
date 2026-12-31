import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speech_text_meeting/services/app_update_service.dart';

void main() {
  group('AppUpdateService.isNewerBuild', () {
    test('detects newer buildNumber', () {
      expect(
        AppUpdateService.isNewerBuild(
          currentBuild: 5,
          remoteBuild: 6,
          currentVersion: '0.2.0',
          remoteVersion: '0.2.0',
        ),
        isTrue,
      );
    });

    test('returns false when buildNumber is equal or older', () {
      expect(
        AppUpdateService.isNewerBuild(
          currentBuild: 10,
          remoteBuild: 10,
          currentVersion: '0.2.0',
          remoteVersion: '0.2.0',
        ),
        isFalse,
      );
      expect(
        AppUpdateService.isNewerBuild(
          currentBuild: 10,
          remoteBuild: 9,
          currentVersion: '0.2.0',
          remoteVersion: '0.2.0',
        ),
        isFalse,
      );
    });

    test('falls back to semantic version when buildNumber is 0', () {
      expect(
        AppUpdateService.isNewerBuild(
          currentBuild: 0,
          remoteBuild: 0,
          currentVersion: '0.2.0',
          remoteVersion: '0.3.0',
        ),
        isTrue,
      );
    });
  });

  test('parseTagVersion extracts semver and buildNumber', () {
    expect(AppUpdateService.parseTagVersion('v0.2.0-b14'), ('0.2.0', 14));
    expect(AppUpdateService.parseTagVersion('v0.3.1+22'), ('0.3.1', 22));
    expect(AppUpdateService.parseTagVersion('v1.0.0'), ('1.0.0', 0));
  });

  test('verifyFileSha256 validates matching and mismatched checksums', () async {
    final tmpDir = await Directory.systemTemp.createTemp('update_test_');
    try {
      final file = File('${tmpDir.path}/dummy.apk');
      final content = 'fake-apk-bytes-12345'.codeUnits;
      await file.writeAsBytes(content);
      final expected = sha256.convert(content).toString();

      expect(await AppUpdateService.verifyFileSha256(file, expected), isTrue);
      expect(
        await AppUpdateService.verifyFileSha256(file, '0' * 64),
        isFalse,
      );
    } finally {
      await tmpDir.delete(recursive: true);
    }
  });
}
