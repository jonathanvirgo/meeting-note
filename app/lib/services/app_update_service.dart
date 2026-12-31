import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';

class AppVersionInfo {
  const AppVersionInfo({
    required this.versionName,
    required this.buildNumber,
    this.shorebirdPatchNumber,
    this.shorebirdAvailable = false,
  });

  final String versionName;
  final int buildNumber;
  final int? shorebirdPatchNumber;
  final bool shorebirdAvailable;

  String get displayLabel {
    final base = 'v$versionName (build $buildNumber)';
    if (shorebirdPatchNumber != null) {
      return '$base • OTA patch #$shorebirdPatchNumber';
    }
    return base;
  }
}

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.versionName,
    required this.buildNumber,
    required this.downloadUrl,
    required this.apkFileName,
    this.sha256Hex = '',
    this.releaseNotes = '',
    this.tagName = '',
  });

  factory AppUpdateInfo.fromUpdateJson(Map<String, dynamic> json) {
    return AppUpdateInfo(
      versionName: (json['versionName'] as String?) ?? '0.0.0',
      buildNumber: (json['buildNumber'] as num?)?.toInt() ?? 0,
      downloadUrl: (json['downloadUrl'] as String?) ?? '',
      apkFileName: (json['apkFileName'] as String?) ?? 'app-arm64-v8a-release.apk',
      sha256Hex: ((json['sha256'] as String?) ?? '').trim().toLowerCase(),
      releaseNotes: (json['releaseNotes'] as String?) ?? '',
      tagName: (json['tagName'] as String?) ?? '',
    );
  }

  final String versionName;
  final int buildNumber;
  final String downloadUrl;
  final String apkFileName;
  final String sha256Hex;
  final String releaseNotes;
  final String tagName;
}

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.currentVersion,
    this.apkUpdate,
    this.otaRestartRequired = false,
    this.otaPatchDownloaded = false,
  });

  final AppVersionInfo currentVersion;
  final AppUpdateInfo? apkUpdate;
  final bool otaRestartRequired;
  final bool otaPatchDownloaded;

  bool get hasApkUpdate => apkUpdate != null;
}

class ApkDownloadProgress {
  const ApkDownloadProgress({
    required this.fraction,
    required this.receivedBytes,
    required this.totalBytes,
    this.statusLabel = '',
    this.filePath,
  });

  final double fraction;
  final int receivedBytes;
  final int totalBytes;
  final String statusLabel;
  final String? filePath;
}

/// 2-layer app update service:
/// - Layer 2 (Shorebird OTA): silently downloads & applies Dart/UI patches without APK install
/// - Layer 1 (GitHub Releases In-App Self-Updater): checks `update.json` from the latest GitHub
///   Release, streams APK download, verifies SHA-256, and invokes Android native FileProvider install.
class AppUpdateService {
  AppUpdateService({
    this.githubOwner = 'jonathanvirgo',
    this.githubRepo = 'meeting-note',
    http.Client? httpClient,
  }) : _httpClient = httpClient;

  static const _channel = MethodChannel('com.speechtext.app/updater');

  final String githubOwner;
  final String githubRepo;
  final http.Client? _httpClient;
  final ShorebirdUpdater _shorebird = ShorebirdUpdater();

  Future<AppVersionInfo> getCurrentVersion() async {
    final pkg = await PackageInfo.fromPlatform();
    final buildNum = int.tryParse(pkg.buildNumber) ?? 0;
    int? patchNum;
    final sbAvailable = _shorebird.isAvailable;
    if (sbAvailable) {
      try {
        final patch = await _shorebird.readCurrentPatch();
        patchNum = patch?.number;
      } catch (_) {
        // Ignore read failure when engine isn't initialized in debug mode
      }
    }
    return AppVersionInfo(
      versionName: pkg.version,
      buildNumber: buildNum,
      shorebirdPatchNumber: patchNum,
      shorebirdAvailable: sbAvailable,
    );
  }

