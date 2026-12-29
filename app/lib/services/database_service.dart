import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import '../models/jav_item.dart';

class FollowedCreator {
  final String path;
  final String name;
  final String type; // 'actress' or 'studio'
  final int createdAt;

  const FollowedCreator({
    required this.path,
    required this.name,
    required this.type,
    required this.createdAt,
  });

  factory FollowedCreator.fromRow(Map<String, Object?> row) => FollowedCreator(
        path: (row['path'] as String?) ?? '/',
        name: (row['name'] as String?) ?? '',
        type: (row['type'] as String?) ?? 'actress',
        createdAt: (row['created_at'] as int?) ?? 0,
      );
}

class CustomListModel {
  final int id;
  final String name;
  final int colorValue;
  final int createdAt;

  const CustomListModel({
    required this.id,
    required this.name,
    required this.colorValue,
    required this.createdAt,
  });

  factory CustomListModel.fromRow(Map<String, Object?> row) => CustomListModel(
        id: (row['id'] as int?) ?? 0,
        name: (row['name'] as String?) ?? '',
        colorValue: (row['color_value'] as int?) ?? 0xFFFF549A,
        createdAt: (row['created_at'] as int?) ?? 0,
      );
}

class OfflineDownload {
  final String code;
  final String title;
  final String? thumbnail;
  final String filePath;
  final String serverName;
  final String status; // 'downloading', 'completed', 'failed', 'cancelled'
  final double progress; // 0.0 .. 1.0
  final int bytesDownloaded;
  final int totalBytes;
  final String? errorMessage;
  final String payload; // Full JavItem JSON
  final int createdAt;

  const OfflineDownload({
    required this.code,
    required this.title,
    this.thumbnail,
    required this.filePath,
    required this.serverName,
    required this.status,
    required this.progress,
    required this.bytesDownloaded,
    required this.totalBytes,
    this.errorMessage,
    required this.payload,
    required this.createdAt,
  });

  bool get isCompleted => status == 'completed';
  bool get isDownloading => status == 'downloading';

