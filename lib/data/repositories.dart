import 'dart:io';

import 'anki_database.dart';
import 'models.dart';

/// CRUD repositories over [AnkiDatabase].
///
/// Deletes are soft in the sync sense: the row is removed and a
/// [Grave] tombstone is recorded (type 0 = note, 1 = card), so a
/// later sync phase can propagate the deletion. This matches the
/// brief's Step 3 requirement ("删除记录进 graves").
///
/// Insert semantics for explicit ids: the in-memory backend
/// replaces an existing row with the same id; the SQLite backend
/// runs a plain INSERT and conflicts on a duplicate id. Callers
/// that re-import therefore delete before inserting (the importer
/// does this for every row it writes), so re-import is an upsert
/// in practice on both backends — but a bare duplicate insert is
/// NOT silently replaced on SQLite.

/// Thrown by [DeckRepository.create] when a deck with the same trimmed name
/// already exists in the `decks` table.
class DuplicateDeckNameException implements Exception {
  const DuplicateDeckNameException(this.name);

  final String name;

  @override
  String toString() => 'DuplicateDeckNameException: deck "$name" already exists.';
}

class DeckRepository {
  DeckRepository(this.db);
  final AnkiDatabase db;

  Future<int> insert(Deck deck) => db.insertDeck(deck);

  /// Returns whether any row in `decks` already has the trimmed [name].
  Future<bool> existsByName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    final rows =
        await db.backend.query('decks', whereColumn: 'name', whereValue: trimmed);
    return rows.isNotEmpty;
  }

  /// Creates a new deck with trimmed [name], rejecting empty/separator-only
  /// names with [ArgumentError] and duplicate names with
  /// [DuplicateDeckNameException].
  Future<int> create(String name, {int? configId}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty ||
        trimmed.split('::').every((s) => s.trim().isEmpty)) {
      throw ArgumentError('Deck name must not be empty.');
    }
    return db.transaction(() async {
      final existing = await db.backend
          .query('decks', whereColumn: 'name', whereValue: trimmed);
      if (existing.isNotEmpty) {
        throw DuplicateDeckNameException(trimmed);
      }
      return db.insertDeck(Deck(name: trimmed, configId: configId));
    });
  }

  Future<Deck?> getById(int id) async {
    final rows =
        await db.backend.query('decks', whereColumn: 'id', whereValue: id);
    return rows.isEmpty ? null : Deck.fromMap(rows.first);
  }

  Future<List<Deck>> getAll() => db.decks();

  Future<int> update(Deck deck) {
    if (deck.id == null) {
      throw ArgumentError('Deck must have an id to update.');
    }
    return db.backend.update('decks', deck.toMap(), 'id', deck.id);
  }

  /// Deletes [id] (and optionally its `::` subdecks) along with owned cards,
  /// orphaned notes, per-deck metadata, and media scope bindings inside a
  /// single transaction, recording sync tombstones in `graves` (0=note,
  /// 1=card, 2=deck). Historical `revlog` entries are intentionally preserved
  /// (Anki standard) so cumulative study stats and streaks remain accurate.
  /// When [mediaDirectory] is provided, unreferenced blobs under `_blobs/` are
  /// pruned strictly AFTER the database transaction commits.
  Future<int> delete(
    int id, {
    bool includeSubdecks = true,
    Directory? mediaDirectory,
  }) =>
      deleteDecks(
        [id],
        includeSubdecks: includeSubdecks,
        mediaDirectory: mediaDirectory,
      );

  /// Deletes all decks in [ids] (and optionally their `::` subdecks) atomically.
  /// See [delete] for cascade, tombstone, revlog, and blob-pruning semantics.
  Future<int> deleteDecks(
    Iterable<int> ids, {
    bool includeSubdecks = true,
    Directory? mediaDirectory,
  }) async {
    final requested = ids.toSet();
    if (requested.isEmpty) return 0;

    final deletedDeckCount = await db.transaction(() async {
      final allDecks = await db.decks();
      final byId = <int, Deck>{
        for (final d in allDecks)
          if (d.id != null) d.id!: d,
      };
      final targetIds = <int>{};
      for (final id in requested) {
        final deck = byId[id];
        if (deck == null) continue;
        targetIds.add(id);
        if (includeSubdecks && deck.name.isNotEmpty) {
          final prefix = '${deck.name}::';
          for (final other in allDecks) {
            if (other.id != null && other.name.startsWith(prefix)) {
              targetIds.add(other.id!);
            }
          }
        }
      }
      if (targetIds.isEmpty) return 0;

      final existingGraves = await db.graves();
      final seenGraves = <String>{
        for (final g in existingGraves) '${g.oid}:${g.type}',
      };
      Future<void> recordGrave(int oid, int type) async {
        final key = '$oid:$type';
        if (seenGraves.add(key)) {
          await db.insertGrave(Grave(oid: oid, type: type));
        }
      }

      final deletedCardIds = <int>[];
      final candidateNoteIds = <int>{};
      final cardRepo = CardRepository(db);
      for (final deckId in targetIds) {
        final cards = await cardRepo.getByDeck(deckId);
        for (final card in cards) {
          if (card.id != null) deletedCardIds.add(card.id!);
          candidateNoteIds.add(card.nid);
        }
      }

      for (final deckId in targetIds) {
        await db.backend.delete('cards', 'did', deckId);
      }
      for (final cardId in deletedCardIds) {
        await recordGrave(cardId, 1);
      }

      if (candidateNoteIds.isNotEmpty) {
        final remainingCards = await db.backend.query('cards');
        final referencedNids = <int>{
          for (final row in remainingCards)
            if (row['nid'] is int) row['nid']! as int,
        };
        for (final nid in candidateNoteIds) {
          if (!referencedNids.contains(nid)) {
            final removed = await db.backend.delete('notes', 'id', nid);
            if (removed > 0) {
              await recordGrave(nid, 0);
            }
          }
        }
      }

      final mediaRepo = DeckMediaRepository(db);
      var deleted = 0;
      for (final deckId in targetIds) {
        await mediaRepo.unbindDeck(deckId);
        await db.backend.delete('meta', 'key', 'crt_$deckId');
        deleted += await db.backend.delete('decks', 'id', deckId);
        await recordGrave(deckId, 2);
      }
      return deleted;
    });

    if (deletedDeckCount > 0 && mediaDirectory != null) {
      await DeckMediaRepository(db).pruneUnreferencedBlobs(mediaDirectory);
    }
    return deletedDeckCount;
  }
}

