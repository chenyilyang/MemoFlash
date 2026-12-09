import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/models.dart';
import 'package:memojourney/data/repositories.dart';

void main() {
  test('note fields split on unit separator', () {
    final note = Note(flds: 'afraid\x1f害怕');
    expect(note.fields, ['afraid', '害怕']);
  });

  test('card ord selects template', () {
    expect(Card(ord: 1).templateIndex, 1);
  });

  test('repository crud round-trips a note and a card', () async {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    final notes = NoteRepository(db);
    final cards = CardRepository(db);
    final noteId = await notes.insert(
      Note(guid: 'g1', mid: 1, flds: 'hello\x1f你好', tags: 'greet'),
    );
    final note = await notes.getById(noteId);
    expect(note, isNotNull);
    expect(note!.fields, ['hello', '你好']);
    expect(note.tags, 'greet');
    final cardId = await cards.insert(
      Card(nid: noteId, did: 1, ord: 0, due: 1),
    );
    final card = await cards.getById(cardId);
    expect(card, isNotNull);
    expect(card!.templateIndex, 0);
    expect(card.nid, noteId);
  });

  test('deleting a note records a grave', () async {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    final notes = NoteRepository(db);
    final noteId = await notes.insert(Note(guid: 'g2', mid: 1, flds: 'x'));
    await notes.delete(noteId);
    expect(await notes.getById(noteId), isNull);
    final graves = await db.graves();
    // Grave type pins (final-review fix): note deletes are type 0,
    // card deletes are type 1 — sync/export reads these codes.
    expect(graves.any((g) => g.oid == noteId && g.type == 0), isTrue);
  });

  test('deleting a card records a grave', () async {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    final cards = CardRepository(db);
    final cardId = await cards.insert(Card(nid: 7, did: 1, ord: 0));
    await cards.delete(cardId);
    expect(await cards.getById(cardId), isNull);
    final graves = await db.graves();
    expect(graves.any((g) => g.oid == cardId && g.type == 1), isTrue);
  });

  test('filtered queries scope to one deck and one note', () async {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    final notes = NoteRepository(db);
    final cards = CardRepository(db);
    final noteId = await notes.insert(Note(guid: 'g3', mid: 1, flds: 'x'));
    final otherNoteId =
        await notes.insert(Note(guid: 'g4', mid: 1, flds: 'y'));
    await cards.insert(Card(nid: noteId, did: 1, ord: 0));
    await cards.insert(Card(nid: noteId, did: 1, ord: 1));
    await cards.insert(Card(nid: otherNoteId, did: 2, ord: 0));
    final byDeck = await cards.getByDeck(1);
    expect(byDeck.map((c) => c.ord).toSet(), {0, 1});
    expect(byDeck.every((c) => c.did == 1), isTrue);
    final byNote = await cards.getByNote(noteId);
    expect(byNote, hasLength(2));
    expect(byNote.every((c) => c.nid == noteId), isTrue);
    await db.close();
  });

  test('note repository boundary methods throw UnsupportedError', () {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    final notes = NoteRepository(db);
    expect(() => notes.createInNewType(), throwsUnsupportedError);
    expect(() => notes.editTemplate(), throwsUnsupportedError);
  });

  test('card carries nullable fsrs state', () {
    const card = Card(ord: 0);
    expect(card.stability, isNull);
    expect(card.difficulty, isNull);
    final rated = card.copyWith(stability: 4.0, difficulty: 3.5);
    expect(rated.stability, 4.0);
    expect(rated.difficulty, 3.5);
  });
}