  JavItem? toJavItem() {
    try {
      return JavItem.fromJson(jsonDecode(payload) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  OfflineDownload copyWith({
    String? status,
    double? progress,
    int? bytesDownloaded,
    int? totalBytes,
    String? errorMessage,
    String? filePath,
  }) =>
      OfflineDownload(
        code: code,
        title: title,
        thumbnail: thumbnail,
        filePath: filePath ?? this.filePath,
        serverName: serverName,
        status: status ?? this.status,
        progress: progress ?? this.progress,
        bytesDownloaded: bytesDownloaded ?? this.bytesDownloaded,
        totalBytes: totalBytes ?? this.totalBytes,
        errorMessage: errorMessage,
        payload: payload,
        createdAt: createdAt,
      );

  factory OfflineDownload.fromRow(Map<String, Object?> row) => OfflineDownload(
        code: (row['code'] as String?) ?? '',
        title: (row['title'] as String?) ?? '',
        thumbnail: row['thumbnail'] as String?,
        filePath: (row['file_path'] as String?) ?? '',
        serverName: (row['server_name'] as String?) ?? '',
        status: (row['status'] as String?) ?? 'failed',
        progress: (row['progress'] as num?)?.toDouble() ?? 0.0,
        bytesDownloaded: (row['bytes_downloaded'] as int?) ?? 0,
        totalBytes: (row['total_bytes'] as int?) ?? 0,
        errorMessage: row['error_message'] as String?,
        payload: (row['payload'] as String?) ?? '{}',
        createdAt: (row['created_at'] as int?) ?? 0,
      );

  Map<String, Object?> toRow() => {
        'code': code.toUpperCase(),
        'title': title,
        'thumbnail': thumbnail,
        'file_path': filePath,
        'server_name': serverName,
        'status': status,
        'progress': progress,
        'bytes_downloaded': bytesDownloaded,
        'total_bytes': totalBytes,
        'error_message': errorMessage,
        'payload': payload,
        'created_at': createdAt,
      };
}

class DatabaseService {
  static Database? _db;
  static const String _legacyPrefsListKey = 'kyoucodej_saved_list_v1';
  static const String _migratedKey = 'kyoucodej_sqlite_migrated_v1';

  static Future<Database> get database async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    final fullPath = p.join(dbPath, 'kyoucodej.db');
    _db = await openDatabase(
      fullPath,
      version: 2,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE saved_items (
            code TEXT PRIMARY KEY,
            post_id TEXT,
            title TEXT,
            actress_text TEXT,
            maker TEXT,
            status TEXT,
            is_favorite INTEGER DEFAULT 0,
            rating INTEGER DEFAULT 0,
            notes TEXT DEFAULT '',
            last_position_ms INTEGER DEFAULT 0,
            duration_ms INTEGER DEFAULT 0,
            saved_at INTEGER,
            payload TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE search_history (
            query TEXT PRIMARY KEY,
            updated_at INTEGER
          )
        ''');
        await _createV2Tables(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _createV2Tables(db);
        }
      },
    );
    await _migrateFromLegacyPrefsIfNeeded(_db!);
    return _db!;
  }

  static Future<void> _createV2Tables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS followed_creators (
        path TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        type TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS custom_lists (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        color_value INTEGER DEFAULT 4294923418,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS custom_list_items (
        list_id INTEGER NOT NULL,
        code TEXT NOT NULL,
        added_at INTEGER NOT NULL,
        PRIMARY KEY (list_id, code)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS downloads (
        code TEXT PRIMARY KEY,
        title TEXT,
        thumbnail TEXT,
        file_path TEXT,
        server_name TEXT,
        status TEXT,
        progress REAL DEFAULT 0.0,
        bytes_downloaded INTEGER DEFAULT 0,
        total_bytes INTEGER DEFAULT 0,
        error_message TEXT,
        payload TEXT,
        created_at INTEGER
      )
    ''');
  }

  static Future<void> _migrateFromLegacyPrefsIfNeeded(Database db) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_migratedKey) == true) return;

      final rawList = prefs.getString(_legacyPrefsListKey);
      if (rawList != null && rawList.isNotEmpty) {
        final decoded = jsonDecode(rawList) as List<dynamic>;
        final batch = db.batch();
        for (final entry in decoded) {
          final item = JavItem.fromJson(Map<String, dynamic>.from(entry as Map));
          batch.insert(
            'saved_items',
            _itemToRow(item),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        await batch.commit(noResult: true);
      }
      await prefs.setBool(_migratedKey, true);
    } catch (_) {}
  }

  static Map<String, Object?> _itemToRow(JavItem item) => {
        'code': item.code.toUpperCase(),
        'post_id': item.postId,
        'title': item.title,
        'actress_text': item.actress.join(', '),
        'maker': item.maker ?? '',
        'status': item.status.name,
        'is_favorite': item.isFavorite ? 1 : 0,
        'rating': item.rating,
        'notes': item.notes,
        'last_position_ms': item.lastPositionMs,
        'duration_ms': item.durationMs,
        'saved_at': item.savedAt,
        'payload': jsonEncode(item.toJson()),
      };

  // ---------------- SAVED ITEMS ----------------
  static Future<Map<String, JavItem>> loadAllSavedItems() async {
    final db = await database;
    final rows = await db.query('saved_items', orderBy: 'saved_at DESC');
    final Map<String, JavItem> map = {};
    for (final row in rows) {
      try {
        final payload = row['payload'] as String?;
        if (payload == null) continue;
        final decoded = jsonDecode(payload) as Map<String, dynamic>;
        final item = JavItem.fromJson(decoded);
        item.rating = (row['rating'] as int?) ?? item.rating;
        item.notes = (row['notes'] as String?) ?? item.notes;
        item.lastPositionMs = (row['last_position_ms'] as int?) ?? item.lastPositionMs;
        item.durationMs = (row['duration_ms'] as int?) ?? item.durationMs;
        map[item.code.toUpperCase()] = item;
      } catch (_) {}
    }
    return map;
  }

  static Future<void> upsertItem(JavItem item, {bool forceKeep = false}) async {
    final db = await database;
    if (!forceKeep && !item.hasUserData) {
      // Only delete if not in any custom list
      final inLists = await db.query(
        'custom_list_items',
        where: 'code = ?',
        whereArgs: [item.code.toUpperCase()],
        limit: 1,
      );
      if (inLists.isEmpty) {
        await db.delete('saved_items', where: 'code = ?', whereArgs: [item.code.toUpperCase()]);
        return;
      }
    }
    await db.insert(
      'saved_items',
      _itemToRow(item),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Future<void> deleteItem(String code) async {
    final db = await database;
    await db.delete('saved_items', where: 'code = ?', whereArgs: [code.toUpperCase()]);
  }

  // ---------------- SEARCH HISTORY ----------------
  static Future<List<String>> getSearchHistory({int limit = 16}) async {
    final db = await database;
    final rows = await db.query('search_history', orderBy: 'updated_at DESC', limit: limit);
    return rows.map((r) => (r['query'] as String?) ?? '').where((q) => q.isNotEmpty).toList();
  }

  static Future<void> addSearchQuery(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return;
    final db = await database;
    await db.insert(
      'search_history',
      {'query': clean, 'updated_at': DateTime.now().millisecondsSinceEpoch},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Future<void> removeSearchQuery(String query) async {
    final db = await database;
    await db.delete('search_history', where: 'query = ?', whereArgs: [query]);
  }

  static Future<void> clearSearchHistory() async {
    final db = await database;
    await db.delete('search_history');
  }

  static Future<void> clearPlaybackHistory(Iterable<JavItem> items) async {
    for (final item in items) {
      item.lastPositionMs = 0;
      item.durationMs = 0;
      await upsertItem(item);
    }
  }

  // ---------------- FOLLOWED ACTRESSES & STUDIOS ----------------
  static Future<List<FollowedCreator>> getFollowedCreators() async {
    final db = await database;
    final rows = await db.query('followed_creators', orderBy: 'created_at DESC');
    return rows.map(FollowedCreator.fromRow).toList();
  }

  static Future<void> followCreator(FilterLink link, String type) async {
    final db = await database;
    await db.insert(
      'followed_creators',
      {
        'path': link.path,
        'name': link.name,
        'type': type,
        'created_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Future<void> unfollowCreator(String path) async {
    final db = await database;
    await db.delete('followed_creators', where: 'path = ?', whereArgs: [path]);
  }

  // ---------------- CUSTOM LISTS / COLLECTIONS ----------------
  static Future<List<CustomListModel>> getCustomLists() async {
    final db = await database;
    final rows = await db.query('custom_lists', orderBy: 'created_at ASC');
    return rows.map(CustomListModel.fromRow).toList();
  }

  static Future<int> createCustomList(String name, {int colorValue = 0xFFFF549A}) async {
    final db = await database;
    return db.insert(
      'custom_lists',
      {
        'name': name.trim(),
        'color_value': colorValue,
        'created_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.abort,
    );
  }

  static Future<void> renameCustomList(int id, String newName) async {
    final db = await database;
    await db.update(
      'custom_lists',
      {'name': newName.trim()},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  static Future<void> deleteCustomList(int id) async {
    final db = await database;
    await db.delete('custom_list_items', where: 'list_id = ?', whereArgs: [id]);
    await db.delete('custom_lists', where: 'id = ?', whereArgs: [id]);
  }

  static Future<Map<int, Set<String>>> getAllCustomListMemberships() async {
    final db = await database;
    final rows = await db.query('custom_list_items');
    final map = <int, Set<String>>{};
    for (final r in rows) {
      final listId = r['list_id'] as int?;
      final code = (r['code'] as String?)?.toUpperCase();
      if (listId != null && code != null) {
        map.putIfAbsent(listId, () => <String>{}).add(code);
      }
    }
    return map;
  }

  static Future<void> setItemInCustomList({
    required int listId,
    required JavItem item,
    required bool include,
  }) async {
    final db = await database;
    final code = item.code.toUpperCase();
    if (include) {
      await upsertItem(item, forceKeep: true);
      await db.insert(
        'custom_list_items',
        {
          'list_id': listId,
          'code': code,
          'added_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } else {
      await db.delete(
        'custom_list_items',
        where: 'list_id = ? AND code = ?',
        whereArgs: [listId, code],
      );
    }
  }

  // ---------------- OFFLINE DOWNLOADS ----------------
  static Future<List<OfflineDownload>> getAllDownloads() async {
    final db = await database;
    final rows = await db.query('downloads', orderBy: 'created_at DESC');
    return rows.map(OfflineDownload.fromRow).toList();
  }

  static Future<void> upsertDownload(OfflineDownload dl) async {
    final db = await database;
    await db.insert(
      'downloads',
      dl.toRow(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Future<void> deleteDownload(String code) async {
    final db = await database;
    await db.delete('downloads', where: 'code = ?', whereArgs: [code.toUpperCase()]);
  }
}