  /// Checks both Layer 2 (Shorebird Dart OTA) and Layer 1 (GitHub Releases full APK).
  Future<UpdateCheckResult> checkForUpdates({
    bool downloadOtaPatch = true,
    bool rethrowErrors = false,
  }) async {
    final current = await getCurrentVersion();
    var otaRestart = false;
    var otaDownloaded = false;

    // Layer 2: Shorebird silent Dart OTA patch (if built with `shorebird release`)
    if (_shorebird.isAvailable) {
      try {
        final status = await _shorebird.checkForUpdate();
        if (status == UpdateStatus.restartRequired) {
          otaRestart = true;
        } else if (status == UpdateStatus.outdated && downloadOtaPatch) {
          await _shorebird.update();
          otaDownloaded = true;
          otaRestart = true;
        }
      } catch (_) {
        // Non-fatal: fall through to Layer 1 GitHub Releases check
      }
    }

    // Layer 1: GitHub Releases APK check (Android only)
    AppUpdateInfo? apkUpdate;
    if (Platform.isAndroid) {
      final remote = await fetchLatestGitHubUpdate(rethrowErrors: rethrowErrors);
      if (remote != null &&
          remote.downloadUrl.isNotEmpty &&
          isNewerBuild(
            currentBuild: current.buildNumber,
            remoteBuild: remote.buildNumber,
            currentVersion: current.versionName,
            remoteVersion: remote.versionName,
          )) {
        apkUpdate = remote;
      }
    }

    return UpdateCheckResult(
      currentVersion: current,
      apkUpdate: apkUpdate,
      otaRestartRequired: otaRestart,
      otaPatchDownloaded: otaDownloaded,
    );
  }

