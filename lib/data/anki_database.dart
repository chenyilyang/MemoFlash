import 'package:sqlite3/sqlite3.dart';

import 'models.dart';

/// Local storage for the Anki-compatible model.
///
/// Storage approach: repositories depend on the [DatabaseBackend]
/// abstraction, not on a concrete SQLite binding. The default backend
/// is [SqliteDatabaseBackend] — real on-disk SQLite over Dart FFI
/// (package:sqlite3), which runs under `flutter test` on this Linux
/// host, unlike method-channel `sqflite`. [InMemoryDatabaseBackend]
/// remains for unit tests that do not need durability. [AnkiSchema]
/// SQL is executed by the SQLite backend on open, so the schema and
/// the repositories stay in sync. Task 3's importer writes through
/// the same repositories, so it works against either backend
/// unchanged.

/// Anki-compatible table definitions (subset used by phase 1).
class AnkiSchema {
  AnkiSchema._();

  static const String notes = '''
CREATE TABLE IF NOT EXISTS notes (
  id INTEGER PRIMARY KEY,
  guid TEXT NOT NULL,
  mid INTEGER NOT NULL,
  mod INTEGER NOT NULL DEFAULT 0,
  usn INTEGER NOT NULL DEFAULT 0,
  tags TEXT NOT NULL DEFAULT '',
  flds TEXT NOT NULL DEFAULT ''
)''';

  static const String cards = '''
CREATE TABLE IF NOT EXISTS cards (
  id INTEGER PRIMARY KEY,
  nid INTEGER NOT NULL,
  did INTEGER NOT NULL,
  ord INTEGER NOT NULL,
  mod INTEGER NOT NULL DEFAULT 0,
  usn INTEGER NOT NULL DEFAULT 0,
  type INTEGER NOT NULL DEFAULT 0,
  queue INTEGER NOT NULL DEFAULT 0,
  due INTEGER NOT NULL DEFAULT 0,
  ivl INTEGER NOT NULL DEFAULT 0,
  factor INTEGER NOT NULL DEFAULT 0,
  reps INTEGER NOT NULL DEFAULT 0,
  lapses INTEGER NOT NULL DEFAULT 0,
  stability REAL,
  difficulty REAL
)''';

  static const String revlog = '''
CREATE TABLE IF NOT EXISTS revlog (
  id INTEGER PRIMARY KEY,
  cid INTEGER NOT NULL,
  usn INTEGER NOT NULL DEFAULT 0,
  ease INTEGER NOT NULL,
  ivl INTEGER NOT NULL,
  lastIvl INTEGER NOT NULL,
  factor INTEGER NOT NULL,
  time INTEGER NOT NULL,
  type INTEGER NOT NULL
)''';

  static const String graves = '''
CREATE TABLE IF NOT EXISTS graves (
  oid INTEGER NOT NULL,
  type INTEGER NOT NULL,
  usn INTEGER NOT NULL DEFAULT 0
)''';

  static const String decks = '''
CREATE TABLE IF NOT EXISTS decks (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL DEFAULT '',
  config_id INTEGER
)''';

  static const String notetypes = '''
CREATE TABLE IF NOT EXISTS notetypes (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL DEFAULT '',
  qfmt TEXT NOT NULL DEFAULT '',
  afmt TEXT NOT NULL DEFAULT '',
  css TEXT NOT NULL DEFAULT '',
  flds TEXT NOT NULL DEFAULT '[]'
)''';

  static const String deckConfigs = '''
CREATE TABLE IF NOT EXISTS deck_configs (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL DEFAULT '',
  lsteps TEXT NOT NULL DEFAULT '[1,10]',
  gradIvl INTEGER NOT NULL DEFAULT 1,
  rlsteps TEXT NOT NULL DEFAULT '[10]'
)''';

