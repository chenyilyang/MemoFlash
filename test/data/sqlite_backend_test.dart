import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/models.dart';
import 'package:memojourney/data/repositories.dart';

void main() {
  test('sqlite backend persists rows across close and reopen', () async {
    final dir =
        await Directory.systemTemp.createTemp('memojourney-sqlite-');
    try {
      final path = '${dir.path}/collection.db';
      final db = AnkiDatabase.openFile(path);
      final noteId = await NoteRepository(db).insert(
        Note(guid: 'g1', mid: 1, flds: 'afraid\x1f害怕'),
      );
      await CardRepository(db).insert(
        Card(nid: noteId, did: 1, ord: 0, due: 5, ivl: 3),
      );
      await NoteRepository(db).delete(noteId);
      await db.close();

      final reopened = AnkiDatabase.openFile(path);
      try {
        final savedCards = await CardRepository(reopened).getAll();
        final savedGraves = await reopened.graves();
        expect(savedCards.length, 1);
        expect(savedCards.first.due, 5);
        expect(savedCards.first.ivl, 3);
        expect(savedCards.first.nid, noteId);
        // The note is gone but its grave survived the restart.
        expect(await NoteRepository(reopened).getById(noteId), isNull);
        expect(savedGraves.length, 1);
        expect(savedGraves.first.oid, noteId);
        expect(savedGraves.first.type, 0);
      } finally {
        await reopened.close();
      }
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('sqlite backend runs the Anki schema on open', () async {
    final backend = SqliteDatabaseBackend.openInMemory();
    try {
      final id = await backend.insert(
        'notes',
        Note(guid: 'g', mid: 1, flds: 'a').toMap(),
      );
      final rows = await backend.query(
        'notes',
        whereColumn: 'id',
        whereValue: id,
      );
      expect(rows.length, 1);
      expect(rows.first['guid'], 'g');
    } finally {
      await backend.close();
    }
  });

  test('sqlite backend transaction rolls back on failure', () async {
    final backend = SqliteDatabaseBackend.openInMemory();
    try {
      await expectLater(
        backend.transaction(() async {
          await backend.insert(
            'notes',
            Note(guid: 'doomed', mid: 1, flds: 'x').toMap(),
          );
          throw StateError('boom');
        }),
        throwsStateError,
      );
      expect(await backend.query('notes'), isEmpty);
    } finally {
      await backend.close();
    }
  });
}
