import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

class UpdateInfo {
  final String version;
  final int? buildNumber;
  final String releaseNotes;
  final String downloadUrl;
  final int? fileSize;
  final String source;

  const UpdateInfo({
    required this.version,
    this.buildNumber,
    required this.releaseNotes,
    required this.downloadUrl,
    this.fileSize,
    required this.source,
  });
}

class UpdateService {
  static const MethodChannel _updaterChannel =
      MethodChannel('com.kyouma.kyoucodej/updater');

  static const String githubRepo = 'HououinKyoumaa/KyouJavs';
  static String currentAppVersion = '2.2.0';
  static int currentBuildNumber = 5;

  static Future<String> getAppVersion() async {
    try {
      final info = await _updaterChannel.invokeMethod<Map<dynamic, dynamic>>('getAppInfo');
      if (info != null) {
        final v = info['versionName']?.toString().replaceFirst('v', '').trim();
        if (v != null && v.isNotEmpty) {
          currentAppVersion = v;
        }
        final vc = info['versionCode'];
        if (vc is int) currentBuildNumber = vc;
      }
    } catch (_) {}
    return currentAppVersion;
  }

  /// Instant zero-lag OTA update check:
  /// 1. Checks GitHub Releases API FIRST (reflects new releases immediately without CDN delay!)
  /// 2. Also checks cache-busted update.json (?t=timestamp) for build_number bumps or direct overrides
  static Future<UpdateInfo?> checkForUpdate() async {
    final installed = await getAppVersion();
    final ts = DateTime.now().millisecondsSinceEpoch;

    // 1. PRIORITY: GitHub Releases API (zero CDN lag!)
    try {
      final releaseUri =
          Uri.parse('https://api.github.com/repos/$githubRepo/releases/latest?t=$ts');
      final res = await http.get(
        releaseUri,
        headers: const {
          'Accept': 'application/vnd.github.v3+json',
          'User-Agent': 'KyouCodeJ-App',
          'Cache-Control': 'no-cache',
        },
      ).timeout(const Duration(seconds: 9));

      if (res.statusCode == 200) {
        final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final tagName =
            (data['tag_name'] ?? '').toString().replaceFirst('v', '').trim();
        final bodyNotes = (data['body'] ?? '').toString();
        final assets = (data['assets'] as List<dynamic>?) ?? [];

        String? downloadUrl;
        int? fileSize;

        for (final asset in assets) {
          final name = (asset['name'] ?? '').toString().toLowerCase();
          if (name.endsWith('.apk') && (name.contains('kyoucodej') || name.contains('arm64'))) {
            downloadUrl = (asset['browser_download_url'] ?? '').toString();
            fileSize = asset['size'] as int?;
            break;
          }
        }
        if (downloadUrl == null) {
          for (final asset in assets) {
            final name = (asset['name'] ?? '').toString().toLowerCase();
            if (name.endsWith('.apk')) {
              downloadUrl = (asset['browser_download_url'] ?? '').toString();
              fileSize = asset['size'] as int?;
              break;
            }
          }
        }

        if (tagName.isNotEmpty &&
            downloadUrl != null &&
            _isNewer(tagName, installed)) {
          return UpdateInfo(
            version: tagName,
            releaseNotes:
                bodyNotes.isNotEmpty ? bodyNotes : 'Mejoras y correcciones generales.',
            downloadUrl: downloadUrl,
            fileSize: fileSize,
            source: 'github_release',
          );
        }
      }
    } catch (_) {}

    // 2. Fallback / build_number check: cache-busted update.json on main
    try {
      final jsonUrl =
          'https://raw.githubusercontent.com/$githubRepo/main/update.json?t=$ts';
      final res = await http.get(
        Uri.parse(jsonUrl),
        headers: const {'Cache-Control': 'no-cache', 'Pragma': 'no-cache'},
      ).timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final version = (data['version'] ?? data['tag_name'] ?? '')
            .toString()
            .replaceFirst('v', '')
            .trim();
        final buildNum = data['build_number'] is int
            ? data['build_number'] as int
            : int.tryParse('${data['build_number'] ?? ''}');
        final notes =
            (data['release_notes'] ?? data['notes'] ?? data['changelog'] ?? data['body'] ?? '')
                .toString();
        final url = (data['apk_url'] ?? data['download_url'] ?? data['url'] ?? '').toString();
        final size = data['file_size'] is int ? data['file_size'] as int : null;

        if (version.isNotEmpty && url.isNotEmpty) {
          final newerBySemver = _isNewer(version, installed);
          final newerByBuild =
              (version == installed && buildNum != null && buildNum > currentBuildNumber);
          if (newerBySemver || newerByBuild) {
            return UpdateInfo(
              version: version,
              buildNumber: buildNum,
              releaseNotes:
                  notes.isNotEmpty ? notes : 'Nueva versión disponible de KyouCodeJ.',
              downloadUrl: url,
              fileSize: size,
              source: 'update_json',
            );
          }
        }
      }
    } catch (_) {}

