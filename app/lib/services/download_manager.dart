import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import '../models/jav_item.dart';
import 'api_service.dart';
import 'database_service.dart';

class DownloadManager extends ChangeNotifier {
  static final DownloadManager instance = DownloadManager._internal();
  DownloadManager._internal();

  static const MethodChannel _privacyChannel = MethodChannel('com.kyouma.kyoucodej/privacy');

  final Map<String, OfflineDownload> _downloads = {};
  final Set<String> _cancelledCodes = {};

  List<OfflineDownload> get downloads {
    final list = _downloads.values.toList();
    list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  OfflineDownload? getByCode(String code) => _downloads[code.toUpperCase()];

  bool isDownloaded(String code) {
    final dl = _downloads[code.toUpperCase()];
    return dl != null && dl.isCompleted && File(dl.filePath).existsSync();
  }

  int get completedCount =>
      _downloads.values.where((d) => d.isCompleted && File(d.filePath).existsSync()).length;

  int get activeCount => _downloads.values.where((d) => d.isDownloading).length;

  Future<void> init() async {
    final rows = await DatabaseService.getAllDownloads();
    _downloads.clear();
    for (final dl in rows) {
      // Any download interrupted by app kill becomes 'failed' so user can retry cleanly
      if (dl.isDownloading) {
        final fixed = dl.copyWith(status: 'failed', errorMessage: 'Descarga interrumpida');
        _downloads[fixed.code.toUpperCase()] = fixed;
        await DatabaseService.upsertDownload(fixed);
      } else {
        _downloads[dl.code.toUpperCase()] = dl;
      }
    }
    notifyListeners();
  }

  Future<String> _getDownloadsDir() async {
    final path = await _privacyChannel.invokeMethod<String>('getDownloadsDir');
    if (path == null || path.isEmpty) {
      throw Exception('No se pudo obtener la carpeta de descargas offline.');
    }
    return path;
  }

  void cancelDownload(String code) {
    final key = code.toUpperCase();
    _cancelledCodes.add(key);
    final cur = _downloads[key];
    if (cur != null && cur.isDownloading) {
      final updated = cur.copyWith(status: 'cancelled', errorMessage: 'Cancelada por el usuario');
      _downloads[key] = updated;
      DatabaseService.upsertDownload(updated);
      notifyListeners();
    }
  }

  Future<void> deleteDownload(String code) async {
    final key = code.toUpperCase();
    _cancelledCodes.add(key);
    final cur = _downloads.remove(key);
    if (cur != null && cur.filePath.isNotEmpty) {
      try {
        final f = File(cur.filePath);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await DatabaseService.deleteDownload(key);
    notifyListeners();
  }

  Future<void> startDownload({
    required JavItem item,
    required StreamOption streamOption,
  }) async {
    final key = item.code.toUpperCase();
    if (_downloads[key]?.isDownloading == true) return;
    _cancelledCodes.remove(key);

    final dir = await _getDownloadsDir();
    final safeCode = key.replaceAll(RegExp(r'[^A-Za-z0-9\-_]'), '_');
    final initialPath = '$dir/$safeCode.ts';

    var record = OfflineDownload(
      code: key,
      title: item.cleanTitle,
      thumbnail: item.bestImage,
      filePath: initialPath,
      serverName: streamOption.name,
      status: 'downloading',
      progress: 0.0,
      bytesDownloaded: 0,
      totalBytes: 0,
      payload: jsonEncode(item.toJson()),
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    _downloads[key] = record;
    await DatabaseService.upsertDownload(record);
    notifyListeners();

    final client = http.Client();
    IOSink? sink;

    try {
      // 1. Resolve stream URL + headers (reuses pre-resolved cache if warm!)
      final resolved = await GuruApiService.resolveStream(
        iframeUrl: streamOption.iframeUrl,
        postUrl: item.url,
      );
      if (resolved['ok'] != true || resolved['stream_url'] == null) {
        throw Exception(resolved['error'] ?? 'No se pudo obtener enlace descargable');
      }

      final streamUrl = resolved['stream_url'].toString();
      final proxyUrl = resolved['full_proxy_url']?.toString();
      final streamType = (resolved['stream_type'] ?? 'hls').toString();
      final headers = <String, String>{};
      if (resolved['headers'] is Map) {
        (resolved['headers'] as Map).forEach((k, v) {
          headers[k.toString()] = v.toString();
        });
      }

      if (_cancelledCodes.contains(key)) return;

      final isMp4 = streamType == 'mp4' || streamUrl.contains('.mp4');
      final finalFilePath = isMp4 ? '$dir/$safeCode.mp4' : '$dir/$safeCode.ts';
      final outFile = File(finalFilePath);
      if (await outFile.exists()) await outFile.delete();

      record = record.copyWith(filePath: finalFilePath);
      _downloads[key] = record;

      if (isMp4) {
        // Direct MP4 download with byte progress
        final req = http.Request('GET', Uri.parse(streamUrl));
        req.headers.addAll(headers);
        http.StreamedResponse resp = await client.send(req).timeout(const Duration(seconds: 25));
        if (resp.statusCode != 200 && proxyUrl != null) {
          final pReq = http.Request('GET', Uri.parse(proxyUrl));
          resp = await client.send(pReq).timeout(const Duration(seconds: 25));
        }
        if (resp.statusCode != 200) {
          throw Exception('Error HTTP ${resp.statusCode} al descargar MP4');
        }

        final total = resp.contentLength ?? 0;
        int received = 0;
        int lastUiUpdate = 0;
        sink = outFile.openWrite();

        await for (final chunk in resp.stream) {
          if (_cancelledCodes.contains(key)) {
            await sink.close();
            if (await outFile.exists()) await outFile.delete();
            return;
          }
          sink.add(chunk);
          received += chunk.length;
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastUiUpdate > 350) {
            lastUiUpdate = now;
            final prog = total > 0 ? (received / total).clamp(0.0, 0.99) : 0.0;
            record = record.copyWith(
              progress: prog,
              bytesDownloaded: received,
              totalBytes: total,
            );
            _downloads[key] = record;
            notifyListeners();
          }
        }
        await sink.flush();
        await sink.close();
        sink = null;

        record = record.copyWith(
          status: 'completed',
          progress: 1.0,
          bytesDownloaded: received,
          totalBytes: total > 0 ? total : received,
        );
      } else {
        // HLS (.m3u8) download -> resolve media playlist -> download all .ts segments -> concatenate!
        String playlistUrl = streamUrl;
        bool useProxyForSegments = false;
        String? playlistBody = await _fetchText(client, playlistUrl, headers);
        if (playlistBody == null && proxyUrl != null) {
          playlistBody = await _fetchText(client, proxyUrl, const {});
          if (playlistBody != null) {
            playlistUrl = proxyUrl;
            useProxyForSegments = true;
          }
        }
        if (playlistBody == null || !playlistBody.contains('#EXTM3U')) {
          throw Exception('No se pudo leer el playlist HLS (.m3u8)');
        }

        // If master playlist, pick best quality variant
        if (playlistBody.contains('#EXT-X-STREAM-INF')) {
          final bestVariant = _pickBestVariantUrl(playlistBody, playlistUrl);
          if (bestVariant != null) {
            playlistUrl = bestVariant;
            playlistBody = await _fetchText(
              client,
              playlistUrl,
              useProxyForSegments ? const {} : headers,
            );
          }
        }

        if (playlistBody == null) {
          throw Exception('No se pudo cargar la lista de segmentos HLS');
        }

        if (playlistBody.contains('#EXT-X-KEY') &&
            !playlistBody.contains('METHOD=NONE')) {
          throw Exception(
              'Este servidor usa cifrado HLS AES-128; prueba descargar con otro servidor (ej. STREAM LU, SB o JK).');
        }

        final segments = _extractSegmentUrls(playlistBody, playlistUrl);
        if (segments.isEmpty) {
          throw Exception('No se encontraron segmentos descargables en el playlist.');
        }

        sink = outFile.openWrite();
        int totalBytesWritten = 0;
        int completedSegments = 0;
        final totalSegments = segments.length;
        int lastUiUpdate = 0;
        const int batchSize = 4;

        for (int i = 0; i < totalSegments; i += batchSize) {
          if (_cancelledCodes.contains(key)) {
            await sink.close();
            if (await outFile.exists()) await outFile.delete();
            return;
          }
          final end = (i + batchSize < totalSegments) ? i + batchSize : totalSegments;
          final batchUrls = segments.sublist(i, end);

          final batchResults = await Future.wait(
            batchUrls.map((segUrl) => _fetchBytesWithRetry(
                  client,
                  segUrl,
                  useProxyForSegments ? const {} : headers,
                )),
          );

          for (final bytes in batchResults) {
            if (_cancelledCodes.contains(key)) {
              await sink.close();
              if (await outFile.exists()) await outFile.delete();
              return;
            }
            if (bytes != null && bytes.isNotEmpty) {
              sink.add(bytes);
              totalBytesWritten += bytes.length;
            }
            completedSegments++;
          }

          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastUiUpdate > 350 || completedSegments == totalSegments) {
            lastUiUpdate = now;
            final prog = (completedSegments / totalSegments).clamp(0.0, 0.99);
            record = record.copyWith(
              progress: prog,
              bytesDownloaded: totalBytesWritten,
              totalBytes: prog > 0.05 ? (totalBytesWritten / prog).round() : 0,
            );
            _downloads[key] = record;
            notifyListeners();
          }
        }

        await sink.flush();
        await sink.close();
        sink = null;

        if (totalBytesWritten < 100000) {
          throw Exception('Archivo descargado incompleto. Prueba otro servidor.');
        }

        record = record.copyWith(
          status: 'completed',
          progress: 1.0,
          bytesDownloaded: totalBytesWritten,
          totalBytes: totalBytesWritten,
        );
      }

      _downloads[key] = record;
      await DatabaseService.upsertDownload(record);
      notifyListeners();
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      if (_cancelledCodes.contains(key)) return;

      final failed = record.copyWith(
        status: 'failed',
        errorMessage: e.toString().replaceFirst('Exception: ', ''),
      );
      _downloads[key] = failed;
      await DatabaseService.upsertDownload(failed);
      notifyListeners();
    } finally {
      client.close();
    }
  }

  Future<String?> _fetchText(
    http.Client client,
    String url,
    Map<String, String> headers,
  ) async {
    try {
      final r = await client.get(Uri.parse(url), headers: headers).timeout(const Duration(seconds: 16));
      if (r.statusCode == 200) return utf8.decode(r.bodyBytes, allowMalformed: true);
    } catch (_) {}
    return null;
  }

  Future<Uint8List?> _fetchBytesWithRetry(
    http.Client client,
    String url,
    Map<String, String> headers,
  ) async {
    for (int attempt = 0; attempt < 3; attempt++) {
      try {
        final r = await client
            .get(Uri.parse(url), headers: headers)
            .timeout(const Duration(seconds: 18));
        if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) {
          return r.bodyBytes;
        }
      } catch (_) {}
      await Future.delayed(Duration(milliseconds: 250 * (attempt + 1)));
    }
    return null;
  }

  String? _pickBestVariantUrl(String masterContent, String baseUrl) {
    final baseUri = Uri.parse(baseUrl);
    final lines = masterContent.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    String? bestUrl;
    int bestScore = -1;

    for (int i = 0; i < lines.length; i++) {
      if (lines[i].startsWith('#EXT-X-STREAM-INF') && i + 1 < lines.length) {
        final next = lines[i + 1];
        if (next.startsWith('#')) continue;
        final resM = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(lines[i]);
        final bwM = RegExp(r'BANDWIDTH=(\d+)').firstMatch(lines[i]);
        final score = resM != null
            ? int.parse(resM.group(2)!) * 10000
            : (bwM != null ? int.parse(bwM.group(1)!) : 0);
        if (score >= bestScore) {
          bestScore = score;
          bestUrl = baseUri.resolve(next).toString();
        }
      }
    }
    return bestUrl;
  }

  List<String> _extractSegmentUrls(String mediaContent, String baseUrl) {
    final baseUri = Uri.parse(baseUrl);
    final out = <String>[];
    for (final raw in mediaContent.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      out.add(baseUri.resolve(line).toString());
    }
    return out;
  }
}
