import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

enum WatchStatus { none, pendiente, viendo, visto }

extension WatchStatusExt on WatchStatus {
  String get label {
    switch (this) {
      case WatchStatus.viendo:
        return 'Viendo';
      case WatchStatus.pendiente:
        return 'Pendiente';
      case WatchStatus.visto:
        return 'Visto';
      case WatchStatus.none:
        return 'Sin estado';
    }
  }

  Color get color {
    switch (this) {
      case WatchStatus.viendo:
        return AppColors.statusViendo;
      case WatchStatus.pendiente:
        return AppColors.statusPendiente;
      case WatchStatus.visto:
        return AppColors.statusVisto;
      case WatchStatus.none:
        return Colors.transparent;
    }
  }

  IconData get icon {
    switch (this) {
      case WatchStatus.viendo:
        return Icons.play_circle_filled_rounded;
      case WatchStatus.pendiente:
        return Icons.schedule_rounded;
      case WatchStatus.visto:
        return Icons.check_circle_rounded;
      case WatchStatus.none:
        return Icons.circle_outlined;
    }
  }
}

class FilterLink {
  final String name;
  final String url;
  final String path;
  final String? count;

  const FilterLink({
    required this.name,
    required this.url,
    required this.path,
    this.count,
  });

  factory FilterLink.fromJson(Map<String, dynamic> json) => FilterLink(
        name: (json['name'] ?? '').toString(),
        url: (json['url'] ?? '').toString(),
        path: (json['path'] ?? '/').toString(),
        count: json['count']?.toString(),
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'url': url,
        'path': path,
        if (count != null) 'count': count,
      };
}

class StreamOption {
  final String id;
  final String name;
  final String iframeUrl;

  const StreamOption({
    required this.id,
    required this.name,
    required this.iframeUrl,
  });

  factory StreamOption.fromJson(Map<String, dynamic> json) => StreamOption(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? 'STREAM').toString(),
        iframeUrl: (json['iframe_url'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'iframe_url': iframeUrl,
      };
}

class StreamQuality {
  final String label;
  final int height;
  final String url;
  final String? proxyUrl;

  const StreamQuality({
    required this.label,
    required this.height,
    required this.url,
    this.proxyUrl,
  });

  factory StreamQuality.fromJson(Map<String, dynamic> json) => StreamQuality(
        label: (json['label'] ?? 'Auto').toString(),
        height: json['height'] is int ? json['height'] : 0,
        url: (json['url'] ?? '').toString(),
        proxyUrl: json['full_proxy_url']?.toString() ?? json['proxy_url']?.toString(),
      );
}

class SubtitleTrack {
  final String label;
  final String url;
  final String? proxyUrl;

  const SubtitleTrack({
    required this.label,
    required this.url,
    this.proxyUrl,
  });

  factory SubtitleTrack.fromJson(Map<String, dynamic> json) => SubtitleTrack(
        label: (json['label'] ?? 'Subtítulos').toString(),
        url: (json['url'] ?? '').toString(),
        proxyUrl: json['full_proxy_url']?.toString() ?? json['proxy_url']?.toString(),
      );
}

class ExternalLinkOption {
  final String name;
  final String url;

  const ExternalLinkOption({required this.name, required this.url});

