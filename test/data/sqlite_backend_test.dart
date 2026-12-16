import 'dart:convert';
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

  group('DeckRepository cascade delete (BUG-03)', () {
    test(
        'deletes owned cards, orphan notes, meta crt_<id>, media scopes and blobs, writes graves, keeps shared notes and revlogs',
        () async {
      final dir = await Directory.systemTemp.createTemp('memo-deck-del-');
      try {
        final dbPath = '${dir.path}/collection.db';
        final mediaDir = Directory('${dir.path}/media')..createSync();
        final db = AnkiDatabase.openFile(dbPath);
        try {
          // Decks: Book 1 (id=1), Book 1::Unit 1 (id=2), Book 10 (id=3)
          await DeckRepository(db).insert(Deck(id: 1, name: 'Book 1'));
          await DeckRepository(db).insert(Deck(id: 2, name: 'Book 1::Unit 1'));
          await DeckRepository(db).insert(Deck(id: 3, name: 'Book 10'));
          await db.setMeta('crt_1', 1700000001);
          await db.setMeta('crt_2', 1700000002);
          await db.setMeta('crt_3', 1700000003);

          // Notes: n10 exclusive to Book 1, n11 exclusive to Book 1::Unit 1,
          // n12 shared by Book 1::Unit 1 and Book 10, n13 exclusive to Book 10.
          await NoteRepository(db).insert(Note(id: 10, guid: 'g10', mid: 1, flds: 'a'));
          await NoteRepository(db).insert(Note(id: 11, guid: 'g11', mid: 1, flds: 'b'));
          await NoteRepository(db).insert(Note(id: 12, guid: 'g12', mid: 1, flds: 'shared'));
          await NoteRepository(db).insert(Note(id: 13, guid: 'g13', mid: 1, flds: 'keep'));

          await CardRepository(db).insert(const Card(id: 100, nid: 10, did: 1, ord: 0));
          await CardRepository(db).insert(const Card(id: 101, nid: 11, did: 2, ord: 0));
          await CardRepository(db).insert(const Card(id: 102, nid: 12, did: 2, ord: 0));
          await CardRepository(db).insert(const Card(id: 103, nid: 12, did: 3, ord: 1));
          await CardRepository(db).insert(const Card(id: 104, nid: 13, did: 3, ord: 0));

          // Revlogs should be preserved after deck deletion
          await RevlogRepository(db).insert(Revlog(id: 1000, cid: 100, ease: 3, ivl: 1));
          await RevlogRepository(db).insert(Revlog(id: 2000, cid: 104, ease: 3, ivl: 5));

          // Media scopes & blobs
          final blobOnlyA = File('${mediaDir.path}/_blobs/aa/only_a.mp3')
            ..createSync(recursive: true)
            ..writeAsBytesSync(utf8.encode('A'));
          final blobShared = File('${mediaDir.path}/_blobs/bb/shared.mp3')
            ..createSync(recursive: true)
            ..writeAsBytesSync(utf8.encode('S'));
          final mediaRepo = DeckMediaRepository(db);
          await mediaRepo.bindImportMedia(
            deckIds: [1, 2],
            mediaEntries: {
              'only_a.mp3': '_blobs/aa/only_a.mp3',
              'shared.mp3': '_blobs/bb/shared.mp3',
            },
          );
          await mediaRepo.bindImportMedia(
            deckIds: [3],
            mediaEntries: {
              'shared.mp3': '_blobs/bb/shared.mp3',
            },
          );

          final deletedDecks = await DeckRepository(db).delete(
            1,
            includeSubdecks: true,
            mediaDirectory: mediaDir,
          );
          expect(deletedDecks, 2); // Book 1 + Book 1::Unit 1; Book 10 untouched

          // Remaining decks, cards, notes
          final remDecks = await DeckRepository(db).getAll();
          expect(remDecks.map((d) => d.id), [3]);
          final remCards = await CardRepository(db).getAll();
          expect(remCards.map((c) => c.id), unorderedEquals([103, 104]));
          final remNotes = await NoteRepository(db).getAll();
          expect(remNotes.map((n) => n.id), unorderedEquals([12, 13]));

          // Revlog preserved
          final remRevlogs = await RevlogRepository(db).getAll();
          expect(remRevlogs, hasLength(2));

          // crt_1 & crt_2 deleted, crt_3 kept
          expect(await db.meta('crt_1'), isNull);
          expect(await db.meta('crt_2'), isNull);
          expect(await db.meta('crt_3'), 1700000003);

          // Graves recorded: notes 10,11 (type 0); cards 100,101,102 (type 1); decks 1,2 (type 2)
          final graves = await db.graves();
          expect(
            graves.map((g) => (g.oid, g.type)).toSet(),
            {
              (10, 0),
              (11, 0),
              (100, 1),
              (101, 1),
              (102, 1),
              (1, 2),
              (2, 2),
            },
          );

          // Media scope & blob pruning
          expect(await mediaRepo.mediaMapForDeck(1), isNull);
          expect(await mediaRepo.mediaMapForDeck(2), isNull);
          expect(await mediaRepo.mediaMapForDeck(3), isNotNull);
          expect(blobOnlyA.existsSync(), isFalse);
          expect(blobShared.existsSync(), isTrue);
        } finally {
          await db.close();
        }
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('rolls back database and leaves blobs untouched when transaction fails',
        () async {
      final dir = await Directory.systemTemp.createTemp('memo-deck-rollback-');
      try {
        final dbPath = '${dir.path}/collection.db';
        final mediaDir = Directory('${dir.path}/media')..createSync();
        final blobFile = File('${mediaDir.path}/_blobs/aa/keep.mp3')
          ..createSync(recursive: true)
          ..writeAsBytesSync(utf8.encode('KEEP'));

        final seedDb = AnkiDatabase.openFile(dbPath);
        await DeckRepository(seedDb).insert(Deck(id: 1, name: 'Deck1'));
        await NoteRepository(seedDb).insert(Note(id: 10, guid: 'g10', mid: 1, flds: 'a'));
        await CardRepository(seedDb).insert(const Card(id: 100, nid: 10, did: 1, ord: 0));
        await DeckMediaRepository(seedDb).bindImportMedia(
          deckIds: [1],
          mediaEntries: {'keep.mp3': '_blobs/aa/keep.mp3'},
        );
        await seedDb.close();

        final failingBackend = _FailingDeleteBackend(
          SqliteDatabaseBackend.open(dbPath),
          failOnTable: 'decks',
        );
        final failingDb = AnkiDatabase(failingBackend);
        try {
          await expectLater(
            DeckRepository(failingDb).delete(1, mediaDirectory: mediaDir),
            throwsStateError,
          );
        } finally {
          await failingDb.close();
        }

        // Reopen and verify full rollback + intact blob on disk
        final verifyDb = AnkiDatabase.openFile(dbPath);
        try {
          expect(await DeckRepository(verifyDb).getById(1), isNotNull);
          expect(await CardRepository(verifyDb).getByDeck(1), hasLength(1));
          expect(await NoteRepository(verifyDb).getById(10), isNotNull);
          expect(await verifyDb.graves(), isEmpty);
          expect(await DeckMediaRepository(verifyDb).mediaMapForDeck(1), isNotNull);
          expect(blobFile.existsSync(), isTrue);
        } finally {
          await verifyDb.close();
        }
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('DeckRepository.create duplicate guard & legacy data safety', () {
    test('creates trimmed deck name and rejects exact/trimmed duplicates',
        () async {
      final dir = await Directory.systemTemp.createTemp('memo-deck-create-');
      try {
        final db = AnkiDatabase.openFile('${dir.path}/collection.db');
        try {
          final repo = DeckRepository(db);
          final id = await repo.create('  测试牌组A  ');
          expect(id, greaterThan(0));
          expect(await repo.existsByName('测试牌组A'), isTrue);
          expect(await repo.existsByName('  测试牌组A '), isTrue);

          await expectLater(
            repo.create('测试牌组A'),
            throwsA(
              isA<DuplicateDeckNameException>()
                  .having((e) => e.name, 'name', '测试牌组A'),
            ),
          );
          await expectLater(
            repo.create('  测试牌组A  '),
            throwsA(isA<DuplicateDeckNameException>()),
          );

          final all = await repo.getAll();
          expect(all, hasLength(1));
          expect(all.first.name, '测试牌组A');
        } finally {
          await db.close();
        }
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('rejects empty, whitespace-only, and separator-only names', () async {
      final dir = await Directory.systemTemp.createTemp('memo-deck-empty-');
      try {
        final db = AnkiDatabase.openFile('${dir.path}/collection.db');
        try {
          final repo = DeckRepository(db);
          for (final bad in ['', '   ', '::', ' :: ']) {
            await expectLater(
              repo.create(bad),
              throwsA(isA<ArgumentError>()),
            );
          }
          expect(await repo.getAll(), isEmpty);
        } finally {
          await db.close();
        }
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('reopening legacy DB with duplicate deck names does not crash and blocks further duplicates',
        () async {
      final dir = await Directory.systemTemp.createTemp('memo-deck-legacy-');
      try {
        final dbPath = '${dir.path}/collection.db';
        final seedDb = AnkiDatabase.openFile(dbPath);
        await DeckRepository(seedDb).insert(Deck(id: 1, name: 'LegacyDup'));
        await DeckRepository(seedDb).insert(Deck(id: 2, name: 'LegacyDup'));
        await seedDb.close();

        final reopened = AnkiDatabase.openFile(dbPath);
        try {
          final repo = DeckRepository(reopened);
          expect((await repo.getAll()).map((d) => d.id), [1, 2]);
          await expectLater(
            repo.create('LegacyDup'),
            throwsA(isA<DuplicateDeckNameException>()),
          );
          expect(await repo.getAll(), hasLength(2));

          final newId = await repo.create('NewDeck');
          expect(newId, greaterThan(2));
          expect(await repo.getAll(), hasLength(3));
        } finally {
          await reopened.close();
        }
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });
}

class _FailingDeleteBackend implements DatabaseBackend {
  _FailingDeleteBackend(this._inner, {required this.failOnTable});

  final DatabaseBackend _inner;
  final String failOnTable;

  @override
  Future<int> insert(String table, Map<String, Object?> row) =>
      _inner.insert(table, row);

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    String? whereColumn,
    Object? whereValue,
  }) =>
      _inner.query(table, whereColumn: whereColumn, whereValue: whereValue);

  @override
  Future<int> update(
    String table,
    Map<String, Object?> row,
    String whereColumn,
    Object? whereValue,
  ) =>
      _inner.update(table, row, whereColumn, whereValue);

  @override
  Future<int> delete(String table, String whereColumn, Object? whereValue) {
    if (table == failOnTable) {
      throw StateError('Simulated delete failure on $table');
    }
    return _inner.delete(table, whereColumn, whereValue);
  }

  @override
  Future<T> transaction<T>(Future<T> Function() action) =>
      _inner.transaction(action);

  @override
  Future<void> close() => _inner.close();
}
