import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import '../models/jav_item.dart';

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
      version: 1,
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
      },
    );
    await _migrateFromLegacyPrefsIfNeeded(_db!);
    return _db!;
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

  static Future<void> upsertItem(JavItem item) async {
    final db = await database;
    if (!item.hasUserData) {
      await db.delete('saved_items', where: 'code = ?', whereArgs: [item.code.toUpperCase()]);
      return;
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

  // Search history helpers
  static Future<List<String>> getSearchHistory({int limit = 16}) async {
    final db = await database;
    final rows = await db.query(
      'search_history',
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map((r) => (r['query'] as String?) ?? '').where((q) => q.isNotEmpty).toList();
  }

  static Future<void> addSearchQuery(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return;
    final db = await database;
    await db.insert(
      'search_history',
      {
        'query': clean,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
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
}