  Future<AppUpdateInfo?> fetchLatestGitHubUpdate({
    bool rethrowErrors = false,
  }) async {
    final client = _httpClient ?? http.Client();
    final shouldClose = _httpClient == null;
    try {
      // Fast direct path: `update.json` uploaded to the latest GitHub Release
      final directUri = Uri.parse(
        'https://github.com/$githubOwner/$githubRepo/releases/latest/download/update.json',
      );
      final directResp = await client
          .get(directUri, headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 25));
      if (directResp.statusCode == 200) {
        final map = jsonDecode(directResp.body) as Map<String, dynamic>;
        return AppUpdateInfo.fromUpdateJson(map);
      }

      // Fallback: inspect GitHub Releases API directly if update.json wasn't present
      final apiUri = Uri.parse(
        'https://api.github.com/repos/$githubOwner/$githubRepo/releases/latest',
      );
      final apiResp = await client.get(
        apiUri,
        headers: {'Accept': 'application/vnd.github+json'},
      ).timeout(const Duration(seconds: 25));
      if (apiResp.statusCode != 200) {
        if (rethrowErrors) {
          throw HttpException('GitHub trả về HTTP ${apiResp.statusCode}');
        }
        return null;
      }

      final data = jsonDecode(apiResp.body) as Map<String, dynamic>;
      final tag = (data['tag_name'] as String?) ?? '';
      final assets = (data['assets'] as List<dynamic>?) ?? const [];
      Map<String, dynamic>? apkAsset;
      for (final a in assets) {
        final m = a as Map<String, dynamic>;
        final name = (m['name'] as String?) ?? '';
        if (name.endsWith('.apk') && name.contains('arm64-v8a')) {
          apkAsset = m;
          break;
        }
      }
      apkAsset ??= assets
          .cast<Map<String, dynamic>>()
          .where((m) => ((m['name'] as String?) ?? '').endsWith('.apk'))
          .firstOrNull;
      if (apkAsset == null) return null;

      final parsed = parseTagVersion(tag);
      return AppUpdateInfo(
        versionName: parsed.$1,
        buildNumber: parsed.$2,
        downloadUrl: (apkAsset['browser_download_url'] as String?) ?? '',
        apkFileName: (apkAsset['name'] as String?) ?? 'update.apk',
        releaseNotes: (data['body'] as String?) ?? '',
        tagName: tag,
      );
    } catch (_) {
      if (rethrowErrors) rethrow;
      return null;
    } finally {
      if (shouldClose) client.close();
    }
  }

  /// Streams APK download into `cache/updates/` and verifies SHA-256 checksum if provided.
  Stream<ApkDownloadProgress> downloadAndVerifyApk(AppUpdateInfo info) async* {
    final cacheDir = await getTemporaryDirectory();
    final updatesDir = Directory(p.join(cacheDir.path, 'updates'));
    if (!await updatesDir.exists()) {
      await updatesDir.create(recursive: true);
    }

    // Clean stale APKs so cache stays small
    for (final entity in updatesDir.listSync()) {
      if (entity is File && entity.path.endsWith('.apk')) {
        try {
          entity.deleteSync();
        } catch (_) {}
      }
    }

    final destPath = p.join(updatesDir.path, info.apkFileName);
    final partPath = '$destPath.part';
    final client = _httpClient ?? http.Client();
    final shouldClose = _httpClient == null;

    try {
      final request = http.Request('GET', Uri.parse(info.downloadUrl));
      final response = await client.send(request);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('Không tải được bản cập nhật (HTTP ${response.statusCode})');
      }

      final total = response.contentLength ?? 0;
      final partFile = File(partPath);
      final sink = partFile.openWrite();
      var received = 0;

      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        final frac = total > 0 ? (received / total).clamp(0.0, 0.95) : 0.5;
        yield ApkDownloadProgress(
          fraction: frac,
          receivedBytes: received,
          totalBytes: total,
          statusLabel: 'Đang tải bản cập nhật...',
        );
      }
      await sink.close();

      if (info.sha256Hex.isNotEmpty) {
        yield ApkDownloadProgress(
          fraction: 0.97,
          receivedBytes: received,
          totalBytes: total,
          statusLabel: 'Đang kiểm tra toàn vẹn SHA-256...',
        );
        final ok = await verifyFileSha256(partFile, info.sha256Hex);
        if (!ok) {
          await partFile.delete();
          throw const FormatException(
            'File APK tải về bị lỗi kiểm tra SHA-256. Vui lòng thử tải lại.',
          );
        }
      }

      await partFile.rename(destPath);
      yield ApkDownloadProgress(
        fraction: 1.0,
        receivedBytes: received,
        totalBytes: total,
        statusLabel: 'Sẵn sàng cài đặt',
        filePath: destPath,
      );
    } finally {
      if (shouldClose) client.close();
    }
  }

  Future<bool> canRequestPackageInstalls() async {
    if (!Platform.isAndroid) return false;
    final allowed = await _channel.invokeMethod<bool>('canRequestPackageInstalls');
    return allowed ?? false;
  }

  Future<void> openInstallSettings() async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod('openInstallSettings');
  }

  Future<void> installApk(String filePath) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod('installApk', {'filePath': filePath});
  }

  /// Pure helper: compares buildNumber first, falling back to semantic version when buildNumber is equal/missing.
  static bool isNewerBuild({
    required int currentBuild,
    required int remoteBuild,
    required String currentVersion,
    required String remoteVersion,
  }) {
    if (remoteBuild > 0 && currentBuild > 0) {
      if (remoteBuild != currentBuild) {
        return remoteBuild > currentBuild;
      }
    }
    return _compareSemver(remoteVersion, currentVersion) > 0;
  }

  /// Parses tags like `v0.2.0+15`, `v0.2.0-b15`, or `v0.3.0` -> `(versionName, buildNumber)`.
  static (String, int) parseTagVersion(String tag) {
    final cleaned = tag.trim().replaceFirst(RegExp(r'^v'), '');
    final match = RegExp(r'^(\d+\.\d+\.\d+)(?:[+-]b?(\d+))?').firstMatch(cleaned);
    if (match == null) return (cleaned.isEmpty ? '0.0.0' : cleaned, 0);
    return (match.group(1)!, int.tryParse(match.group(2) ?? '') ?? 0);
  }

  static Future<bool> verifyFileSha256(File file, String expectedHex) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase() == expectedHex.trim().toLowerCase();
  }

  static int _compareSemver(String a, String b) {
    List<int> parse(String v) => v
        .split(RegExp(r'[^0-9]+'))
        .where((s) => s.isNotEmpty)
        .take(3)
        .map((s) => int.tryParse(s) ?? 0)
        .toList();

    final pa = parse(a);
    final pb = parse(b);
    for (var i = 0; i < 3; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }
}