class DeckConfigRepository {
  DeckConfigRepository(this.db);
  final AnkiDatabase db;

  Future<int> insert(DeckConfig config) => db.insertDeckConfig(config);

  Future<DeckConfig?> getById(int id) async {
    final rows = await db.backend
        .query('deck_configs', whereColumn: 'id', whereValue: id);
    return rows.isEmpty ? null : DeckConfig.fromMap(rows.first);
  }

  Future<List<DeckConfig>> getAll() => db.deckConfigs();

  Future<int> update(DeckConfig config) {
    if (config.id == null) {
      throw ArgumentError('DeckConfig must have an id to update.');
    }
    return db.backend
        .update('deck_configs', config.toMap(), 'id', config.id);
  }

  Future<int> delete(int id) =>
      db.backend.delete('deck_configs', 'id', id);
}

class NoteRepository {
  NoteRepository(this.db);
  final AnkiDatabase db;

  Future<int> insert(Note note) => db.insertNote(note);

  Future<Note?> getById(int id) async {
    final rows =
        await db.backend.query('notes', whereColumn: 'id', whereValue: id);
    return rows.isEmpty ? null : Note.fromMap(rows.first);
  }

  Future<List<Note>> getAll() => db.notes();

  Future<List<Note>> getByModel(int mid) async {
    final rows = await db.backend
        .query('notes', whereColumn: 'mid', whereValue: mid);
    return rows.map(Note.fromMap).toList();
  }

  Future<int> update(Note note) {
    if (note.id == null) {
      throw ArgumentError('Note must have an id to update.');
    }
    return db.backend.update('notes', note.toMap(), 'id', note.id);
  }

  /// Deletes the note and records a note-type grave (type 0).
  Future<void> delete(int id) async {
    await db.transaction(() async {
      await db.backend.delete('notes', 'id', id);
      await db.insertGrave(Grave(oid: id, type: 0));
    });
  }

  /// Creates a note by filling fields into an EXISTING note type
  /// (Task 9: create means filling an existing type, never a new
  /// one). Throws [ArgumentError] when no template rows exist for
  /// [note.mid]; use [createInNewType] for the unsupported path.
  Future<int> createInExistingType(Note note) async {
    final types = await NoteTypeRepository(db).getByModel(note.mid);
    if (types.isEmpty) {
      throw ArgumentError('No note type exists for model id ${note.mid}.');
    }
    return insert(note);
  }

  /// Edits field contents only (Task 9): loads the note, replaces
  /// [flds], keeps mid/guid/tags, and bumps `mod` to now.
  /// Template HTML/CSS are never touched here; see [editTemplate].
  Future<int> updateFields(int id, String flds) async {
    final note = await getById(id);
    if (note == null) {
      throw StateError('Note $id not found.');
    }
    return update(note.copyWith(
      flds: flds,
      mod: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    ));
  }

  /// Phase-1 scope boundary (ruling R5): creating a note in a brand
  /// new note type is not supported; fill fields into existing types.
  Never createInNewType() {
    throw UnsupportedError(
      'Creating notes in a new note type is out of scope for phase 1.',
    );
  }

