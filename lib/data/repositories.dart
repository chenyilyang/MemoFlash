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

class DeckRepository {
  DeckRepository(this.db);
  final AnkiDatabase db;

  Future<int> insert(Deck deck) => db.insertDeck(deck);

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

  Future<int> delete(int id) => db.backend.delete('decks', 'id', id);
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
