import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import '../crypto/sha.dart';
import '../platform/native_bridge.dart';

class UpdateIntegrityException implements Exception {
  final String message;
  const UpdateIntegrityException(this.message);
  @override
  String toString() => message;
}

class ReleaseInfo {
  final String tagName;
  final String version;
  final String releaseNotes;
  final String htmlUrl;
  final String assetName;
  final String assetUrl;
  final String sha256SumsUrl;

  const ReleaseInfo({
    required this.tagName,
    required this.version,
    required this.releaseNotes,
    required this.htmlUrl,
    required this.assetName,
    required this.assetUrl,
    required this.sha256SumsUrl,
  });
}

class VerifiedUpdateFile {
  final File file;
  final String sha256Hex;
  final ReleaseInfo release;

  const VerifiedUpdateFile({
    required this.file,
    required this.sha256Hex,
    required this.release,
  });
}

/// In-App GitHub Releases Updater with mandatory SHA256SUMS integrity verification
/// and user-consented platform installation (Windows .exe, Android .apk, Linux .tar.gz).
class AppUpdater {
  static const String currentVersion = '1.3.2';
  static const String repoOwner = 'ParshanRa';
  static const String repoName = 'Sotto-Messenger';
  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';

  static int compareSemver(String a, String b) {
    final ca = a.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
    final cb = b.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
    final pa = ca.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final pb = cb.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final n = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < n; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va > vb ? 1 : -1;
    }
    return 0;
  }

  /// Parses standard `sha256sum` output (`<64-hex>  <filename>` or `<64-hex> *<filename>`).
  static Map<String, String> parseSha256Sums(String raw) {
    final map = <String, String>{};
    for (final line in raw.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      if (t.isEmpty) continue;
      final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(t);
      if (m != null) {
        final hash = m.group(1)!.toLowerCase();
        var name = m.group(2)!.trim();
        final slash = name.lastIndexOf('/');
        if (slash >= 0) name = name.substring(slash + 1);
        final bslash = name.lastIndexOf('\\');
        if (bslash >= 0) name = name.substring(bslash + 1);
        map[name] = hash;
      }
    }
    return map;
  }

  /// Constant-time SHA-256 verification of downloaded update bytes.
  static bool verifyBytesSha256(Uint8List bytes, String expectedHex64) {
    final clean = expectedHex64.trim().toLowerCase();
    if (clean.length != 64) return false;
    final expected = CryptoPrimitives.fromHex(clean);
    if (expected.length != 32) return false;
    final actual = CryptoPrimitives.sha256(bytes);
    return CryptoPrimitives.constantTimeEquals(actual, expected);
  }

  static String _currentPlatformKey() {
    if (Platform.isWindows) return 'windows';
    if (Platform.isAndroid) return 'android';
    if (Platform.isLinux) return 'linux';
    return 'other';
  }

  static (String name, String url) _pickPlatformAsset(
    List<dynamic> assets,
    String platformKey,
  ) {
    final preferred = switch (platformKey) {
      'windows' => ['Sotto-Setup-x64.exe', 'Sotto-windows-x64.zip'],
      'android' => ['Sotto-arm64-v8a.apk', 'Sotto-universal.apk'],
      'linux' => ['Sotto-linux-x64.tar.gz'],
      _ => <String>[],
    };
    for (final want in preferred) {
      for (final a in assets) {
        if (a is Map && (a['name'] as String?) == want) {
          final url = (a['browser_download_url'] as String?) ?? '';
          if (url.isNotEmpty) return (want, url);
        }
      }
    }
    return ('', '');
  }

  /// Checks GitHub Releases for a newer version than [currentVer].
  /// Returns `null` if already up-to-date or if the user dismissed/snoozed it
  /// (when [manual] is `false`).
  static Future<ReleaseInfo?> checkForUpdate({
    String currentVer = currentVersion,
    String dismissedTag = '',
    int remindAfterSec = 0,
    bool manual = false,
    int? nowSec,
    String? platformOverride,
    Future<Map<String, dynamic>> Function()? fetchJsonOverride,
  }) async {
    final now = nowSec ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    if (!manual && remindAfterSec > 0 && now < remindAfterSec) {
      return null;
    }

    final obj = fetchJsonOverride != null
        ? await fetchJsonOverride()
        : await _fetchLatestReleaseJson();

    final tag = ((obj['tag_name'] as String?) ?? '').trim();
    if (tag.isEmpty) return null;
    final cleanVer = tag.replaceFirst(RegExp(r'^[vV]'), '');
    if (compareSemver(cleanVer, currentVer) <= 0) return null;
    if (!manual && dismissedTag.isNotEmpty && dismissedTag == tag) return null;

    final assets = (obj['assets'] as List?) ?? const [];
    final plat = platformOverride ?? _currentPlatformKey();
    final (assetName, assetUrl) = _pickPlatformAsset(assets, plat);

    var shaUrl = '';
    for (final a in assets) {
      if (a is Map && (a['name'] as String?) == 'SHA256SUMS.txt') {
        shaUrl = (a['browser_download_url'] as String?) ?? '';
        break;
      }
    }

    return ReleaseInfo(
      tagName: tag,
      version: cleanVer,
      releaseNotes: ((obj['body'] as String?) ?? '').trim(),
      htmlUrl: (obj['html_url'] as String?) ??
          'https://github.com/$repoOwner/$repoName/releases/tag/$tag',
      assetName: assetName,
      assetUrl: assetUrl,
      sha256SumsUrl: shaUrl,
    );
  }

  /// Downloads the release binary and `SHA256SUMS.txt`, verifies SHA-256 BEFORE
  /// writing/installing, and throws [UpdateIntegrityException] on any mismatch
  /// (never executes an unverified binary).
  static Future<VerifiedUpdateFile> downloadAndVerify({
    required ReleaseInfo release,
    required Directory saveDir,
    Future<Uint8List> Function(String url)? downloadBytesOverride,
    void Function(double progress)? onProgress,
  }) async {
    if (release.assetUrl.isEmpty || release.assetName.isEmpty) {
      throw const UpdateIntegrityException('No installer asset found for this platform.');
    }
    if (release.sha256SumsUrl.isEmpty) {
      throw const UpdateIntegrityException(
        'Release is missing SHA256SUMS.txt; installation blocked for security.',
      );
    }

    final downloader = downloadBytesOverride ??
        ((url) => _httpDownloadBytes(url, onProgress: url == release.assetUrl ? onProgress : null));

    final sumsBytes = await downloader(release.sha256SumsUrl);
    final sumsMap = parseSha256Sums(utf8.decode(sumsBytes, allowMalformed: true));
    final expectedHash = sumsMap[release.assetName];
    if (expectedHash == null || expectedHash.length != 64) {
      throw UpdateIntegrityException(
        'SHA256SUMS.txt does not contain a checksum for ${release.assetName}; installation aborted.',
      );
    }

    final fileBytes = await downloader(release.assetUrl);
    if (!verifyBytesSha256(fileBytes, expectedHash)) {
      throw UpdateIntegrityException(
        'SHA-256 checksum mismatch for ${release.assetName}! File rejected and will NOT be installed.',
      );
    }

    if (!saveDir.existsSync()) saveDir.createSync(recursive: true);
    final outFile = File('${saveDir.path}${Platform.pathSeparator}${release.assetName}');
    await outFile.writeAsBytes(fileBytes, flush: true);
    return VerifiedUpdateFile(
      file: outFile,
      sha256Hex: expectedHash,
      release: release,
    );
  }

  /// Runs the full Auto-Update flow ONLY when [autoUpdateEnabled] is `true`
  /// and no active file transfer is in progress. Verifies `SHA256SUMS.txt` before
  /// invoking [onInstallVerified] (never installs on mismatch or when disabled).
  static Future<VerifiedUpdateFile?> runAutoUpdateIfEnabled({
    required bool autoUpdateEnabled,
    required Directory saveDir,
    String currentVer = currentVersion,
    String dismissedTag = '',
    int remindAfterSec = 0,
    bool isBusyTransferring = false,
    String? platformOverride,
    Future<Map<String, dynamic>> Function()? fetchJsonOverride,
    Future<Uint8List> Function(String url)? downloadBytesOverride,
    Future<void> Function(VerifiedUpdateFile verified)? onInstallVerified,
  }) async {
    if (!autoUpdateEnabled || isBusyTransferring) return null;
    final rel = await checkForUpdate(
      currentVer: currentVer,
      dismissedTag: dismissedTag,
      remindAfterSec: remindAfterSec,
      manual: false,
      platformOverride: platformOverride,
      fetchJsonOverride: fetchJsonOverride,
    );
    if (rel == null) return null;
    final verified = await downloadAndVerify(
      release: rel,
      saveDir: saveDir,
      downloadBytesOverride: downloadBytesOverride,
    );
    if (onInstallVerified != null) {
      await onInstallVerified(verified);
    }
    return verified;
  }

  /// Launches the verified installer on Windows/Android or returns install guidance on Linux.
  static Future<String> launchVerifiedInstaller(
    VerifiedUpdateFile verified, {
    required bool isFa,
  }) async {
    final path = verified.file.path;
    if (Platform.isWindows) {
      await Process.start(path, [], mode: ProcessStartMode.detached);
      return isFa
          ? 'نصاب ویندوز با موفقیت اجرا شد ✓'
          : 'Windows installer launched ✓';
    }
    if (Platform.isAndroid) {
      final ok = await SottoNativeBridge.installApk(path);
      return ok
          ? (isFa ? 'پنجرهٔ نصب اندروید باز شد ✓' : 'Android installer opened ✓')
          : (isFa
              ? 'فایل تأییدشده ذخیره شد: $path'
              : 'Verified APK saved at: $path');
    }
    return isFa
        ? 'فایل لینوکس تأیید و ذخیره شد:\n$path\nبرای نصب اجرا کنید:\ntar -xzf "$path" -C ~/sotto && ~/sotto/sotto'
        : 'Verified Linux bundle saved at:\n$path\nTo install run:\ntar -xzf "$path" -C ~/sotto && ~/sotto/sotto';
  }

  static Future<Map<String, dynamic>> _fetchLatestReleaseJson() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse(latestReleaseApiUrl));
      req.headers.set('User-Agent', 'Sotto-Messenger/$currentVersion');
      req.headers.set('Accept', 'application/vnd.github+json');
      final resp = await req.close().timeout(const Duration(seconds: 10));
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode != 200) {
        throw HttpException('GitHub API HTTP ${resp.statusCode}');
      }
      return jsonDecode(body) as Map<String, dynamic>;
    } finally {
      client.close(force: true);
    }
  }

  static Future<Uint8List> _httpDownloadBytes(
    String url, {
    void Function(double progress)? onProgress,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'Sotto-Messenger/$currentVersion');
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) {
        throw HttpException('Download HTTP ${resp.statusCode}');
      }
      final total = resp.contentLength;
      final builder = BytesBuilder(copy: false);
      var received = 0;
      await for (final chunk in resp) {
        builder.add(chunk);
        received += chunk.length;
        if (total > 0 && onProgress != null) {
          onProgress((received / total).clamp(0.0, 1.0));
        }
      }
      return builder.toBytes();
    } finally {
      client.close(force: true);
    }
  }
}