  /// Phase-1 scope boundary (ruling R5): template HTML/CSS editing
  /// is not supported; only field contents are editable.
  Never editTemplate() {
    throw UnsupportedError(
      'Editing note-type templates is out of scope for phase 1.',
    );
  }
}

class CardRepository {
  CardRepository(this.db);
  final AnkiDatabase db;

  Future<int> insert(Card card) => db.insertCard(card);

  Future<Card?> getById(int id) async {
    final rows =
        await db.backend.query('cards', whereColumn: 'id', whereValue: id);
    return rows.isEmpty ? null : Card.fromMap(rows.first);
  }

  Future<List<Card>> getAll() => db.cards();

  Future<List<Card>> getByDeck(int did) async {
    final rows = await db.backend
        .query('cards', whereColumn: 'did', whereValue: did);
    return rows.map(Card.fromMap).toList();
  }

  Future<List<Card>> getByNote(int nid) async {
    final rows = await db.backend
        .query('cards', whereColumn: 'nid', whereValue: nid);
    return rows.map(Card.fromMap).toList();
  }

  Future<int> update(Card card) {
    if (card.id == null) {
      throw ArgumentError('Card must have an id to update.');
    }
    return db.backend.update('cards', card.toMap(), 'id', card.id);
  }

  Future<int> count() async =>
      (await db.backend.query('cards')).length;

  /// Deletes the card and records a card-type grave (type 1).
  Future<void> delete(int id) async {
    await db.transaction(() async {
      await db.backend.delete('cards', 'id', id);
      await db.insertGrave(Grave(oid: id, type: 1));
    });
  }
}

class NoteTypeRepository {
  NoteTypeRepository(this.db);
  final AnkiDatabase db;

  Future<int> insert(NoteType noteType) => db.insertNoteType(noteType);

  Future<NoteType?> getById(int id) async {
    final rows = await db.backend
        .query('notetypes', whereColumn: 'id', whereValue: id);
    return rows.isEmpty ? null : NoteType.fromMap(rows.first);
  }

  Future<List<NoteType>> getAll() => db.noteTypes();

  /// Template rows of one Anki model, in template order. Row ids
  /// follow Task 3's convention (model id * 1000 + template index),
  /// so filtering the id range recovers the model's templates.
  Future<List<NoteType>> getByModel(int modelId) async {
    final all = await db.noteTypes();
    final rows = all
        .where((t) =>
            t.id != null &&
            t.id! >= modelId * 1000 &&
            t.id! < (modelId + 1) * 1000)
        .toList()
      ..sort((a, b) => a.id!.compareTo(b.id!));
    return rows;
  }

  Future<int> update(NoteType noteType) {
    if (noteType.id == null) {
      throw ArgumentError('NoteType must have an id to update.');
    }
    return db.backend
        .update('notetypes', noteType.toMap(), 'id', noteType.id);
  }

  Future<int> delete(int id) =>
      db.backend.delete('notetypes', 'id', id);
}

class RevlogRepository {
  RevlogRepository(this.db);
  final AnkiDatabase db;

  Future<int> insert(Revlog entry) => db.insertRevlog(entry);

  Future<List<Revlog>> getByCard(int cid) async {
    final rows = await db.backend
        .query('revlog', whereColumn: 'cid', whereValue: cid);
    return rows.map(Revlog.fromMap).toList();
  }

  Future<List<Revlog>> getAll() => db.revlogs();
}

/// Manages per-deck scoped media mappings and content-addressed blobs.
///
/// Each import allocates a `scope_id` mapped in `deck_media_scopes` to
/// the decks it created/updated, and writes `filename -> storage_path`
/// entries into `media_files`. Legacy decks without a scope entry
/// return a `null` map from [mediaMapForDeck] so callers fall back to
/// flat files in the media directory.
class DeckMediaRepository {
  DeckMediaRepository(this.db);

  static const String blobsDirName = '_blobs';
  static const String _nextScopeMetaKey = 'next_media_scope_id';

  final AnkiDatabase db;

  Future<int?> scopeIdForDeck(int deckId) async {
    final rows = await db.backend.query(
      'deck_media_scopes',
      whereColumn: 'deck_id',
      whereValue: deckId,
    );
    if (rows.isEmpty) return null;
    return rows.first['scope_id'] as int?;
  }

  Future<Map<String, String>> mediaMapForScope(int scopeId) async {
    final rows = await db.backend.query(
      'media_files',
      whereColumn: 'scope_id',
      whereValue: scopeId,
    );
    final result = <String, String>{};
    for (final row in rows) {
      final filename = row['filename'] as String?;
      final storagePath = row['storage_path'] as String?;
      if (filename != null &&
          filename.isNotEmpty &&
          storagePath != null &&
          storagePath.isNotEmpty) {
        result[filename] = storagePath;
      }
    }
    return result;
  }

