import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/jav_item.dart';

class GuruApiService {
  static const List<String> baseUrls = [
    'https://hououin-pi.tailcbb698.ts.net/guru',
    'http://192.168.100.78:8005',
    'http://100.111.160.87:8005',
  ];

  static String _activeBase = baseUrls.first;
  static final http.Client _client = http.Client();
  static final Map<String, JavItem> _detailMemCache = {};
  static final Map<String, PaginatedResponse> _browseMemCache = {};

  static String get activeBase => _activeBase;

  static Future<void> clearMemoryCache() async {
    _detailMemCache.clear();
    _browseMemCache.clear();
  }

  static String proxyImageUrl(String rawUrl) {
    return '$_activeBase/image?url=${Uri.encodeQueryComponent(rawUrl)}';
  }

  static Future<Map<String, dynamic>> _getJson(
    String endpointAndQuery, {
    Duration timeout = const Duration(seconds: 16),
  }) async {
    final orderedBases = [
      _activeBase,
      ...baseUrls.where((b) => b != _activeBase),
    ];
    Exception? lastErr;
    for (final base in orderedBases) {
      try {
        final uri = Uri.parse('$base$endpointAndQuery');
        final resp = await _client.get(uri).timeout(timeout);
        if (resp.statusCode == 200) {
          _activeBase = base;
          return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
        }
      } catch (e) {
        lastErr = Exception(e.toString());
      }
    }
    throw lastErr ?? Exception('No se pudo conectar con el servidor Guru');
  }

  static Future<PaginatedResponse> search(String query, {int page = 1}) async {
    final encoded = Uri.encodeQueryComponent(query.trim());
    final data = await _getJson('/search?q=$encoded&page=$page&details=false');
    final results = (data['results'] as List<dynamic>? ?? [])
        .map((e) => JavItem.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();

    // Background prefetch: if exact single code match, warm its detail immediately!
    if (results.length == 1 && results.first.url.isNotEmpty) {
      prefetchDetail(results.first.url);
    }

    return PaginatedResponse(
      page: data['page'] is int ? data['page'] : page,
      totalPages: data['total_pages'] is int ? data['total_pages'] : page,
      hasMore: data['has_more'] == true,
      title: 'Búsqueda: $query',
      results: results,
    );
  }

  static Future<PaginatedResponse> browse({
    String path = '/',
    int page = 1,
    String period = 'today',
    bool forceRefresh = false,
  }) async {
    final isRandom = path.trim() == '/random/';
    final key = '$path::$page::$period';
    if (!forceRefresh && !isRandom && _browseMemCache.containsKey(key)) {
      return _browseMemCache[key]!;
    }

    final encPath = Uri.encodeQueryComponent(path);
    final encPeriod = Uri.encodeQueryComponent(period);
    final data = await _getJson('/browse?path=$encPath&page=$page&period=$encPeriod');
    final results = (data['results'] as List<dynamic>? ?? [])
        .map((e) => JavItem.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final parsed = PaginatedResponse(
      page: data['page'] is int ? data['page'] : page,
      totalPages: data['total_pages'] is int ? data['total_pages'] : page,
      hasMore: data['has_more'] == true,
      title: (data['title'] ?? '').toString(),
      results: results,
    );
    if (!isRandom) {
      _browseMemCache[key] = parsed;
      if (parsed.hasMore && page < parsed.totalPages) {
        prefetchBrowse(path: path, page: page + 1, period: period);
      }
    }
    return parsed;
  }

  static void prefetchBrowse({
    required String path,
    required int page,
    String period = 'today',
  }) {
    final key = '$path::$page::$period';
    if (_browseMemCache.containsKey(key)) return;
    Future(() async {
      try {
        final encPath = Uri.encodeQueryComponent(path);
        final encPeriod = Uri.encodeQueryComponent(period);
        final data = await _getJson('/browse?path=$encPath&page=$page&period=$encPeriod');
        final results = (data['results'] as List<dynamic>? ?? [])
            .map((e) => JavItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        _browseMemCache[key] = PaginatedResponse(
          page: data['page'] is int ? data['page'] : page,
          totalPages: data['total_pages'] is int ? data['total_pages'] : page,
          hasMore: data['has_more'] == true,
          title: (data['title'] ?? '').toString(),
          results: results,
        );
      } catch (_) {}
    });
  }

  static void prefetchDetail(String postUrl) {
    if (_detailMemCache.containsKey(postUrl)) return;
    Future(() async {
      try {
        await fetchDetail(postUrl);
      } catch (_) {}
    });
  }

  static Future<JavItem> fetchDetail(String postUrl) async {
    final cached = _detailMemCache[postUrl];
    if (cached != null) return cached;

    final encUrl = Uri.encodeQueryComponent(postUrl);
    final data = await _getJson('/detail?url=$encUrl');
    final item = JavItem.fromJson(data);
    _detailMemCache[postUrl] = item;
    return item;
  }

  static Future<List<FilterLink>> fetchTaxonomy({
    required String type,
    String query = '',
  }) async {
    final encType = Uri.encodeQueryComponent(type);
    final encQ = Uri.encodeQueryComponent(query);
    final data = await _getJson('/taxonomy?type=$encType&q=$encQ&limit=300');
    final list = (data['results'] as List<dynamic>? ?? []);
    return list
        .whereType<Map>()
        .map((m) => FilterLink.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  static Future<Map<String, dynamic>> resolveStream({
    required String iframeUrl,
    required String postUrl,
  }) async {
    final encIframe = Uri.encodeQueryComponent(iframeUrl);
    final encPost = Uri.encodeQueryComponent(postUrl);
    final data = await _getJson(
      '/resolve_stream?iframe_url=$encIframe&post_url=$encPost',
      timeout: const Duration(seconds: 22),
    );
    final prefixParam = _activeBase.endsWith('/guru') ? '/guru' : '';
    final encPref = Uri.encodeQueryComponent(prefixParam);

    if (data['proxy_url'] != null) {
      final p = data['proxy_url'].toString();
      data['full_proxy_url'] = '$_activeBase$p&prefix=$encPref';
    }
    if (data['qualities'] is List) {
      for (final q in (data['qualities'] as List)) {
        if (q is Map && q['proxy_url'] != null) {
          q['full_proxy_url'] = '$_activeBase${q['proxy_url']}&prefix=$encPref';
        }
      }
    }
    if (data['subtitles'] is List) {
      for (final s in (data['subtitles'] as List)) {
        if (s is Map && s['proxy_url'] != null) {
          s['full_proxy_url'] = '$_activeBase${s['proxy_url']}';
        }
      }
    }
    return data;
  }
}