  factory ExternalLinkOption.fromJson(Map<String, dynamic> json) => ExternalLinkOption(
        name: (json['name'] ?? 'Enlace').toString(),
        url: (json['url'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => {'name': name, 'url': url};
}

class PaginatedResponse {
  final int page;
  final int totalPages;
  final bool hasMore;
  final String title;
  final List<JavItem> results;

  const PaginatedResponse({
    required this.page,
    required this.totalPages,
    required this.hasMore,
    required this.title,
    required this.results,
  });
}

class JavItem {
  final String postId;
  final String code;
  final String title;
  final String url;
  final String? thumbnail;
  String? coverUrl;
  List<String> tags;
  int? views;
  int? likes;
  int? comments;
  String? date;
  List<String> actress;
  String? maker;
  String? label;
  String? series;
  String? director;
  String? actor;
  String? category;
  String? releaseDate;
  String? runtime;
  String? description;
  List<String> screenshots;
  Map<String, List<FilterLink>> filterLinks;
  List<StreamOption> streams;
  List<ExternalLinkOption> externalLinks;
  List<JavItem> related;
  bool detailsLoaded;

  // User local state (persisted in SQLite)
  WatchStatus status;
  bool isFavorite;
  int rating; // 0..5
  String notes;
  int lastPositionMs;
  int durationMs;
  String? lastServerName;
  int savedAt;

  JavItem({
    required this.postId,
    required this.code,
    required this.title,
    required this.url,
    this.thumbnail,
    this.coverUrl,
    this.tags = const [],
    this.views,
    this.likes,
    this.comments,
    this.date,
    this.actress = const [],
    this.maker,
    this.label,
    this.series,
    this.director,
    this.actor,
    this.category,
    this.releaseDate,
    this.runtime,
    this.description,
    this.screenshots = const [],
    this.filterLinks = const {},
    this.streams = const [],
    this.externalLinks = const [],
    this.related = const [],
    this.detailsLoaded = false,
    this.status = WatchStatus.none,
    this.isFavorite = false,
    this.rating = 0,
    this.notes = '',
    this.lastPositionMs = 0,
    this.durationMs = 0,
    this.lastServerName,
    int? savedAt,
  }) : savedAt = savedAt ?? DateTime.now().millisecondsSinceEpoch;

  String get cleanTitle {
    final prefix = '[$code]';
    if (title.toUpperCase().startsWith(prefix.toUpperCase())) {
      return title.substring(prefix.length).trim();
    }
    return title;
  }

  String? get bestImage {
    if (thumbnail != null && thumbnail!.isNotEmpty) return thumbnail;
    if (coverUrl != null && coverUrl!.isNotEmpty) return coverUrl;
    if (screenshots.isNotEmpty) return screenshots.first;
    return null;
  }

  String? get highResCoverUrl {
    if (coverUrl != null && coverUrl!.isNotEmpty) return coverUrl;
    if (screenshots.isNotEmpty && screenshots.first.isNotEmpty) return screenshots.first;
    if (thumbnail != null && thumbnail!.isNotEmpty) {
      return thumbnail!.replaceFirst(RegExp(r'-\d+x\d+(\.[a-zA-Z]{3,4})$'), r'$1');
    }
    return null;
  }

  double get watchProgress {
    if (durationMs <= 0 || lastPositionMs <= 0) return 0.0;
    return (lastPositionMs / durationMs).clamp(0.0, 1.0);
  }

  bool get hasUserData =>
      status != WatchStatus.none ||
      isFavorite ||
      rating > 0 ||
      notes.trim().isNotEmpty ||
      lastPositionMs > 15000;

  void mergeDetails(JavItem detail) {
    if (detail.coverUrl != null && detail.coverUrl!.isNotEmpty) coverUrl = detail.coverUrl;
    if (detail.tags.isNotEmpty) tags = detail.tags;
    if (detail.actress.isNotEmpty) actress = detail.actress;
    if (detail.maker != null) maker = detail.maker;
    if (detail.label != null) label = detail.label;
    if (detail.series != null) series = detail.series;
    if (detail.director != null) director = detail.director;
    if (detail.actor != null) actor = detail.actor;
    if (detail.category != null) category = detail.category;
    if (detail.releaseDate != null) releaseDate = detail.releaseDate;
    if (detail.runtime != null) runtime = detail.runtime;
    if (detail.description != null) description = detail.description;
    if (detail.screenshots.isNotEmpty) screenshots = detail.screenshots;
    if (detail.filterLinks.isNotEmpty) filterLinks = detail.filterLinks;
    if (detail.streams.isNotEmpty) streams = detail.streams;
    if (detail.externalLinks.isNotEmpty) externalLinks = detail.externalLinks;
    if (detail.related.isNotEmpty) related = detail.related;
    detailsLoaded = true;
  }

  void copyUserStateFrom(JavItem other) {
    status = other.status;
    isFavorite = other.isFavorite;
    rating = other.rating;
    notes = other.notes;
    lastPositionMs = other.lastPositionMs;
    durationMs = other.durationMs;
    lastServerName = other.lastServerName;
    savedAt = other.savedAt;
  }

  factory JavItem.fromJson(Map<String, dynamic> json) {
    final rawTitle = (json['title'] ?? '').toString();
    String? extractedCode = json['code']?.toString();
    if (extractedCode == null || extractedCode.isEmpty) {
      final m = RegExp(r'\[([A-Za-z0-9\-_]{2,25})\]').firstMatch(rawTitle);
      extractedCode = m != null ? m.group(1)!.toUpperCase() : 'JAV-${json['post_id'] ?? ''}';
    }

    List<String> parseList(dynamic val) {
      if (val is List) {
        return val.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
      }
      if (val is String && val.isNotEmpty) {
        return val.split(';').where((e) => e.trim().isNotEmpty).toList();
      }
      return [];
    }

    final Map<String, List<FilterLink>> parsedFilters = {};
    if (json['filter_links'] is Map) {
      final rawMap = json['filter_links'] as Map;
      rawMap.forEach((k, v) {
        if (v is List) {
          parsedFilters[k.toString()] = v
              .whereType<Map>()
              .map((m) => FilterLink.fromJson(Map<String, dynamic>.from(m)))
              .toList();
        }
      });
    }

    List<StreamOption> parsedStreams = [];
    if (json['streams'] is List) {
      parsedStreams = (json['streams'] as List)
          .whereType<Map>()
          .map((m) => StreamOption.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    }

    List<ExternalLinkOption> parsedExt = [];
    if (json['external_links'] is List) {
      parsedExt = (json['external_links'] as List)
          .whereType<Map>()
          .map((m) => ExternalLinkOption.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    }

    List<JavItem> parsedRelated = [];
    if (json['related'] is List) {
      parsedRelated = (json['related'] as List)
          .whereType<Map>()
          .map((m) => JavItem.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    }

    final statusStr = (json['status'] ?? 'none').toString();
    WatchStatus parsedStatus = WatchStatus.none;
    for (final s in WatchStatus.values) {
      if (s.name == statusStr) {
        parsedStatus = s;
        break;
      }
    }

    return JavItem(
      postId: (json['post_id'] ?? '').toString(),
      code: extractedCode,
      title: rawTitle,
      url: (json['url'] ?? '').toString(),
      thumbnail: json['thumbnail']?.toString(),
      coverUrl: json['cover_url']?.toString(),
      tags: parseList(json['tags']),
      views: json['views'] is int ? json['views'] : int.tryParse('${json['views'] ?? ''}'),
      likes: json['likes'] is int ? json['likes'] : int.tryParse('${json['likes'] ?? ''}'),
      comments:
          json['comments'] is int ? json['comments'] : int.tryParse('${json['comments'] ?? ''}'),
      date: json['date']?.toString(),
      actress: parseList(json['actress']),
      maker: json['maker']?.toString(),
      label: json['label']?.toString(),
      series: json['series']?.toString(),
      director: json['director']?.toString(),
      actor: json['actor']?.toString(),
      category: json['category']?.toString(),
      releaseDate: json['release_date']?.toString(),
      runtime: json['runtime']?.toString(),
      description: json['description']?.toString(),
      screenshots: parseList(json['screenshots']),
      filterLinks: parsedFilters,
      streams: parsedStreams,
      externalLinks: parsedExt,
      related: parsedRelated,
      detailsLoaded: parsedStreams.isNotEmpty || parsedFilters.isNotEmpty,
      status: parsedStatus,
      isFavorite: json['is_favorite'] == true || json['is_favorite'] == 1,
      rating: json['rating'] is int ? json['rating'] : (int.tryParse('${json['rating'] ?? 0}') ?? 0),
      notes: (json['notes'] ?? '').toString(),
      lastPositionMs: json['last_position_ms'] is int
          ? json['last_position_ms']
          : (int.tryParse('${json['last_position_ms'] ?? 0}') ?? 0),
      durationMs: json['duration_ms'] is int
          ? json['duration_ms']
          : (int.tryParse('${json['duration_ms'] ?? 0}') ?? 0),
      lastServerName: json['last_server_name']?.toString(),
      savedAt: json['saved_at'] is int
          ? json['saved_at']
          : DateTime.now().millisecondsSinceEpoch,
    );
  }

  Map<String, dynamic> toJson() => {
        'post_id': postId,
        'code': code,
        'title': title,
        'url': url,
        'thumbnail': thumbnail,
        'cover_url': coverUrl,
        'tags': tags,
        'views': views,
        'likes': likes,
        'comments': comments,
        'date': date,
        'actress': actress,
        'maker': maker,
        'label': label,
        'series': series,
        'director': director,
        'actor': actor,
        'category': category,
        'release_date': releaseDate,
        'runtime': runtime,
        'description': description,
        'screenshots': screenshots,
        'status': status.name,
        'is_favorite': isFavorite,
        'rating': rating,
        'notes': notes,
        'last_position_ms': lastPositionMs,
        'duration_ms': durationMs,
        if (lastServerName != null) 'last_server_name': lastServerName,
        'saved_at': savedAt,
      };
}
