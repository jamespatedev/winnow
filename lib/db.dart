import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Local state in SQLite (app data; survives updates, cleared on uninstall). Each table is id -> JSON.
class Db {
  Db._(this._db);

  final Database _db;

  /// The app ID was net.jamespate.winnow until 0.65 (it's photos.winnow now), and the Mac and Linux data folders are
  /// named after it: the first time the new folder has no database, the old folder's files are copied in.
  @visibleForTesting
  static Future<void> moveFromOldId(String dir) async {
    if (await File(p.join(dir, 'winnow.db')).exists()) return;
    final old = Directory(p.join(p.dirname(dir), 'net.jamespate.winnow'));
    if (p.basename(dir) == 'net.jamespate.winnow' || !await old.exists()) return;
    await for (final e in old.list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final to = File(p.join(dir, p.relative(e.path, from: old.path)));
      await to.parent.create(recursive: true);
      await e.copy(to.path);
    }
  }

  /// Opens Winnow's database; [at] is a file path to use instead (tests).
  static Future<Db> open({String? at}) async {
    final String dir;
    if (at != null) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      dir = p.dirname(at);
    } else if (Platform.isMacOS || Platform.isLinux || Platform.isWindows) {
      // sqflite's own location on a computer is beside the program (or a build folder); use the app's data folder.
      if (!Platform.isMacOS) {
        sqfliteFfiInit();
        databaseFactory = databaseFactoryFfi;
      }
      dir = (await getApplicationSupportDirectory()).path;
      await moveFromOldId(dir);
    } else {
      dir = await getDatabasesPath();
    }
    final path = at ?? p.join(dir, 'winnow.db');
    // v2: b2 (Backblaze B2 uploads). v3: webdav, gphotos.
    final db = await openDatabase(
      path,
      version: 3,
      onCreate: (db, _) async {
        for (final t in ['decisions', 'albums', 'uploads', 'meta', 'b2', 'webdav', 'gphotos']) {
          await db.execute('CREATE TABLE $t (id TEXT PRIMARY KEY, json TEXT NOT NULL)');
        }
      },
      onUpgrade: (db, from, _) async {
        if (from < 2) await db.execute('CREATE TABLE b2 (id TEXT PRIMARY KEY, json TEXT NOT NULL)');
        if (from < 3) {
          for (final t in ['webdav', 'gphotos']) {
            await db.execute('CREATE TABLE $t (id TEXT PRIMARY KEY, json TEXT NOT NULL)');
          }
        }
      },
    );
    return Db._(db);
  }

  final _tables = <String>{};

  /// File stores each get a table, made the first time it's used.
  Future<void> _ensure(String table) async {
    if (_tables.contains(table)) return;
    await _db.execute('CREATE TABLE IF NOT EXISTS $table (id TEXT PRIMARY KEY, json TEXT NOT NULL)');
    _tables.add(table);
  }

  /// Every row of [table]. Read a page at a time with a pause between, so a big table (tens of thousands of upload
  /// records) doesn't freeze the screen while it's fetched and decoded.
  Future<List<Map<String, Object?>>> all(String table) async {
    await _ensure(table);
    const page = 1000;
    final out = <Map<String, Object?>>[];
    var after = -1;
    while (true) {
      final rows = await _db.query(table,
          columns: ['rowid AS r', 'json'], where: 'rowid > ?', whereArgs: [after], orderBy: 'rowid', limit: page);
      for (final r in rows) {
        out.add(jsonDecode(r['json'] as String) as Map<String, Object?>);
      }
      if (rows.length < page) return out;
      after = rows.last['r'] as int;
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> put(String table, String id, Object? value) async {
    await _ensure(table);
    await _db.insert(table, {'id': id, 'json': jsonEncode(value)}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> putAll(String table, Map<String, Object?> values) async {
    await _ensure(table);
    final batch = _db.batch();
    values.forEach((id, v) {
      batch.insert(table, {'id': id, 'json': jsonEncode(v)}, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    await batch.commit(noResult: true);
  }

  Future<void> removeAll(String table, List<String> ids) async {
    final batch = _db.batch();
    for (final id in ids) {
      batch.delete(table, where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
  }

  /// Moves rows to new ids ([moves]: old id -> new id), fixing the 'id' inside each too. A row already at the new id
  /// stays (it was made on this phone, so it's newer).
  Future<void> rekey(String table, Map<String, String> moves) async {
    await _ensure(table);
    await _db.transaction((t) async {
      for (final r in await t.query(table)) {
        final to = moves[r['id']];
        if (to == null) continue;
        final j = jsonDecode(r['json'] as String);
        if (j is Map && j.containsKey('id')) j['id'] = to;
        await t.insert(table, {'id': to, 'json': jsonEncode(j)}, conflictAlgorithm: ConflictAlgorithm.ignore);
        await t.delete(table, where: 'id = ?', whereArgs: [r['id']]);
      }
    });
  }

  Future<void> remove(String table, String id) => _db.delete(table, where: 'id = ?', whereArgs: [id]);

  Future<T?> getMeta<T>(String key) async {
    final rows = await _db.query('meta', where: 'id = ?', whereArgs: [key]);
    if (rows.isEmpty) return null;
    return jsonDecode(rows.first['json'] as String) as T?;
  }

  Future<void> setMeta(String key, Object? value) => put('meta', key, value);

  /// Takes lease [key] for [owner] if it's free, expired or already [owner]'s, for [ttl]. Atomic across isolates (the
  /// background upload runs in its own, with its own state): one write transaction checks and takes it.
  Future<bool> lease(String key, String owner, Duration ttl) => _db.transaction((t) async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final rows = await t.query('meta', where: 'id = ?', whereArgs: [key]);
        if (rows.isNotEmpty) {
          final j = jsonDecode(rows.first['json'] as String);
          if (j is Map && j['owner'] != owner && ((j['until'] as num?) ?? 0) > now) return false;
        }
        await t.insert('meta', {'id': key, 'json': jsonEncode({'owner': owner, 'until': now + ttl.inMilliseconds})},
            conflictAlgorithm: ConflictAlgorithm.replace);
        return true;
      }, exclusive: true);

  /// Gives lease [key] back, if [owner] still holds it.
  Future<void> release(String key, String owner) => _db.transaction((t) async {
        final rows = await t.query('meta', where: 'id = ?', whereArgs: [key]);
        if (rows.isEmpty) return;
        final j = jsonDecode(rows.first['json'] as String);
        if (j is Map && j['owner'] == owner) await t.delete('meta', where: 'id = ?', whereArgs: [key]);
      }, exclusive: true);

  Future<Map<String, Object?>> allMeta() async {
    final rows = await _db.query('meta');
    return {for (final r in rows) r['id'] as String: jsonDecode(r['json'] as String)};
  }
}