  /// Collection-level key/value metadata. Phase 1 stores one key:
  /// `crt`, the source collection's creation timestamp (epoch
  /// seconds, Anki `col.crt`), captured at import time. It anchors
  /// review-card due day numbers (days since collection creation),
  /// which is the only anchor desktop Anki understands.
  static const String meta = '''
CREATE TABLE IF NOT EXISTS meta (
  key TEXT PRIMARY KEY,
  value INTEGER NOT NULL
)''';

  /// Per-scope media filename -> relative blob storage path mappings.
  static const String mediaFiles = '''
CREATE TABLE IF NOT EXISTS media_files (
  scope_id INTEGER NOT NULL,
  filename TEXT NOT NULL,
  storage_path TEXT NOT NULL,
  PRIMARY KEY (scope_id, filename)
)''';

  /// Maps each imported deck id to its active media scope.
  static const String deckMediaScopes = '''
CREATE TABLE IF NOT EXISTS deck_media_scopes (
  deck_id INTEGER PRIMARY KEY,
  scope_id INTEGER NOT NULL
)''';

  static const List<String> all = [
    notes,
    cards,
    revlog,
    graves,
    decks,
    notetypes,
    deckConfigs,
    meta,
    mediaFiles,
    deckMediaScopes,
  ];
}

/// Minimal row-store interface a backend must provide. Rows are
/// column-name maps; `id` is auto-assigned when absent or null.
abstract class DatabaseBackend {
  Future<int> insert(String table, Map<String, Object?> row);
  Future<List<Map<String, Object?>>> query(
    String table, {
    String? whereColumn,
    Object? whereValue,
  });
  Future<int> update(
    String table,
    Map<String, Object?> row,
    String whereColumn,
    Object? whereValue,
  );
  Future<int> delete(String table, String whereColumn, Object? whereValue);

  /// Runs [action] atomically: on error the backend state is restored.
  Future<T> transaction<T>(Future<T> Function() action);

  /// Releases backend resources. No-op by default; the SQLite
  /// backend closes its database handle here.
  Future<void> close() async {}
}

/// In-memory [DatabaseBackend]. Tables are id-keyed row maps;
/// transactions snapshot all tables and restore them on failure.
class InMemoryDatabaseBackend implements DatabaseBackend {
  final Map<String, Map<int, Map<String, Object?>>> _tables = {};
  final Map<String, int> _nextId = {};

  Map<int, Map<String, Object?>> _table(String name) =>
      _tables.putIfAbsent(name, () => {});

  @override
  Future<int> insert(String table, Map<String, Object?> row) async {
    final rows = _table(table);
    final rawId = row['id'] as int?;
    final id = rawId ?? (_nextId[table] = (_nextId[table] ?? 0) + 1);
    if (rawId != null && rawId >= (_nextId[table] ?? 0)) {
      _nextId[table] = rawId;
    }
    final stored = Map<String, Object?>.from(row)..['id'] = id;
    rows[id] = stored;
    return id;
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    String? whereColumn,
    Object? whereValue,
  }) async {
    final rows = _table(table).values;
    final selected = whereColumn == null
        ? rows
        : rows.where((r) => r[whereColumn] == whereValue);
    return selected.map((r) => Map<String, Object?>.from(r)).toList();
  }

  @override
  Future<int> update(
    String table,
    Map<String, Object?> row,
    String whereColumn,
    Object? whereValue,
  ) async {
    var count = 0;
    for (final entry in _table(table).entries) {
      if (entry.value[whereColumn] == whereValue) {
        entry.value.addAll(row);
        count++;
      }
    }
    return count;
  }

  @override
  Future<int> delete(
    String table,
    String whereColumn,
    Object? whereValue,
  ) async {
    final rows = _table(table);
    final doomed = rows.entries
        .where((e) => e.value[whereColumn] == whereValue)
        .map((e) => e.key)
        .toList();
    for (final key in doomed) {
      rows.remove(key);
    }
    return doomed.length;
  }

  @override
  Future<T> transaction<T>(Future<T> Function() action) async {
    final snapshot = _tables.map(
      (name, rows) => MapEntry(
        name,
        rows.map((id, row) => MapEntry(id, Map<String, Object?>.from(row))),
      ),
    );
    final snapshotNextId = Map<String, int>.from(_nextId);
    try {
      return await action();
    } catch (_) {
      _tables
        ..clear()
        ..addAll(snapshot);
      _nextId
        ..clear()
        ..addAll(snapshotNextId);
      rethrow;
    }
  }

  @override
  Future<void> close() async {}
}

