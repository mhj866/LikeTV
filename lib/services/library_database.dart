import 'dart:convert';
import 'package:sqlite3/sqlite3.dart';

/// One transaction per logical change. The original preferences are left intact.
class LibraryDatabase {
  final Database _db;
  LibraryDatabase._(this._db);
  static LibraryDatabase open(
    String path,
    Map<String, Map<String, String>> Function() legacy,
  ) {
    final db = sqlite3.open(path);
    try {
      db.execute('PRAGMA busy_timeout=1500');
      db.execute('PRAGMA journal_mode=WAL');
      db.execute('PRAGMA synchronous=NORMAL');
      final library = LibraryDatabase._(db);
      library._transaction(() {
        db.execute(
          'CREATE TABLE IF NOT EXISTS library (kind TEXT, id TEXT, payload TEXT NOT NULL, PRIMARY KEY(kind,id))',
        );
        db.execute(
          'CREATE TABLE IF NOT EXISTS routes (id TEXT PRIMARY KEY, score INTEGER, until_ms INTEGER, updated INTEGER)',
        );
        if (db.select('PRAGMA user_version').single.values.first == 0) {
          for (final group in legacy().entries) {
            for (final row in group.value.entries) {
              library._put(group.key, row.key, row.value);
            }
          }
          db.execute('PRAGMA user_version=1');
        }
      });
      return library;
    } catch (_) {
      db.dispose();
      rethrow;
    }
  }

  void _transaction(void Function() action) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      action();
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void _put(String kind, String id, String payload) => _db.execute(
    'INSERT OR REPLACE INTO library(kind,id,payload) VALUES (?,?,?)',
    [kind, id, payload],
  );
  List<Map<String, dynamic>> rows(String kind) =>
      _db
          .select(
            'SELECT payload FROM library WHERE kind=? ORDER BY rowid DESC',
            [kind],
          )
          .map(
            (r) => jsonDecode(r['payload'] as String) as Map<String, dynamic>,
          )
          .toList();
  void edit(String kind, String id, String? payload) {
    if (payload == null) {
      _db.execute('DELETE FROM library WHERE kind=? AND id=?', [kind, id]);
    } else {
      _put(kind, id, payload);
    }
  }

  void progress(String id, String payload, Iterable<String> obsolete) {
    _transaction(() {
      for (final old in obsolete) {
        if (old != id) edit('history', old, null);
      }
      _put('history', id, payload);
    });
  }

  void sync(String kind, Map<String, String> next) {
    _transaction(() {
      final old = {
        for (final r in _db.select(
          'SELECT id,payload FROM library WHERE kind=?',
          [kind],
        ))
          r['id']: r['payload'],
      };
      for (final id in old.keys.where((id) => !next.containsKey(id))) {
        edit(kind, id, null);
      }
      for (final row in next.entries) {
        if (old[row.key] != row.value) _put(kind, row.key, row.value);
      }
    });
  }

  int score(String id, int now) {
    final r = _db.select('SELECT * FROM routes WHERE id=?', [id]).firstOrNull;
    if (r == null || now - (r['updated'] as int) > 604800000) return 0;
    return (r['score'] as int) - ((r['until_ms'] as int) > now ? 200 : 0);
  }

  void report(String id, bool success, int now) {
    _transaction(() {
      final old =
          _db.select('SELECT score FROM routes WHERE id=? AND updated>?', [
                id,
                now - 604800000,
              ]).firstOrNull?['score']
              as int? ??
          0;
      final next = (old + (success ? 12 : -25)).clamp(-60, 60);
      _db.execute('INSERT OR REPLACE INTO routes VALUES(?,?,?,?)', [
        id,
        next,
        success ? 0 : now + 90000,
        now,
      ]);
      _db.execute(
        'DELETE FROM routes WHERE id IN (SELECT id FROM routes ORDER BY updated DESC LIMIT -1 OFFSET 512)',
      );
    });
  }

  void close() => _db.dispose();
}
