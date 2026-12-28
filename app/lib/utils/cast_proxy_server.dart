import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';

class CastProxyServer {
  static final CastProxyServer _singleton = CastProxyServer._internal();
  factory CastProxyServer() => _singleton;
  CastProxyServer._internal();

  HttpServer? _server;
  String _referer = 'https://jav.guru/';
  String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
  String _localIp = '127.0.0.1';

  Future<String> startProxy(
    String targetUrl, {
    String referer = 'https://jav.guru/',
    String? userAgent,
  }) async {
    _referer = referer;
    if (userAgent != null && userAgent.isNotEmpty) {
      _userAgent = userAgent;
    }

    if (_server != null) {
      await _server!.close(force: true);
      _server = null;
    }

    _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _server!.listen(_handleRequest);

    _localIp = await _getLocalIpAddress();
    final ext = targetUrl.contains('.mp4') ? '.mp4' : '.m3u8';
    return 'http://$_localIp:${_server!.port}/proxy$ext?url=${Uri.encodeComponent(targetUrl)}';
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<String> _getLocalIpAddress() async {
    try {
      final interfaces = await NetworkInterface.list();
      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (name.contains('wlan') || name.contains('wifi') || name.contains('eth') || name.contains('en')) {
          for (final addr in iface.addresses) {
            if (addr.type == InternetAddressType.IPv4 &&
                !addr.isLoopback &&
                addr.address.startsWith('192.168.')) {
              return addr.address;
            }
          }
        }
      }
      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (name.startsWith('rmnet') ||
            name.startsWith('pdp') ||
            name.startsWith('ccmni') ||
            name.startsWith('tun') ||
            name.startsWith('tailscale') ||
            name.startsWith('wg')) {
          continue;
        }
        for (final addr in iface.addresses) {
          if (addr.type == InternetAddressType.IPv4 &&
              !addr.isLoopback &&
              (addr.address.startsWith('192.168.') ||
                  addr.address.startsWith('10.') ||
                  addr.address.startsWith('172.'))) {
            return addr.address;
          }
        }
      }
    } catch (e) {
      debugPrint('Error detecting local IP: $e');
    }
    return '127.0.0.1';
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final uri = request.uri;
    final isHead = request.method == 'HEAD';

    if (request.method == 'OPTIONS') {
      request.response.statusCode = 200;
      _addCorsHeaders(request.response);
      await request.response.close();
      return;
    }

    final urlParam = uri.queryParameters['url'];
    if (urlParam == null || urlParam.isEmpty) {
      request.response.statusCode = 400;
      await request.response.close();
      return;
    }

    try {
      final client = HttpClient()
        ..badCertificateCallback = ((X509Certificate cert, String host, int port) => true)
        ..connectionTimeout = const Duration(seconds: 15);

      final targetUri = Uri.parse(urlParam);
      final proxyRequest = isHead
          ? await client.headUrl(targetUri)
          : await client.getUrl(targetUri);

      if (_referer.isNotEmpty) {
        proxyRequest.headers.set('Referer', _referer);
        try {
          final refUri = Uri.parse(_referer);
          proxyRequest.headers.set('Origin', '${refUri.scheme}://${refUri.host}');
        } catch (_) {}
      }
      proxyRequest.headers.set('User-Agent', _userAgent);

      final range = request.headers.value('Range');
      if (range != null) {
        proxyRequest.headers.set('Range', range);
      }

      final proxyResponse = await proxyRequest.close();

      request.response.statusCode =
          (proxyResponse.statusCode == 200 || proxyResponse.statusCode == 206)
              ? proxyResponse.statusCode
              : 200;
      _addCorsHeaders(request.response);

      final isM3u8 = urlParam.contains('.m3u8') || uri.path.contains('.m3u8');
      final isMp4 = urlParam.contains('.mp4') || uri.path.contains('.mp4');

      if (isM3u8) {
        request.response.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
      } else if (isMp4) {
        request.response.headers.set('Content-Type', 'video/mp4');
      } else if (proxyResponse.headers.contentType != null) {
        request.response.headers.contentType = proxyResponse.headers.contentType;
      }

      if (proxyResponse.contentLength >= 0) {
        request.response.headers.contentLength = proxyResponse.contentLength;
      }
      final contentRange = proxyResponse.headers.value('Content-Range');
      if (contentRange != null) {
        request.response.headers.set('Content-Range', contentRange);
      }
      request.response.headers.set('Accept-Ranges', 'bytes');

      // Critical for Samsung/LG TVs: never write body bytes on HEAD
      if (isHead) {
        await request.response.close();
        return;
      }

      if (isM3u8 || (proxyResponse.headers.contentType?.value.contains('mpegurl') ?? false)) {
        final body = await proxyResponse.transform(utf8.decoder).join();
        final rewritten = _rewriteM3u8(body, targetUri);
        final bytes = utf8.encode(rewritten);
        request.response.headers.contentLength = bytes.length;
        request.response.add(bytes);
        await request.response.close();
      } else {
        await proxyResponse.pipe(request.response);
      }
    } catch (e) {
      debugPrint('CastProxyServer error: $e');
      try {
        request.response.statusCode = 500;
        await request.response.close();
      } catch (_) {}
    }
  }

  void _addCorsHeaders(HttpResponse response) {
    response.headers.set('Access-Control-Allow-Origin', '*');
    response.headers.set('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS');
    response.headers
        .set('Access-Control-Allow-Headers', 'Origin, X-Requested-With, Content-Type, Accept, Range');
    response.headers
        .set('Access-Control-Expose-Headers', 'Content-Length, Content-Range, Accept-Ranges');
  }

  String _rewriteM3u8(String body, Uri baseUri) {
    final ip = _localIp;
    final port = _server?.port ?? 80;

    body = body.replaceAllMapped(RegExp(r'URI="([^"]+)"'), (match) {
      final raw = match.group(1)!;
      if (raw.startsWith('data:')) return match.group(0)!;
      final abs = (raw.startsWith('http://') || raw.startsWith('https://'))
          ? Uri.parse(raw)
          : baseUri.resolve(raw);
      final ext = abs.path.contains('.m3u8') ? '.m3u8' : '.ts';
      return 'URI="http://$ip:$port/proxy$ext?url=${Uri.encodeComponent(abs.toString())}"';
    });

    final out = <String>[];
    for (final line in body.split('\n')) {
      final t = line.trim();
      if (t.isEmpty) continue;
      if (t.startsWith('#')) {
        out.add(t);
      } else {
        final abs = (t.startsWith('http://') || t.startsWith('https://'))
            ? Uri.parse(t)
            : baseUri.resolve(t);
        final ext = abs.path.contains('.m3u8') ? '.m3u8' : '.ts';
        out.add('http://$ip:$port/proxy$ext?url=${Uri.encodeComponent(abs.toString())}');
      }
    }
    return '${out.join('\n')}\n';
  }
}