/// [DatabaseBackend] on real on-disk SQLite via Dart FFI
/// (package:sqlite3). Table and column names are internal constants
/// from the repositories, never user input, so they are interpolated
/// into SQL while all values are bound as parameters.
///
/// The database handle is synchronous; calls are wrapped in
/// [Future]s to satisfy the async interface. All operations are
/// local and fast. Transactions use SAVEPOINTs so nesting is safe.
class SqliteDatabaseBackend implements DatabaseBackend {
  SqliteDatabaseBackend._(this._db);

  /// Opens (or creates) the SQLite file at [path] and executes
  /// [AnkiSchema] on it. Throws if the schema cannot be applied;
  /// the handle is disposed on that path.
  factory SqliteDatabaseBackend.open(String path) {
    final db = sqlite3.open(path);
    try {
      for (final statement in AnkiSchema.all) {
        db.execute(statement);
      }
    } catch (_) {
      db.close();
      rethrow;
    }
    return SqliteDatabaseBackend._(db);
  }

  /// In-memory SQLite database: the same engine, no file. Useful
  /// for tests that want real SQL semantics without durability.
  factory SqliteDatabaseBackend.openInMemory() {
    final db = sqlite3.openInMemory();
    for (final statement in AnkiSchema.all) {
      db.execute(statement);
    }
    return SqliteDatabaseBackend._(db);
  }

  final Database _db;
  int _transactionDepth = 0;
  bool _closed = false;

  void _checkOpen() {
    if (_closed) {
      throw StateError('SqliteDatabaseBackend is closed.');
    }
  }

  @override
  Future<int> insert(String table, Map<String, Object?> row) async {
    _checkOpen();
    // A null id means auto-assign: omit it so SQLite generates the
    // rowid. Every other column is stored as given, nulls included.
    final entries =
        row.entries.where((e) => !(e.key == 'id' && e.value == null));
    final columns = entries.map((e) => e.key).join(', ');
    final placeholders = entries.map((_) => '?').join(', ');
    final values = entries.map((e) => e.value).toList();
    _db.execute('INSERT INTO $table ($columns) VALUES ($placeholders)',
        values);
    final explicitId = row['id'] as int?;
    return explicitId ?? _db.lastInsertRowId;
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    String? whereColumn,
    Object? whereValue,
  }) async {
    _checkOpen();
    final sql = StringBuffer('SELECT * FROM $table');
    final params = <Object?>[];
    if (whereColumn != null) {
      if (whereValue == null) {
        sql.write(' WHERE $whereColumn IS NULL');
      } else {
        sql.write(' WHERE $whereColumn = ?');
        params.add(whereValue);
      }
    }
    final result = _db.select(sql.toString(), params);
    return result
        .map((row) => Map<String, Object?>.fromEntries(
              result.columnNames.map((c) => MapEntry(c, row[c])),
            ))
        .toList();
  }

  @override
  Future<int> update(
    String table,
    Map<String, Object?> row,
    String whereColumn,
    Object? whereValue,
  ) async {
    _checkOpen();
    final assignments = row.keys.map((c) => '$c = ?').join(', ');
    final values = [...row.values, whereValue];
    _db.execute(
        'UPDATE $table SET $assignments WHERE $whereColumn = ?', values);
    return _db.updatedRows;
  }

  @override
  Future<int> delete(
    String table,
    String whereColumn,
    Object? whereValue,
  ) async {
    _checkOpen();
    _db.execute(
        'DELETE FROM $table WHERE $whereColumn = ?', [whereValue]);
    return _db.updatedRows;
  }

  @override
  Future<T> transaction<T>(Future<T> Function() action) async {
    _checkOpen();
    _transactionDepth++;
    final savepoint = 'sp$_transactionDepth';
    try {
      if (_transactionDepth == 1) {
        _db.execute('BEGIN');
      } else {
        _db.execute('SAVEPOINT $savepoint');
      }
      final result = await action();
      if (_transactionDepth == 1) {
        _db.execute('COMMIT');
      } else {
        _db.execute('RELEASE $savepoint');
      }
      return result;
    } catch (_) {
      if (_transactionDepth == 1) {
        _db.execute('ROLLBACK');
      } else {
        _db.execute('ROLLBACK TO $savepoint');
        _db.execute('RELEASE $savepoint');
      }
      rethrow;
    } finally {
      _transactionDepth--;
    }
  }

  @override
  Future<void> close() async {
    if (!_closed) {
      _closed = true;
      _db.close();
    }
  }
}