    return null;
  }

  static Future<void> downloadAndInstall({
    required String downloadUrl,
    required String version,
    required void Function(double progress, int receivedBytes, int totalBytes) onProgress,
  }) async {
    final client = http.Client();
    try {
      final cachePath = await _updaterChannel.invokeMethod<String>('getCacheDir');
      if (cachePath == null || cachePath.isEmpty) {
        throw Exception('No se pudo obtener el directorio temporal.');
      }

      final fileName = 'KyouCodeJ_v${version.replaceAll('.', '_')}.apk';
      final saveFile = File('$cachePath/$fileName');
      if (saveFile.existsSync()) {
        try {
          saveFile.deleteSync();
        } catch (_) {}
      }

      Uri currentUri = Uri.parse(downloadUrl);
      http.StreamedResponse? streamedResponse;
      int redirects = 0;

      while (redirects < 6) {
        final request = http.Request('GET', currentUri);
        request.headers['User-Agent'] = 'KyouCodeJ-App';
        final response = await client.send(request);
        if (response.statusCode >= 300 &&
            response.statusCode < 400 &&
            response.headers.containsKey('location')) {
          currentUri = Uri.parse(response.headers['location']!);
          redirects++;
          continue;
        }
        if (response.statusCode == 200) {
          streamedResponse = response;
          break;
        } else {
          throw Exception('Error HTTP ${response.statusCode} al descargar el APK');
        }
      }

      if (streamedResponse == null) {
        throw Exception('No se pudo iniciar la descarga del APK');
      }

      final totalBytes = streamedResponse.contentLength ?? 0;
      int receivedBytes = 0;

      final sink = saveFile.openWrite();
      await for (final chunk in streamedResponse.stream) {
        sink.add(chunk);
        receivedBytes += chunk.length;
        if (totalBytes > 0) {
          onProgress(receivedBytes / totalBytes, receivedBytes, totalBytes);
        } else {
          onProgress(-1.0, receivedBytes, totalBytes);
        }
      }
      await sink.flush();
      await sink.close();

      await _updaterChannel.invokeMethod('installApk', {'filePath': saveFile.path});
    } finally {
      client.close();
    }
  }

  static bool _isNewer(String candidate, String current) {
    try {
      final cParts = candidate.split('.').map((e) => int.tryParse(e) ?? 0).toList();
      final curParts = current.split('.').map((e) => int.tryParse(e) ?? 0).toList();
      while (cParts.length < 3) {
        cParts.add(0);
      }
      while (curParts.length < 3) {
        curParts.add(0);
      }
      for (int i = 0; i < 3; i++) {
        if (cParts[i] > curParts[i]) return true;
        if (cParts[i] < curParts[i]) return false;
      }
      return false;
    } catch (_) {
      return candidate != current;
    }
  }
}