  /// Returns the media mapping for [deckId], or `null` when the deck
  /// has no scope entry (legacy flat-directory storage).
  Future<Map<String, String>?> mediaMapForDeck(int deckId) async {
    final scopeId = await scopeIdForDeck(deckId);
    if (scopeId == null) return null;
    return mediaMapForScope(scopeId);
  }

  /// Allocates a fresh media scope inside the caller's transaction,
  /// stores [mediaEntries], rebinds [deckIds], and cleans up any
  /// previously bound scope records that become unreferenced.
  Future<int> bindImportMedia({
    required Iterable<int> deckIds,
    required Map<String, String> mediaEntries,
  }) async {
    final uniqueDeckIds = deckIds.toSet().toList();
    if (uniqueDeckIds.isEmpty) return 0;

    final oldScopeIds = <int>{};
    for (final deckId in uniqueDeckIds) {
      final existing = await scopeIdForDeck(deckId);
      if (existing != null) oldScopeIds.add(existing);
    }

    final scopeId = (await db.meta(_nextScopeMetaKey) ?? 0) + 1;
    await db.setMeta(_nextScopeMetaKey, scopeId);

    for (final entry in mediaEntries.entries) {
      await db.backend.insert('media_files', {
        'scope_id': scopeId,
        'filename': entry.key,
        'storage_path': entry.value,
      });
    }

    for (final deckId in uniqueDeckIds) {
      await db.backend.delete('deck_media_scopes', 'deck_id', deckId);
      await db.backend.insert('deck_media_scopes', {
        'deck_id': deckId,
        'scope_id': scopeId,
      });
    }

    for (final oldScopeId in oldScopeIds) {
      if (oldScopeId == scopeId) continue;
      await _deleteScopeIfUnreferenced(oldScopeId);
    }
    return scopeId;
  }

  /// Unbinds [deckId] from its media scope and deletes that scope's
  /// `media_files` rows when no other deck references it.
  Future<void> unbindDeck(int deckId) async {
    final scopeId = await scopeIdForDeck(deckId);
    await db.backend.delete('deck_media_scopes', 'deck_id', deckId);
    if (scopeId != null) {
      await _deleteScopeIfUnreferenced(scopeId);
    }
  }

  Future<void> _deleteScopeIfUnreferenced(int scopeId) async {
    final remaining = await db.backend.query(
      'deck_media_scopes',
      whereColumn: 'scope_id',
      whereValue: scopeId,
    );
    if (remaining.isEmpty) {
      await db.backend.delete('media_files', 'scope_id', scopeId);
    }
  }

  /// Deletes unreferenced blob files under `<mediaDirectory>/_blobs`
  /// and removes empty shard subdirectories. Never touches legacy flat
  /// files outside `_blobs`.
  Future<int> pruneUnreferencedBlobs(Directory mediaDirectory) async {
    final blobsRoot = Directory('${mediaDirectory.path}/$blobsDirName');
    if (!await blobsRoot.exists()) return 0;

    final scopeRows = await db.backend.query('deck_media_scopes');
    final activeScopes = <int>{};
    for (final row in scopeRows) {
      final scopeId = row['scope_id'] as int?;
      if (scopeId != null) activeScopes.add(scopeId);
    }

    final referencedPaths = <String>{};
    if (activeScopes.isNotEmpty) {
      final mediaRows = await db.backend.query('media_files');
      for (final row in mediaRows) {
        final scopeId = row['scope_id'] as int?;
        final storagePath = row['storage_path'] as String?;
        if (scopeId != null &&
            activeScopes.contains(scopeId) &&
            storagePath != null &&
            storagePath.isNotEmpty) {
          referencedPaths.add(storagePath.replaceAll(r'\', '/'));
        }
      }
    }

    final normalizedRoot = blobsRoot.path
        .replaceAll(r'\', '/')
        .replaceFirst(RegExp(r'/+$'), '');
    final prefix = '$normalizedRoot/';
    final dirs = <Directory>[];
    var pruned = 0;

    await for (final entity
        in blobsRoot.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        final normalizedFile = entity.path.replaceAll(r'\', '/');
        if (!normalizedFile.startsWith(prefix)) continue;
        final rel = '$blobsDirName/${normalizedFile.substring(prefix.length)}';
        if (!referencedPaths.contains(rel)) {
          await entity.delete();
          pruned++;
        }
      } else if (entity is Directory) {
        dirs.add(entity);
      }
    }

    dirs.sort((a, b) => b.path.length.compareTo(a.path.length));
    for (final dir in dirs) {
      if (await dir.exists() && await dir.list(followLinks: false).isEmpty) {
        await dir.delete();
      }
    }

    return pruned;
  }
}