/// Typed façade over a [DatabaseBackend] for the repositories.
/// Table names match Anki (`notes`, `cards`, `revlog`, `graves`);
/// `decks` is the phase-1 local addition (see models.dart).
class AnkiDatabase {
  AnkiDatabase(this.backend);

  /// Opens (or creates) the file-backed SQLite store at [path] and
  /// executes [AnkiSchema] on it. This is the default backend for
  /// the app; pass the resulting database to the repositories.
  factory AnkiDatabase.openFile(String path) =>
      AnkiDatabase(SqliteDatabaseBackend.open(path));

  final DatabaseBackend backend;

  Future<int> insertNote(Note note) =>
      backend.insert('notes', note.toMap());
  Future<int> insertCard(Card card) =>
      backend.insert('cards', card.toMap());
  Future<int> insertRevlog(Revlog entry) =>
      backend.insert('revlog', entry.toMap());
  Future<int> insertGrave(Grave grave) =>
      backend.insert('graves', grave.toMap());
  Future<int> insertDeck(Deck deck) =>
      backend.insert('decks', deck.toMap());
  Future<int> insertNoteType(NoteType noteType) =>
      backend.insert('notetypes', noteType.toMap());
  Future<int> insertDeckConfig(DeckConfig config) =>
      backend.insert('deck_configs', config.toMap());

  Future<List<Note>> notes() async =>
      (await backend.query('notes')).map(Note.fromMap).toList();
  Future<List<Card>> cards() async =>
      (await backend.query('cards')).map(Card.fromMap).toList();
  Future<List<Revlog>> revlogs() async =>
      (await backend.query('revlog')).map(Revlog.fromMap).toList();
  Future<List<Grave>> graves() async =>
      (await backend.query('graves')).map(Grave.fromMap).toList();
  Future<List<Deck>> decks() async =>
      (await backend.query('decks')).map(Deck.fromMap).toList();
  Future<List<NoteType>> noteTypes() async => (await backend.query('notetypes'))
      .map(NoteType.fromMap)
      .toList();
  Future<List<DeckConfig>> deckConfigs() async =>
      (await backend.query('deck_configs'))
          .map(DeckConfig.fromMap)
          .toList();

  /// Upserts a collection-meta value (see [AnkiSchema.meta]).
  Future<void> setMeta(String key, int value) async {
    final existing =
        await backend.query('meta', whereColumn: 'key', whereValue: key);
    if (existing.isEmpty) {
      await backend.insert('meta', {'key': key, 'value': value});
    } else {
      await backend.update('meta', {'value': value}, 'key', key);
    }
  }

  /// Reads a collection-meta value, or null when absent.
  Future<int?> meta(String key) async {
    final rows =
        await backend.query('meta', whereColumn: 'key', whereValue: key);
    if (rows.isEmpty) return null;
    return rows.first['value'] as int?;
  }

  Future<T> transaction<T>(Future<T> Function() action) =>
      backend.transaction(action);

  Future<void> close() => backend.close();
}
