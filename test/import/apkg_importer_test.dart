import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/audio/audio_service.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/features/review/review_page.dart';
import 'package:memojourney/import/apkg_importer.dart';
import 'package:memojourney/media/media_store.dart';
import 'package:memojourney/render/card_renderer.dart';
import 'package:memojourney/scheduling/fsrs6.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

class _RecordingAudioPlayer extends AudioPlayerBackend {
  final List<Uri> played = [];

  @override
  Future<void> play(Uri uri) async {
    played.add(uri);
  }

  @override
  Future<void> stop() async {}
}

Future<String> _buildTestApkg(
  Directory dir, {
  required String filename,
  required int deckId,
  required String deckName,
  required int modelId,
  required int noteId,
  required int cardId,
  required String flds,
  required Map<String, List<int>> mediaFiles,
  List<(String, List<int>)>? duplicateManifestEntries,
}) async {
  final collectionPath = '${dir.path}/col_$filename.sqlite';
  final src = sqlite3.sqlite3.open(collectionPath);
  src.execute(
      'CREATE TABLE col (models TEXT, decks TEXT, dconf TEXT, crt INTEGER)');
  src.execute(
      'CREATE TABLE notes (id INTEGER, guid TEXT, mid INTEGER, mod INTEGER, usn INTEGER, tags TEXT, flds TEXT)');
  src.execute(
      'CREATE TABLE cards (id INTEGER, nid INTEGER, did INTEGER, ord INTEGER, mod INTEGER, usn INTEGER, type INTEGER, queue INTEGER, due INTEGER, ivl INTEGER, factor INTEGER, reps INTEGER, lapses INTEGER)');
  final models = jsonEncode({
    '$modelId': {
      'id': modelId,
      'name': 'Model$modelId',
      'css': '',
      'flds': [
        {'name': 'Front'},
        {'name': 'Back'},
      ],
      'tmpls': [
        {'name': 'Card 1', 'qfmt': '{{Front}}', 'afmt': '{{FrontSide}}<hr>{{Back}}'},
      ],
    },
  });
  final decks = jsonEncode({
    '1': {'id': 1, 'name': 'Default'},
    '$deckId': {'id': deckId, 'name': deckName},
  });
  src.execute(
    'INSERT INTO col (models, decks, dconf, crt) VALUES (?, ?, ?, ?)',
    [models, decks, null, 1700000000],
  );
  src.execute(
    'INSERT INTO notes (id, guid, mid, mod, usn, tags, flds) VALUES (?, ?, ?, ?, ?, ?, ?)',
    [noteId, 'guid-$noteId', modelId, 0, 0, '', flds],
  );
  src.execute(
    'INSERT INTO cards (id, nid, did, ord, mod, usn, type, queue, due, ivl, factor, reps, lapses) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [cardId, noteId, deckId, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  );
  src.close();

  final collectionBytes = await File(collectionPath).readAsBytes();
  final archive = Archive()
    ..addFile(ArchiveFile(
        'collection.anki2', collectionBytes.length, collectionBytes));
  final manifest = <String, String>{};
  var index = 0;
  if (duplicateManifestEntries != null) {
    for (final (name, bytes) in duplicateManifestEntries) {
      manifest['$index'] = name;
      archive.addFile(ArchiveFile('$index', bytes.length, bytes));
      index++;
    }
  } else {
    for (final entry in mediaFiles.entries) {
      manifest['$index'] = entry.key;
      archive.addFile(
          ArchiveFile('$index', entry.value.length, entry.value));
      index++;
    }
  }
  final manifestBytes = utf8.encode(jsonEncode(manifest));
  archive.addFile(ArchiveFile('media', manifestBytes.length, manifestBytes));
  final outPath = '${dir.path}/$filename';
  await File(outPath).writeAsBytes(ZipEncoder().encode(archive));
  return outPath;
}

Future<String> _buildMultiNoteApkg(
  Directory dir, {
  required String filename,
  required int deckId,
  required String deckName,
  required int modelId,
  int crt = 1700000000,
  required List<({int id, String guid, String tags, String flds, int mod})>
      notes,
  required List<({int id, int nid, int ord, int type, int due, int ivl})> cards,
  List<({int id, int cid, int ease, int ivl, int lastIvl, int type})> revlogs =
      const [],
  Map<String, List<int>> mediaFiles = const {},
}) async {
  final collectionPath = '${dir.path}/col_$filename.sqlite';
  final src = sqlite3.sqlite3.open(collectionPath);
  src.execute(
      'CREATE TABLE col (models TEXT, decks TEXT, dconf TEXT, crt INTEGER)');
  src.execute(
      'CREATE TABLE notes (id INTEGER, guid TEXT, mid INTEGER, mod INTEGER, usn INTEGER, tags TEXT, flds TEXT)');
  src.execute(
      'CREATE TABLE cards (id INTEGER, nid INTEGER, did INTEGER, ord INTEGER, mod INTEGER, usn INTEGER, type INTEGER, queue INTEGER, due INTEGER, ivl INTEGER, factor INTEGER, reps INTEGER, lapses INTEGER)');
  src.execute(
      'CREATE TABLE revlog (id INTEGER, cid INTEGER, usn INTEGER, ease INTEGER, ivl INTEGER, lastIvl INTEGER, factor INTEGER, time INTEGER, type INTEGER)');
  final models = jsonEncode({
    '$modelId': {
      'id': modelId,
      'name': 'Model$modelId',
      'css': '',
      'flds': [
        {'name': 'Front'},
        {'name': 'Back'},
      ],
      'tmpls': [
        {
          'name': 'Card 1',
          'qfmt': '{{Front}}',
          'afmt': '{{FrontSide}}<hr>{{Back}}',
        },
      ],
    },
  });
  final decks = jsonEncode({
    '1': {'id': 1, 'name': 'Default'},
    '$deckId': {'id': deckId, 'name': deckName},
  });
  src.execute(
    'INSERT INTO col (models, decks, dconf, crt) VALUES (?, ?, ?, ?)',
    [models, decks, null, crt],
  );
  for (final n in notes) {
    src.execute(
      'INSERT INTO notes (id, guid, mid, mod, usn, tags, flds) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [n.id, n.guid, modelId, n.mod, 0, n.tags, n.flds],
    );
  }
  for (final c in cards) {
    src.execute(
      'INSERT INTO cards (id, nid, did, ord, mod, usn, type, queue, due, ivl, factor, reps, lapses) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [c.id, c.nid, deckId, c.ord, 0, 0, c.type, c.type, c.due, c.ivl, 2500, 0, 0],
    );
  }
  for (final r in revlogs) {
    src.execute(
      'INSERT INTO revlog (id, cid, usn, ease, ivl, lastIvl, factor, time, type) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [r.id, r.cid, 0, r.ease, r.ivl, r.lastIvl, 2500, 3000, r.type],
    );
  }
  src.close();

  final collectionBytes = await File(collectionPath).readAsBytes();
  final archive = Archive()
    ..addFile(ArchiveFile(
        'collection.anki2', collectionBytes.length, collectionBytes));
  final manifest = <String, String>{};
  var index = 0;
  for (final entry in mediaFiles.entries) {
    manifest['$index'] = entry.key;
    archive.addFile(ArchiveFile('$index', entry.value.length, entry.value));
    index++;
  }
  final manifestBytes = utf8.encode(jsonEncode(manifest));
  archive.addFile(ArchiveFile('media', manifestBytes.length, manifestBytes));
  final outPath = '${dir.path}/$filename';
  await File(outPath).writeAsBytes(ZipEncoder().encode(archive));
  return outPath;
}

Future<List<int>> _httpGetBytes(Uri uri) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    final res = await req.close();
    expect(res.statusCode, HttpStatus.ok);
    return await res.fold<List<int>>([], (prev, chunk) => prev..addAll(chunk));
  } finally {
    client.close(force: true);
  }
}

void main() {
  late AnkiDatabase db;
  late Directory mediaDir;

  setUp(() async {
    db = AnkiDatabase(InMemoryDatabaseBackend());
    mediaDir = await Directory.systemTemp.createTemp('memojourney-import-');
  });

  tearDown(() async {
    await db.close();
    if (await mediaDir.exists()) {
      await mediaDir.delete(recursive: true);
    }
  });

  test('imports mini package content and media', () async {
    final report = await ApkgImporter(db: db, mediaDirectory: mediaDir)
        .import('test/fixtures/mini.apkg');
    expect(report.importedNotes, 2);
    expect(report.importedCards, 2);
    expect(report.missingMedia, 0);
    expect(report.mediaImages, 1);
    expect(report.mediaAudio, 1);
    expect(report.subdeckCount, 0);
    expect(report.failed, 0);
    expect(report.skipped, 0);
    expect((await CardRepository(db).getAll()).length, 2);
    final mediaMap = await DeckMediaRepository(db).mediaMapForDeck(1700000000001);
    expect(mediaMap, isNotNull);
    expect(mediaMap!['pic.png'], startsWith('_blobs/'));
    expect(mediaMap['sound.mp3'], startsWith('_blobs/'));
    final store = MediaStore(directory: mediaDir, mediaMap: mediaMap);
    expect(store.exists('pic.png'), isTrue);
    expect(store.exists('sound.mp3'), isTrue);
  });

  test('interrupted import leaves no partial state', () async {
    await expectLater(
      ApkgImporter(db: db, mediaDirectory: mediaDir)
          .import('test/fixtures/corrupt.apkg'),
      throwsA(isA<ImportException>()),
    );
    expect(await CardRepository(db).count(), 0);
    expect((await NoteRepository(db).getAll()).length, 0);
  });

  test('invalid row rolls back the whole import', () async {
    await expectLater(
      ApkgImporter(db: db, mediaDirectory: mediaDir)
          .import('test/fixtures/broken-row.apkg'),
      throwsA(isA<ImportException>()),
    );
    expect(await CardRepository(db).count(), 0);
    expect((await NoteRepository(db).getAll()).length, 0);
  });

  test('missing media is counted, not fatal', () async {
    final report = await ApkgImporter(db: db, mediaDirectory: mediaDir)
        .import('test/fixtures/missing-media.apkg');
    expect(report.importedNotes, 2);
    expect(report.importedCards, 2);
    expect(report.missingMedia, 1);
    expect(report.mediaImages, 1);
  });

  test('zstd-compressed collection fails clearly', () async {
    // Path 1: the .anki21b filename alone triggers the zstd error,
    // even with raw (uncompressed) collection bytes.
    final bytes = await File('test/fixtures/mini.apkg').readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);
    final rebuilt = Archive();
    for (final file in archive.files) {
      if (file.name == 'collection.anki2') continue;
      rebuilt.addFile(file);
    }
    final collection =
        archive.files.firstWhere((f) => f.name == 'collection.anki2');
    rebuilt.addFile(ArchiveFile('collection.anki21b',
        (collection.content as List<int>).length, collection.content));
    final out = File('${mediaDir.path}/zstd-name.apkg');
    await out.writeAsBytes(ZipEncoder().encode(rebuilt));
    await expectLater(
      ApkgImporter(db: db, mediaDirectory: mediaDir).import(out.path),
      throwsA(isA<ImportException>().having(
          (e) => e.message, 'message', contains('zstd'))),
    );
    expect(await CardRepository(db).count(), 0);

    // Path 2: zstd magic bytes in a .anki2 entry trigger the same error.
    final magic = Archive();
    magic.addFile(ArchiveFile('collection.anki2', 8,
        [0x28, 0xB5, 0x2F, 0xFD, 0, 0, 0, 0]));
    final out2 = File('${mediaDir.path}/zstd-magic.apkg');
    await out2.writeAsBytes(ZipEncoder().encode(magic));
    await expectLater(
      ApkgImporter(db: db, mediaDirectory: mediaDir).import(out2.path),
      throwsA(isA<ImportException>().having(
          (e) => e.message, 'message', contains('zstd'))),
    );
    expect(await CardRepository(db).count(), 0);
  });

  test('database failure leaves no media behind', () async {
    // broken-row.apkg carries media (pic.png, sound.mp3) AND a card
    // with ord -1, so the database transaction throws after media
    // staging. No staged file may reach the shared media directory.
    await expectLater(
      ApkgImporter(db: db, mediaDirectory: mediaDir)
          .import('test/fixtures/broken-row.apkg'),
      throwsA(isA<ImportException>()),
    );
    expect(await CardRepository(db).count(), 0);
    expect((await NoteRepository(db).getAll()).length, 0);
    expect(await mediaDir.list().toList(), isEmpty);
  });

  test('in-package media collision with different bytes fails clearly',
      () async {
    final tmp = await Directory.systemTemp.createTemp('memojourney-inpkg-');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final pkgPath = await _buildTestApkg(
      tmp,
      filename: 'dup.apkg',
      deckId: 101,
      deckName: 'Dup',
      modelId: 101,
      noteId: 101,
      cardId: 101,
      flds: '[sound:dup.mp3]\x1fback',
      mediaFiles: const {},
      duplicateManifestEntries: [
        ('dup.mp3', [1, 2, 3]),
        ('dup.mp3', [4, 5, 6]),
      ],
    );
    await expectLater(
      ApkgImporter(db: db, mediaDirectory: mediaDir).import(pkgPath),
      throwsA(isA<ImportException>()
          .having((e) => e.message, 'message', contains('different'))),
    );
    expect(await CardRepository(db).count(), 0);
    expect(await mediaDir.list().toList(), isEmpty);
    expect(await db.backend.query('deck_media_scopes'), isEmpty);
  });

  test('media collision with identical bytes is a no-op success', () async {
    final first = await ApkgImporter(db: db, mediaDirectory: mediaDir)
        .import('test/fixtures/mini.apkg');
    expect(first.importedNotes, 2);
    final blobsDir = Directory('${mediaDir.path}/_blobs');
    final filesBefore = await blobsDir
        .list(recursive: true, followLinks: false)
        .where((e) => e is File)
        .toList();
    expect(filesBefore, hasLength(2));

    final second = await ApkgImporter(db: db, mediaDirectory: mediaDir)
        .import('test/fixtures/mini.apkg');
    expect(second.importedNotes, 0);
    expect(second.importedCards, 0);
    expect(second.updatedNotes, 0);
    expect(second.skipped, 2);
    expect(second.mediaImages, 1);
    expect(second.mediaAudio, 1);
    final filesAfter = await blobsDir
        .list(recursive: true, followLinks: false)
        .where((e) => e is File)
        .toList();
    expect(filesAfter, hasLength(2));
  });

  test('cross-deck media collision with different content isolates each deck',
      () async {
    final tmp = await Directory.systemTemp.createTemp('memojourney-cross-');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final deckAPath = await _buildTestApkg(
      tmp,
      filename: 'deckA.apkg',
      deckId: 100,
      deckName: 'DeckA',
      modelId: 100,
      noteId: 100,
      cardId: 100,
      flds: '[sound:fragment.mp3]\x1f<img src="pic.png">',
      mediaFiles: {
        'fragment.mp3': [1, 2, 3],
        'pic.png': [10, 11],
      },
    );
    final deckBPath = await _buildTestApkg(
      tmp,
      filename: 'deckB.apkg',
      deckId: 200,
      deckName: 'DeckB',
      modelId: 200,
      noteId: 200,
      cardId: 200,
      flds: '[sound:fragment.mp3]\x1f<img src="pic.png">',
      mediaFiles: {
        'fragment.mp3': [4, 5, 6, 7],
        'pic.png': [20, 21, 22],
      },
    );

    final dbPath = '${tmp.path}/collection.db';
    final fileMedia = Directory('${tmp.path}/media');
    final fileDb = AnkiDatabase.openFile(dbPath);
    try {
      await ApkgImporter(db: fileDb, mediaDirectory: fileMedia)
          .import(deckAPath);
      await ApkgImporter(db: fileDb, mediaDirectory: fileMedia)
          .import(deckBPath);
      expect(await CardRepository(fileDb).count(), 2);
    } finally {
      await fileDb.close();
    }

    final sessionA = await ReviewSession.open(
      dbPath: dbPath,
      mediaDirectory: fileMedia,
      deckId: 100,
    );
    addTearDown(() => sessionA.close());
    final sessionB = await ReviewSession.open(
      dbPath: dbPath,
      mediaDirectory: fileMedia,
      deckId: 200,
    );
    addTearDown(() => sessionB.close());

    final uriA = sessionA.mediaStore.resolve('fragment.mp3');
    final uriB = sessionB.mediaStore.resolve('fragment.mp3');
    expect(uriA, isNotNull);
    expect(uriB, isNotNull);
    expect(uriA, isNot(uriB));
    expect(await File.fromUri(uriA!).readAsBytes(), [1, 2, 3]);
    expect(await File.fromUri(uriB!).readAsBytes(), [4, 5, 6, 7]);
    expect(uriA.path, endsWith('.mp3'));
    expect(uriB.path, endsWith('.mp3'));

    expect(
      await _httpGetBytes(
          sessionA.mediaBaseUri!.resolve('/fragment.mp3')),
      [1, 2, 3],
    );
    expect(
      await _httpGetBytes(sessionA.mediaBaseUri!.resolve('/pic.png')),
      [10, 11],
    );
    expect(
      await _httpGetBytes(
          sessionB.mediaBaseUri!.resolve('/fragment.mp3')),
      [4, 5, 6, 7],
    );
    expect(
      await _httpGetBytes(sessionB.mediaBaseUri!.resolve('/pic.png')),
      [20, 21, 22],
    );

    final playerA = _RecordingAudioPlayer();
    final audioA = AudioService(store: sessionA.mediaStore, player: playerA);
    expect(await audioA.playFile('fragment.mp3'), isTrue);
    expect(await File.fromUri(playerA.played.single).readAsBytes(), [1, 2, 3]);

    final playerB = _RecordingAudioPlayer();
    final audioB = AudioService(store: sessionB.mediaStore, player: playerB);
    expect(await audioB.playFile('fragment.mp3'), isTrue);
    expect(
        await File.fromUri(playerB.played.single).readAsBytes(), [4, 5, 6, 7]);
  });

  test('cross-deck identical media deduplicates to a single blob', () async {
    final tmp = await Directory.systemTemp.createTemp('memojourney-dedup-');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final sharedBytes = [7, 8, 9, 10, 11];
    final deckAPath = await _buildTestApkg(
      tmp,
      filename: 'dedupA.apkg',
      deckId: 100,
      deckName: 'DeckA',
      modelId: 100,
      noteId: 100,
      cardId: 100,
      flds: '[sound:shared.mp3]\x1fA',
      mediaFiles: {'shared.mp3': sharedBytes},
    );
    final deckBPath = await _buildTestApkg(
      tmp,
      filename: 'dedupB.apkg',
      deckId: 200,
      deckName: 'DeckB',
      modelId: 200,
      noteId: 200,
      cardId: 200,
      flds: '[sound:shared.mp3]\x1fB',
      mediaFiles: {'shared.mp3': sharedBytes},
    );

    final importer = ApkgImporter(db: db, mediaDirectory: mediaDir);
    await importer.import(deckAPath);
    await importer.import(deckBPath);

    final blobFiles = await Directory('${mediaDir.path}/_blobs')
        .list(recursive: true, followLinks: false)
        .where((e) => e is File)
        .toList();
    expect(blobFiles, hasLength(1));

    final mapA = await DeckMediaRepository(db).mediaMapForDeck(100);
    final mapB = await DeckMediaRepository(db).mediaMapForDeck(200);
    expect(mapA!['shared.mp3'], mapB!['shared.mp3']);
    final storeA = MediaStore(directory: mediaDir, mediaMap: mapA);
    final storeB = MediaStore(directory: mediaDir, mediaMap: mapB);
    expect(await storeA.resolveFile('shared.mp3')!.readAsBytes(), sharedBytes);
    expect(await storeB.resolveFile('shared.mp3')!.readAsBytes(), sharedBytes);
  });

  test('legacy flat media store remains playable and coexists with new imports',
      () async {
    final tmp = await Directory.systemTemp.createTemp('memojourney-legacy-');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final dbPath = '${tmp.path}/collection.db';
    final fileMedia = Directory('${tmp.path}/media');
    await fileMedia.create(recursive: true);

    // Seed a legacy pre-upgrade database (no media_files/deck_media_scopes)
    // and flat files in mediaDirectory.
    final raw = sqlite3.sqlite3.open(dbPath);
    raw.execute(AnkiSchema.notes);
    raw.execute(AnkiSchema.cards);
    raw.execute(AnkiSchema.revlog);
    raw.execute(AnkiSchema.graves);
    raw.execute(AnkiSchema.decks);
    raw.execute(AnkiSchema.notetypes);
    raw.execute(AnkiSchema.deckConfigs);
    raw.execute(AnkiSchema.meta);
    raw.execute('INSERT INTO decks (id, name) VALUES (?, ?)', [10, 'LegacyDeck']);
    raw.execute(
      'INSERT INTO notetypes (id, name, qfmt, afmt, css, flds) VALUES (?, ?, ?, ?, ?, ?)',
      [10000, 'LegacyType', '{{Front}}', '{{Back}}', '', '["Front","Back"]'],
    );
    raw.execute(
      'INSERT INTO notes (id, guid, mid, flds) VALUES (?, ?, ?, ?)',
      [10, 'legacy-g', 10, '[sound:fragment.mp3]\x1flegacy'],
    );
    raw.execute(
      'INSERT INTO cards (id, nid, did, ord) VALUES (?, ?, ?, ?)',
      [10, 10, 10, 0],
    );
    raw.close();

    await File('${fileMedia.path}/fragment.mp3').writeAsBytes([9, 9, 9]);
    await File('${fileMedia.path}/legacy_only.mp3').writeAsBytes([8, 8]);

    // Legacy deck opens and plays flat files before any new import.
    final legacySession1 = await ReviewSession.open(
      dbPath: dbPath,
      mediaDirectory: fileMedia,
      deckId: 10,
    );
    expect(
      await File.fromUri(legacySession1.mediaStore.resolve('fragment.mp3')!)
          .readAsBytes(),
      [9, 9, 9],
    );
    expect(
      await _httpGetBytes(
          legacySession1.mediaBaseUri!.resolve('/fragment.mp3')),
      [9, 9, 9],
    );
    await legacySession1.close();

    // Import a new deck that also has fragment.mp3 with different bytes.
    final newPkg = await _buildTestApkg(
      tmp,
      filename: 'new.apkg',
      deckId: 200,
      deckName: 'NewDeck',
      modelId: 200,
      noteId: 200,
      cardId: 200,
      flds: '[sound:fragment.mp3]\x1fnew',
      mediaFiles: {'fragment.mp3': [4, 5, 6, 7]},
    );
    final openedDb = AnkiDatabase.openFile(dbPath);
    try {
      await ApkgImporter(db: openedDb, mediaDirectory: fileMedia)
          .import(newPkg);
    } finally {
      await openedDb.close();
    }

    // Legacy deck still reads flat [9, 9, 9]; new deck reads [4, 5, 6, 7]
    // and does not leak flat legacy_only.mp3.
    final legacySession2 = await ReviewSession.open(
      dbPath: dbPath,
      mediaDirectory: fileMedia,
      deckId: 10,
    );
    addTearDown(() => legacySession2.close());
    final newSession = await ReviewSession.open(
      dbPath: dbPath,
      mediaDirectory: fileMedia,
      deckId: 200,
    );
    addTearDown(() => newSession.close());

    expect(
      await File.fromUri(legacySession2.mediaStore.resolve('fragment.mp3')!)
          .readAsBytes(),
      [9, 9, 9],
    );
    expect(
      await File.fromUri(newSession.mediaStore.resolve('fragment.mp3')!)
          .readAsBytes(),
      [4, 5, 6, 7],
    );
    expect(newSession.mediaStore.exists('legacy_only.mp3'), isFalse);
  });

  test(
      'deleting a deck and pruning blobs preserves other decks and legacy flat media',
      () async {
    final tmp = await Directory.systemTemp.createTemp('memojourney-prune-');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final legacyFlat = File('${mediaDir.path}/legacy.mp3');
    await legacyFlat.writeAsBytes([99]);

    final deckAPath = await _buildTestApkg(
      tmp,
      filename: 'pruneA.apkg',
      deckId: 100,
      deckName: 'DeckA',
      modelId: 100,
      noteId: 100,
      cardId: 100,
      flds: '[sound:only_a.mp3]\x1f[sound:diff.mp3]',
      mediaFiles: {
        'only_a.mp3': [1],
        'shared.mp3': [2, 2],
        'diff.mp3': [3, 3, 3],
      },
    );
    final deckBPath = await _buildTestApkg(
      tmp,
      filename: 'pruneB.apkg',
      deckId: 200,
      deckName: 'DeckB',
      modelId: 200,
      noteId: 200,
      cardId: 200,
      flds: '[sound:shared.mp3]\x1f[sound:diff.mp3]',
      mediaFiles: {
        'shared.mp3': [2, 2],
        'diff.mp3': [4, 4, 4, 4],
      },
    );

    final importer = ApkgImporter(db: db, mediaDirectory: mediaDir);
    await importer.import(deckAPath);
    await importer.import(deckBPath);

    await DeckRepository(db).delete(100);
    final pruned = await DeckMediaRepository(db).pruneUnreferencedBlobs(mediaDir);
    expect(pruned, 2);

    expect(await legacyFlat.exists(), isTrue);
    expect(await legacyFlat.readAsBytes(), [99]);

    final remainingBlobs = await Directory('${mediaDir.path}/_blobs')
        .list(recursive: true, followLinks: false)
        .where((e) => e is File)
        .toList();
    expect(remainingBlobs, hasLength(2));

    final mapB = await DeckMediaRepository(db).mediaMapForDeck(200);
    final storeB = MediaStore(directory: mediaDir, mediaMap: mapB);
    expect(await storeB.resolveFile('shared.mp3')!.readAsBytes(), [2, 2]);
    expect(await storeB.resolveFile('diff.mp3')!.readAsBytes(), [4, 4, 4, 4]);
  });

  test('multi-template model imports and renders through template 1',
      () async {
    // In-test .apkg build (dconf-test pattern): one model with two
    // templates, one note, one card per template. The mid*1000+ord
    // convention is load-bearing: template 1 must resolve to
    // NoteType id 1001 and render its own question side.
    final tmp =
        await Directory.systemTemp.createTemp('memojourney-multitpl-');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final collectionPath = '${tmp.path}/collection.sqlite';
    final src = sqlite3.sqlite3.open(collectionPath);
    src.execute(
        'CREATE TABLE col (models TEXT, decks TEXT, dconf TEXT, crt INTEGER)');
    src.execute(
        'CREATE TABLE notes (id INTEGER, guid TEXT, mid INTEGER, mod INTEGER, usn INTEGER, tags TEXT, flds TEXT)');
    src.execute(
        'CREATE TABLE cards (id INTEGER, nid INTEGER, did INTEGER, ord INTEGER, mod INTEGER, usn INTEGER, type INTEGER, queue INTEGER, due INTEGER, ivl INTEGER, factor INTEGER, reps INTEGER, lapses INTEGER)');
    final models = jsonEncode({
      '1': {
        'id': 1,
        'name': 'Basic2',
        'css': '',
        'flds': [
          {'name': 'Front'},
          {'name': 'Back'},
        ],
        'tmpls': [
          {'name': 'Card 1', 'qfmt': '{{Front}}', 'afmt': '{{Back}}'},
          {'name': 'Card 2', 'qfmt': '{{Back}}', 'afmt': '{{Front}}'},
        ],
      },
    });
    final decks = jsonEncode({
      '1': {'id': 1, 'name': 'Default'},
    });
    src.execute(
      'INSERT INTO col (models, decks, dconf, crt) VALUES (?, ?, ?, ?)',
      [models, decks, null, 1700000000],
    );
    src.execute(
      'INSERT INTO notes (id, guid, mid, mod, usn, tags, flds) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [1, 'g1', 1, 0, 0, '', 'front\x1fback'],
    );
    for (final ord in [0, 1]) {
      src.execute(
        'INSERT INTO cards (id, nid, did, ord, mod, usn, type, queue, due, ivl, factor, reps, lapses) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [10 + ord, 1, 1, ord, 0, 0, 0, 0, 0, 0, 0, 0, 0],
      );
    }
    src.close();
    final collectionBytes = await File(collectionPath).readAsBytes();
    final archive = Archive()
      ..addFile(ArchiveFile(
          'collection.anki2', collectionBytes.length, collectionBytes))
      ..addFile(ArchiveFile('media', 2, utf8.encode('{}')));
    final packagePath = '${tmp.path}/multi.apkg';
    await File(packagePath).writeAsBytes(ZipEncoder().encode(archive));

    final report = await ApkgImporter(db: db, mediaDirectory: mediaDir)
        .import(packagePath);
    expect(report.importedNotes, 1);
    expect(report.importedCards, 2);
    final types = await NoteTypeRepository(db).getByModel(1);
    expect(types.map((t) => t.id).toSet(), {1000, 1001});
    final type2 = types.firstWhere((t) => t.id == 1001);
    expect(type2.qfmt, contains('{{Back}}'));
    final cards = await CardRepository(db).getAll();
    expect(cards.map((c) => c.ord).toSet(), {0, 1});
    final card1 = cards.firstWhere((c) => c.ord == 1);
    final note = await NoteRepository(db).getById(1);
    final page = CardRenderer(card1,
        note: note!, noteType: type2, mediaStore: MediaStore(files: {}));
    final html = page.load();
    expect(page.loadError, isNull);
    expect(html, contains('back'));
  });

  test('re-import upserts without duplicating rows or orphan scopes',
      () async {
    final importer = ApkgImporter(db: db, mediaDirectory: mediaDir);
    final first = await importer.import('test/fixtures/mini.apkg');
    expect(first.importedNotes, 2);
    expect(first.importedCards, 2);
    expect(first.updatedNotes, 0);
    expect(first.skipped, 0);
    final second = await importer.import('test/fixtures/mini.apkg');
    expect(second.importedNotes, 0);
    expect(second.importedCards, 0);
    expect(second.updatedNotes, 0);
    expect(second.skipped, 2);
    expect((await CardRepository(db).getAll()).length, 2);
    expect((await NoteRepository(db).getAll()).length, 2);
    final scopes = await db.backend.query('deck_media_scopes');
    expect(scopes, hasLength(1));
    final currentScopeId = scopes.single['scope_id'];
    final mediaRows = await db.backend.query('media_files');
    expect(mediaRows.every((r) => r['scope_id'] == currentScopeId), isTrue);
    expect(await DeckMediaRepository(db).pruneUnreferencedBlobs(mediaDir), 0);
  });

  group('re-import schedule preservation', () {
    test(
        're-importing identical package preserves learned schedule and FSRS state with zero additions',
        () async {
      final tmp = await Directory.systemTemp.createTemp('memojourney-reimp-');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final dbPath = '${tmp.path}/collection.db';
      final fileMedia = Directory('${tmp.path}/media');
      final fileDb = AnkiDatabase.openFile(dbPath);
      final first = await ApkgImporter(db: fileDb, mediaDirectory: fileMedia)
          .import('test/fixtures/mini.apkg');
      expect(first.importedNotes, 2);
      expect(first.importedCards, 2);
      await fileDb.close();

      final session = await ReviewSession.open(
        dbPath: dbPath,
        mediaDirectory: fileMedia,
        deckId: 1700000000001,
      );
      await session.grade(Rating.good);
      await session.grade(Rating.again);
      await session.close();

      final beforeDb = AnkiDatabase.openFile(dbPath);
      final cardsBefore = await CardRepository(beforeDb).getAll();
      cardsBefore.sort((a, b) => a.id!.compareTo(b.id!));
      final revlogsBefore = await RevlogRepository(beforeDb).getAll();
      await beforeDb.close();

      final graduatedBefore = cardsBefore.firstWhere((c) => c.type == 2);
      expect(graduatedBefore.ivl, greaterThanOrEqualTo(1));
      expect(graduatedBefore.stability, isNotNull);
      expect(graduatedBefore.difficulty, isNotNull);
      final againBefore = cardsBefore.firstWhere((c) => c.id != graduatedBefore.id);
      expect(againBefore.type, 0);
      expect(againBefore.stability, isNotNull);
      expect(againBefore.difficulty, isNotNull);

      // Also persist explicit reps/lapses/factor on the graduated card to verify
      // none of them are overwritten by re-import.
      final prepDb = AnkiDatabase.openFile(dbPath);
      await CardRepository(prepDb).update(
        graduatedBefore.copyWith(reps: 5, lapses: 2, factor: 2650),
      );
      final cardsSnapshot = await CardRepository(prepDb).getAll();
      cardsSnapshot.sort((a, b) => a.id!.compareTo(b.id!));
      await prepDb.close();

      final reimportDb = AnkiDatabase.openFile(dbPath);
      final second =
          await ApkgImporter(db: reimportDb, mediaDirectory: fileMedia)
              .import('test/fixtures/mini.apkg');
      expect(second.importedNotes, 0);
      expect(second.importedCards, 0);
      expect(second.updatedNotes, 0);
      expect(second.skipped, 2);

      final cardsAfter = await CardRepository(reimportDb).getAll();
      cardsAfter.sort((a, b) => a.id!.compareTo(b.id!));
      final revlogsAfter = await RevlogRepository(reimportDb).getAll();
      await reimportDb.close();

      expect(cardsAfter, hasLength(cardsSnapshot.length));
      for (var i = 0; i < cardsSnapshot.length; i++) {
        final b = cardsSnapshot[i];
        final a = cardsAfter[i];
        expect(a.id, b.id);
        expect(a.nid, b.nid);
        expect(a.type, b.type);
        expect(a.queue, b.queue);
        expect(a.due, b.due);
        expect(a.ivl, b.ivl);
        expect(a.factor, b.factor);
        expect(a.reps, b.reps);
        expect(a.lapses, b.lapses);
        expect(a.stability, b.stability);
        expect(a.difficulty, b.difficulty);
      }
      expect(revlogsAfter.length, revlogsBefore.length);
    });

    test(
        're-importing modified fields and tags updates note content without resetting card schedule',
        () async {
      final tmp = await Directory.systemTemp.createTemp('memojourney-upd-');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final pkg1 = await _buildMultiNoteApkg(
        tmp,
        filename: 'v1.apkg',
        deckId: 500,
        deckName: 'UpdDeck',
        modelId: 500,
        notes: [
          (
            id: 5001,
            guid: 'guid-1',
            tags: 'old-tag',
            flds: 'front1\x1fback1',
            mod: 100,
          ),
          (
            id: 5002,
            guid: 'guid-2',
            tags: 'keep-tag',
            flds: 'front2\x1fback2',
            mod: 100,
          ),
        ],
        cards: [
          (id: 6001, nid: 5001, ord: 0, type: 0, due: 0, ivl: 0),
          (id: 6002, nid: 5002, ord: 0, type: 0, due: 1, ivl: 0),
        ],
      );

      final dbPath = '${tmp.path}/collection.db';
      final fileMedia = Directory('${tmp.path}/media');
      final db1 = AnkiDatabase.openFile(dbPath);
      await ApkgImporter(db: db1, mediaDirectory: fileMedia).import(pkg1);
      await db1.close();

      final session = await ReviewSession.open(
        dbPath: dbPath,
        mediaDirectory: fileMedia,
        deckId: 500,
      );
      await session.grade(Rating.good);
      await session.close();

      final dbCheck = AnkiDatabase.openFile(dbPath);
      final gradedBefore = await CardRepository(dbCheck).getById(6001);
      await dbCheck.close();
      expect(gradedBefore!.type, 2);

      // Rebuild with modified flds/tags for guid-1 and even different source ids
      final pkg2 = await _buildMultiNoteApkg(
        tmp,
        filename: 'v2.apkg',
        deckId: 500,
        deckName: 'UpdDeck',
        modelId: 500,
        notes: [
          (
            id: 95001,
            guid: 'guid-1',
            tags: 'new-tag',
            flds: 'front1-edited\x1fback1-edited',
            mod: 200,
          ),
          (
            id: 95002,
            guid: 'guid-2',
            tags: 'keep-tag',
            flds: 'front2\x1fback2',
            mod: 100,
          ),
        ],
        cards: [
          (id: 96001, nid: 95001, ord: 0, type: 0, due: 0, ivl: 0),
          (id: 96002, nid: 95002, ord: 0, type: 0, due: 1, ivl: 0),
        ],
      );

      final db2 = AnkiDatabase.openFile(dbPath);
      final report =
          await ApkgImporter(db: db2, mediaDirectory: fileMedia).import(pkg2);
      expect(report.importedNotes, 0);
      expect(report.importedCards, 0);
      expect(report.updatedNotes, 1);
      expect(report.skipped, 1);

      final note1 = await NoteRepository(db2).getById(5001);
      final note2 = await NoteRepository(db2).getById(5002);
      final gradedAfter = await CardRepository(db2).getById(6001);
      final allCards = await CardRepository(db2).getAll();
      await db2.close();

      expect(allCards, hasLength(2));
      expect(note1!.flds, 'front1-edited\x1fback1-edited');
      expect(note1.tags, 'new-tag');
      expect(note1.mod, 200);
      expect(note2!.flds, 'front2\x1fback2');
      expect(note2.tags, 'keep-tag');
      expect(gradedAfter!.type, gradedBefore.type);
      expect(gradedAfter.queue, gradedBefore.queue);
      expect(gradedAfter.due, gradedBefore.due);
      expect(gradedAfter.ivl, gradedBefore.ivl);
      expect(gradedAfter.reps, gradedBefore.reps);
      expect(gradedAfter.stability, gradedBefore.stability);
      expect(gradedAfter.difficulty, gradedBefore.difficulty);
    });

    test('re-importing with newly added notes adds only the new notes and cards',
        () async {
      final tmp = await Directory.systemTemp.createTemp('memojourney-add-');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final pkg1 = await _buildMultiNoteApkg(
        tmp,
        filename: 'base.apkg',
        deckId: 501,
        deckName: 'AddDeck',
        modelId: 501,
        notes: [
          (id: 1, guid: 'g-1', tags: '', flds: 'a\x1f1', mod: 10),
          (id: 2, guid: 'g-2', tags: '', flds: 'b\x1f2', mod: 10),
        ],
        cards: [
          (id: 11, nid: 1, ord: 0, type: 0, due: 0, ivl: 0),
          (id: 12, nid: 2, ord: 0, type: 0, due: 1, ivl: 0),
        ],
      );
      final pkg2 = await _buildMultiNoteApkg(
        tmp,
        filename: 'plus_one.apkg',
        deckId: 501,
        deckName: 'AddDeck',
        modelId: 501,
        notes: [
          (id: 1, guid: 'g-1', tags: '', flds: 'a\x1f1', mod: 10),
          (id: 2, guid: 'g-2', tags: '', flds: 'b\x1f2', mod: 10),
          (id: 3, guid: 'g-3', tags: 'added', flds: 'c\x1f3', mod: 20),
        ],
        cards: [
          (id: 11, nid: 1, ord: 0, type: 0, due: 0, ivl: 0),
          (id: 12, nid: 2, ord: 0, type: 0, due: 1, ivl: 0),
          (id: 13, nid: 3, ord: 0, type: 0, due: 2, ivl: 0),
        ],
      );

      final dbPath = '${tmp.path}/collection.db';
      final fileMedia = Directory('${tmp.path}/media');
      final db1 = AnkiDatabase.openFile(dbPath);
      await ApkgImporter(db: db1, mediaDirectory: fileMedia).import(pkg1);
      await db1.close();

      final session = await ReviewSession.open(
        dbPath: dbPath,
        mediaDirectory: fileMedia,
        deckId: 501,
      );
      await session.grade(Rating.good);
      await session.close();

      final db2 = AnkiDatabase.openFile(dbPath);
      final report =
          await ApkgImporter(db: db2, mediaDirectory: fileMedia).import(pkg2);
      expect(report.importedNotes, 1);
      expect(report.importedCards, 1);
      expect(report.updatedNotes, 0);
      expect(report.skipped, 2);

      final notes = await NoteRepository(db2).getAll();
      final cards = await CardRepository(db2).getAll();
      final card1 = await CardRepository(db2).getById(11);
      final card3 = await CardRepository(db2).getById(13);
      await db2.close();

      expect(notes, hasLength(3));
      expect(cards, hasLength(3));
      expect(card1!.type, 2);
      expect(card1.ivl, greaterThanOrEqualTo(1));
      expect(card1.stability, isNotNull);
      expect(card3!.type, 0);
      expect(card3.stability, isNull);
      expect(card3.reps, 0);
    });

    test('re-importing package with removed notes keeps local notes and cards',
        () async {
      final tmp = await Directory.systemTemp.createTemp('memojourney-keep-');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final pkgFull = await _buildMultiNoteApkg(
        tmp,
        filename: 'full.apkg',
        deckId: 502,
        deckName: 'KeepDeck',
        modelId: 502,
        notes: [
          (id: 1, guid: 'g-1', tags: '', flds: 'a\x1f1', mod: 10),
          (id: 2, guid: 'g-2', tags: '', flds: 'b\x1f2', mod: 10),
        ],
        cards: [
          (id: 11, nid: 1, ord: 0, type: 0, due: 0, ivl: 0),
          (id: 12, nid: 2, ord: 0, type: 0, due: 1, ivl: 0),
        ],
      );
      final pkgShrunk = await _buildMultiNoteApkg(
        tmp,
        filename: 'shrunk.apkg',
        deckId: 502,
        deckName: 'KeepDeck',
        modelId: 502,
        notes: [
          (id: 1, guid: 'g-1', tags: '', flds: 'a\x1f1', mod: 10),
        ],
        cards: [
          (id: 11, nid: 1, ord: 0, type: 0, due: 0, ivl: 0),
        ],
      );

      final dbPath = '${tmp.path}/collection.db';
      final fileMedia = Directory('${tmp.path}/media');
      final db1 = AnkiDatabase.openFile(dbPath);
      await ApkgImporter(db: db1, mediaDirectory: fileMedia).import(pkgFull);
      await db1.close();

      final session = await ReviewSession.open(
        dbPath: dbPath,
        mediaDirectory: fileMedia,
        deckId: 502,
      );
      await session.grade(Rating.good);
      await session.grade(Rating.good);
      await session.close();

      final db2 = AnkiDatabase.openFile(dbPath);
      final report = await ApkgImporter(db: db2, mediaDirectory: fileMedia)
          .import(pkgShrunk);
      expect(report.importedNotes, 0);
      expect(report.importedCards, 0);
      expect(report.updatedNotes, 0);
      expect(report.skipped, 1);
      final note2 = await NoteRepository(db2).getById(2);
      final card2 = await CardRepository(db2).getById(12);
      await db2.close();

      expect(note2, isNotNull);
      expect(card2, isNotNull);
      expect(card2!.type, 2);
      expect(card2.ivl, greaterThanOrEqualTo(1));
      expect(card2.stability, isNotNull);
    });

    test('re-importing with a different col.crt keeps local crt_<deckId>',
        () async {
      final tmp = await Directory.systemTemp.createTemp('memojourney-crt-');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final pkg1 = await _buildMultiNoteApkg(
        tmp,
        filename: 'crt1.apkg',
        deckId: 503,
        deckName: 'CrtDeck',
        modelId: 503,
        crt: 1700000000,
        notes: [(id: 1, guid: 'g-1', tags: '', flds: 'a\x1f1', mod: 10)],
        cards: [(id: 11, nid: 1, ord: 0, type: 0, due: 0, ivl: 0)],
      );
      final pkg2 = await _buildMultiNoteApkg(
        tmp,
        filename: 'crt2.apkg',
        deckId: 503,
        deckName: 'CrtDeck',
        modelId: 503,
        crt: 1705000000,
        notes: [(id: 1, guid: 'g-1', tags: '', flds: 'a\x1f1', mod: 10)],
        cards: [(id: 11, nid: 1, ord: 0, type: 0, due: 0, ivl: 0)],
      );

      final dbPath = '${tmp.path}/collection.db';
      final fileMedia = Directory('${tmp.path}/media');
      final db1 = AnkiDatabase.openFile(dbPath);
      await ApkgImporter(db: db1, mediaDirectory: fileMedia).import(pkg1);
      await db1.close();

      final session = await ReviewSession.open(
        dbPath: dbPath,
        mediaDirectory: fileMedia,
        deckId: 503,
      );
      await session.grade(Rating.good);
      await session.close();

      final db2 = AnkiDatabase.openFile(dbPath);
      final cardBefore = await CardRepository(db2).getById(11);
      await ApkgImporter(db: db2, mediaDirectory: fileMedia).import(pkg2);
      final deckCrt = await db2.meta('crt_503');
      final cardAfter = await CardRepository(db2).getById(11);
      await db2.close();

      expect(deckCrt, 1700000000);
      expect(cardAfter!.due, cardBefore!.due);
      expect(cardAfter.ivl, cardBefore.ivl);
    });

    test(
        'failed re-import rolls back note updates, card progress, and media',
        () async {
      final tmp = await Directory.systemTemp.createTemp('memojourney-rb-');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final dbPath = '${tmp.path}/collection.db';
      final fileMedia = Directory('${tmp.path}/media');
      final db1 = AnkiDatabase.openFile(dbPath);
      await ApkgImporter(db: db1, mediaDirectory: fileMedia)
          .import('test/fixtures/mini.apkg');
      await db1.close();

      final session = await ReviewSession.open(
        dbPath: dbPath,
        mediaDirectory: fileMedia,
        deckId: 1700000000001,
      );
      await session.grade(Rating.good);
      await session.close();

      final brokenUpdatePkg = await _buildMultiNoteApkg(
        tmp,
        filename: 'broken_update.apkg',
        deckId: 1700000000001,
        deckName: 'Mini',
        modelId: 1700000000000,
        notes: [
          (
            id: 1001,
            guid: 'guid-aaa',
            tags: 'corrupted-tag',
            flds: 'mutated\x1fshould-rollback',
            mod: 9999999999,
          ),
          (
            id: 1002,
            guid: 'guid-bbb',
            tags: '',
            flds: 'world\x1f世界',
            mod: 1700000000,
          ),
        ],
        cards: [
          (id: 2001, nid: 1001, ord: 0, type: 0, due: 0, ivl: 0),
          (id: 2002, nid: 1002, ord: -1, type: 0, due: 0, ivl: 0),
        ],
        mediaFiles: {
          'new_uncommitted.mp3': [9, 8, 7, 6],
        },
      );

      final db2 = AnkiDatabase.openFile(dbPath);
      final noteBefore = await NoteRepository(db2).getById(1001);
      final cardBefore = await CardRepository(db2).getById(2001);
      await expectLater(
        ApkgImporter(db: db2, mediaDirectory: fileMedia)
            .import(brokenUpdatePkg),
        throwsA(isA<ImportException>()),
      );
      final noteAfter = await NoteRepository(db2).getById(1001);
      final cardAfter = await CardRepository(db2).getById(2001);
      await db2.close();

      expect(noteAfter!.flds, noteBefore!.flds);
      expect(noteAfter.tags, noteBefore.tags);
      expect(cardAfter!.type, cardBefore!.type);
      expect(cardAfter.ivl, cardBefore.ivl);
      expect(cardAfter.reps, cardBefore.reps);
      final blobCount = await Directory('${fileMedia.path}/_blobs')
          .list(recursive: true, followLinks: false)
          .where((e) => e is File)
          .length;
      expect(blobCount, 2);
    });

    test(
        're-import remains compatible with cross-deck media isolation and updates deck media',
        () async {
      final tmp = await Directory.systemTemp.createTemp('memojourney-xmedia-');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final deckA1 = await _buildMultiNoteApkg(
        tmp,
        filename: 'a1.apkg',
        deckId: 100,
        deckName: 'DeckA',
        modelId: 100,
        notes: [
          (
            id: 100,
            guid: 'guid-a',
            tags: '',
            flds: '[sound:fragment.mp3]\x1fv1',
            mod: 10,
          ),
        ],
        cards: [(id: 100, nid: 100, ord: 0, type: 0, due: 0, ivl: 0)],
        mediaFiles: {
          'fragment.mp3': [1, 2, 3],
        },
      );
      final deckB = await _buildMultiNoteApkg(
        tmp,
        filename: 'b.apkg',
        deckId: 200,
        deckName: 'DeckB',
        modelId: 200,
        notes: [
          (
            id: 200,
            guid: 'guid-b',
            tags: '',
            flds: '[sound:fragment.mp3]\x1fB',
            mod: 10,
          ),
        ],
        cards: [(id: 200, nid: 200, ord: 0, type: 0, due: 0, ivl: 0)],
        mediaFiles: {
          'fragment.mp3': [4, 5, 6, 7],
        },
      );
      final deckA2 = await _buildMultiNoteApkg(
        tmp,
        filename: 'a2.apkg',
        deckId: 100,
        deckName: 'DeckA',
        modelId: 100,
        notes: [
          (
            id: 100,
            guid: 'guid-a',
            tags: 'v2',
            flds: '[sound:fragment.mp3]\x1fv2',
            mod: 20,
          ),
        ],
        cards: [(id: 100, nid: 100, ord: 0, type: 0, due: 0, ivl: 0)],
        mediaFiles: {
          'fragment.mp3': [9, 9, 9],
        },
      );

      final dbPath = '${tmp.path}/collection.db';
      final fileMedia = Directory('${tmp.path}/media');
      final db1 = AnkiDatabase.openFile(dbPath);
      await ApkgImporter(db: db1, mediaDirectory: fileMedia).import(deckA1);
      await ApkgImporter(db: db1, mediaDirectory: fileMedia).import(deckB);
      await db1.close();

      final session = await ReviewSession.open(
        dbPath: dbPath,
        mediaDirectory: fileMedia,
        deckId: 100,
      );
      await session.grade(Rating.good);
      await session.close();

      final db2 = AnkiDatabase.openFile(dbPath);
      final report =
          await ApkgImporter(db: db2, mediaDirectory: fileMedia).import(deckA2);
      expect(report.updatedNotes, 1);
      expect(report.importedCards, 0);
      final cardA = await CardRepository(db2).getById(100);
      final noteA = await NoteRepository(db2).getById(100);
      final mapA = await DeckMediaRepository(db2).mediaMapForDeck(100);
      final mapB = await DeckMediaRepository(db2).mediaMapForDeck(200);
      await db2.close();

      expect(cardA!.type, 2);
      expect(cardA.ivl, greaterThanOrEqualTo(1));
      expect(cardA.stability, isNotNull);
      expect(noteA!.flds, '[sound:fragment.mp3]\x1fv2');
      expect(
        await MediaStore(directory: fileMedia, mediaMap: mapA)
            .resolveFile('fragment.mp3')!
            .readAsBytes(),
        [9, 9, 9],
      );
      expect(
        await MediaStore(directory: fileMedia, mediaMap: mapB)
            .resolveFile('fragment.mp3')!
            .readAsBytes(),
        [4, 5, 6, 7],
      );
    });

    test('deleting a deck and re-importing its package succeeds cleanly',
        () async {
      final importer = ApkgImporter(db: db, mediaDirectory: mediaDir);
      final first = await importer.import('test/fixtures/mini.apkg');
      expect(first.importedNotes, 2);
      expect(first.importedCards, 2);

      await DeckRepository(db).delete(1700000000001, mediaDirectory: mediaDir);
      expect(await CardRepository(db).count(), 0);
      expect((await RevlogRepository(db).getAll()).length, 1);

      final reimported = await importer.import('test/fixtures/mini.apkg');
      expect(reimported.importedNotes, 2);
      expect(reimported.importedCards, 2);
      expect(await CardRepository(db).count(), 2);
      expect((await RevlogRepository(db).getAll()).length, 1);
    });
  });

  test('import into a file-backed store survives close/reopen', () async {
    final base =
        await Directory.systemTemp.createTemp('memojourney-filebacked-');
    addTearDown(() async {
      if (await base.exists()) await base.delete(recursive: true);
    });
    final dbPath = '${base.path}/collection.db';
    final fileMedia = Directory('${base.path}/media');
    await fileMedia.create(recursive: true);
    final fileDb = AnkiDatabase.openFile(dbPath);
    final report = await ApkgImporter(db: fileDb, mediaDirectory: fileMedia)
        .import('test/fixtures/mini.apkg');
    expect(report.importedNotes, 2);
    await fileDb.close();
    final reopened = AnkiDatabase.openFile(dbPath);
    addTearDown(() async => await reopened.close());
    expect((await CardRepository(reopened).getAll()).length, 2);
    expect((await NoteRepository(reopened).getAll()).length, 2);
    final mediaMap =
        await DeckMediaRepository(reopened).mediaMapForDeck(1700000000001);
    final store = MediaStore(directory: fileMedia, mediaMap: mediaMap);
    expect(store.exists('pic.png'), isTrue);
    expect(store.exists('sound.mp3'), isTrue);
  });

  test(
      'legacy schema v11 apkg with non-numeric sfld and string JSON ids imports cleanly',
      () async {
    final tmp = await Directory.systemTemp.createTemp('memojourney-sfld-');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final collectionPath = '${tmp.path}/collection.sqlite';
    final src = sqlite3.sqlite3.open(collectionPath);
    src.execute(
        'CREATE TABLE col (id INTEGER PRIMARY KEY, crt INTEGER, mod INTEGER, scm INTEGER, ver INTEGER, dty INTEGER, usn INTEGER, ls INTEGER, conf TEXT, models TEXT, decks TEXT, dconf TEXT, tags TEXT)');
    src.execute(
        'CREATE TABLE notes (id INTEGER PRIMARY KEY, guid TEXT, mid INTEGER, mod INTEGER, usn INTEGER, tags TEXT, flds TEXT, sfld INTEGER, csum INTEGER, flags INTEGER, data TEXT)');
    src.execute(
        'CREATE TABLE cards (id INTEGER PRIMARY KEY, nid INTEGER, did INTEGER, ord INTEGER, mod INTEGER, usn INTEGER, type INTEGER, queue INTEGER, due INTEGER, ivl INTEGER, factor INTEGER, reps INTEGER, lapses INTEGER, left INTEGER, odue INTEGER, odid INTEGER, flags INTEGER, data TEXT)');
    const modelId = 1495738291042;
    const deckId = 1495738291043;
    const secondDeckId = 1495738291044;
    final models = jsonEncode({
      '$modelId': {
        'id': '$modelId',
        'name': 'QuranModel',
        'css': '',
        'flds': [
          {'name': 'Surah'},
          {'name': 'Ayah'},
        ],
        'tmpls': [
          {
            'name': 'Card 1',
            'qfmt': '{{Surah}}',
            'afmt': '{{FrontSide}}<hr>{{Ayah}}',
          },
        ],
      },
    });
    final decks = jsonEncode({
      '1': {'id': 1, 'name': 'Default', 'conf': '1'},
      '$deckId': {'id': '$deckId', 'name': 'Quran Revision Aid', 'conf': '1'},
      '$secondDeckId': {
        'id': '$secondDeckId',
        'name': 'BadConfDeck',
        'conf': 'invalid-conf',
      },
    });
    final dconf = jsonEncode({
      '1': {
        'id': '1',
        'name': 'Default',
        'new': {
          'delays': ['1', '10'],
          'ints': ['2', 4, 7],
        },
        'lapse': {
          'delays': ['15'],
        },
      },
    });
    src.execute(
      'INSERT INTO col (id, crt, mod, scm, ver, dty, usn, ls, conf, models, decks, dconf, tags) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [1, 1495700000, 0, 0, 11, 0, 0, 0, '{}', models, decks, dconf, '{}'],
    );
    final noteRows = [
      (id: 1, guid: 'q-1', flds: '١\x1fAl-Fatihah', sfld: '١'),
      (id: 2, guid: 'q-2', flds: '٢\x1fAl-Baqarah', sfld: '٢'),
      (id: 3, guid: 'q-3', flds: 'text\x1fAl-Imran', sfld: 'non-numeric'),
    ];
    for (final n in noteRows) {
      src.execute(
        'INSERT INTO notes (id, guid, mid, mod, usn, tags, flds, sfld, csum, flags, data) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [n.id, n.guid, modelId, 100, 0, '', n.flds, n.sfld, 'not-an-int', 0, ''],
      );
      src.execute(
        'INSERT INTO cards (id, nid, did, ord, mod, usn, type, queue, due, ivl, factor, reps, lapses, left, odue, odid, flags, data) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [100 + n.id, n.id, deckId, 0, 0, 0, 0, 0, n.id, 0, 0, 0, 0, 0, 0, 0, 0, ''],
      );
    }
    src.close();

    final collectionBytes = await File(collectionPath).readAsBytes();
    final archive = Archive()
      ..addFile(ArchiveFile(
          'collection.anki2', collectionBytes.length, collectionBytes))
      ..addFile(ArchiveFile('media', 2, utf8.encode('{}')));
    final pkgPath = '${tmp.path}/quran_legacy.apkg';
    await File(pkgPath).writeAsBytes(ZipEncoder().encode(archive));

    final report =
        await ApkgImporter(db: db, mediaDirectory: mediaDir).import(pkgPath);
    expect(report.importedNotes, 3);
    expect(report.importedCards, 3);
    expect(report.failed, 0);

    final mainDeck = await DeckRepository(db).getById(deckId);
    expect(mainDeck, isNotNull);
    expect(mainDeck!.name, 'Quran Revision Aid');
    expect(mainDeck.configId, 1);

    final badConfDeck = await DeckRepository(db).getById(secondDeckId);
    expect(badConfDeck, isNotNull);
    expect(badConfDeck!.configId, isNull);

    final config = await DeckConfigRepository(db).getById(1);
    expect(config, isNotNull);
    expect(
      config!.learningSteps,
      const [Duration(minutes: 1), Duration(minutes: 10)],
    );
    expect(config.graduatingInterval, const Duration(days: 2));
    expect(config.lapseRelearningSteps, const [Duration(minutes: 15)]);

    final noteType = await NoteTypeRepository(db).getById(modelId * 1000);
    expect(noteType, isNotNull);
    expect(noteType!.name, 'QuranModel');
    expect(noteType.fieldNames, ['Surah', 'Ayah']);

    final notes = await NoteRepository(db).getAll();
    expect(notes, hasLength(3));
    expect(notes.map((n) => n.mid).toSet(), {modelId});
    final cards = await CardRepository(db).getAll();
    expect(cards, hasLength(3));
    expect(cards.map((c) => c.did).toSet(), {deckId});
  });

  test(
      'tolerant SQLite row type coercion handles string numbers and invalid values across tables',
      () async {
    final tmp = await Directory.systemTemp.createTemp('memojourney-coercion-');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final collectionPath = '${tmp.path}/collection.sqlite';
    final src = sqlite3.sqlite3.open(collectionPath);
    src.execute(
        'CREATE TABLE col (models TEXT, decks TEXT, dconf TEXT, crt TEXT)');
    src.execute(
        'CREATE TABLE notes (id TEXT, guid TEXT, mid TEXT, mod TEXT, usn TEXT, tags TEXT, flds TEXT)');
    src.execute(
        'CREATE TABLE cards (id TEXT, nid TEXT, did TEXT, ord TEXT, mod TEXT, usn TEXT, type TEXT, queue TEXT, due TEXT, ivl TEXT, factor TEXT, reps TEXT, lapses TEXT)');
    src.execute(
        'CREATE TABLE revlog (id TEXT, cid TEXT, usn TEXT, ease TEXT, ivl TEXT, lastIvl TEXT, factor TEXT, time TEXT, type TEXT)');
    src.execute('CREATE TABLE graves (oid TEXT, type TEXT, usn TEXT)');

    final models = jsonEncode({
      '500': {
        'id': 500,
        'name': 'CoerceModel',
        'css': '',
        'flds': [
          {'name': 'Front'},
          {'name': 'Back'},
        ],
        'tmpls': [
          {'name': 'Card 1', 'qfmt': '{{Front}}', 'afmt': '{{Back}}'},
        ],
      },
    });
    final decks = jsonEncode({
      '600': {'id': 600, 'name': 'CoerceDeck'},
    });
    src.execute(
      'INSERT INTO col (models, decks, dconf, crt) VALUES (?, ?, ?, ?)',
      [models, decks, null, '1700000000'],
    );
    src.execute(
      'INSERT INTO notes (id, guid, mid, mod, usn, tags, flds) VALUES (?, ?, ?, ?, ?, ?, ?)',
      ['10', 12345, '500', 'abc', '١', 'tag1', 999],
    );
    src.execute(
      'INSERT INTO cards (id, nid, did, ord, mod, usn, type, queue, due, ivl, factor, reps, lapses) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      ['20', '10', '600', '0', 'bad', 'bad', '2', '2', '12', '2.0', '2500', '١', 'abc'],
    );
    src.execute(
      'INSERT INTO revlog (id, cid, usn, ease, ivl, lastIvl, factor, time, type) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      ['1700000001000', '20', 'bad', '3', '2', '1', '2500', '4500', '1'],
    );
    src.execute(
      'INSERT INTO graves (oid, type, usn) VALUES (?, ?, ?)',
      ['77', '1', 'bad'],
    );
    src.close();

    final collectionBytes = await File(collectionPath).readAsBytes();
    final archive = Archive()
      ..addFile(ArchiveFile(
          'collection.anki2', collectionBytes.length, collectionBytes))
      ..addFile(ArchiveFile('media', 2, utf8.encode('{}')));
    final pkgPath = '${tmp.path}/coerce.apkg';
    await File(pkgPath).writeAsBytes(ZipEncoder().encode(archive));

    final report =
        await ApkgImporter(db: db, mediaDirectory: mediaDir).import(pkgPath);
    expect(report.importedNotes, 1);
    expect(report.importedCards, 1);
    expect(await db.meta('crt'), 1700000000);

    final note = await NoteRepository(db).getById(10);
    expect(note, isNotNull);
    expect(note!.guid, '12345');
    expect(note.mid, 500);
    expect(note.mod, 0);
    expect(note.usn, 0);
    expect(note.flds, '999');

    final card = await CardRepository(db).getById(20);
    expect(card, isNotNull);
    expect(card!.nid, 10);
    expect(card.did, 600);
    expect(card.ord, 0);
    expect(card.due, 12);
    expect(card.ivl, 2);
    expect(card.reps, 0);
    expect(card.lapses, 0);

    final revlogs = await RevlogRepository(db).getAll();
    expect(revlogs, hasLength(1));
    expect(revlogs.single.id, 1700000001000);
    expect(revlogs.single.cid, 20);
    expect(revlogs.single.usn, 0);
    expect(revlogs.single.ease, 3);

    final graves = await db.graves();
    expect(graves, hasLength(1));
    expect(graves.single.oid, 77);
    expect(graves.single.type, 1);
    expect(graves.single.usn, 0);

    // Negative string ord still fails validation cleanly with ImportException.
    final badOrdPath = '${tmp.path}/bad_ord_col.sqlite';
    final badSrc = sqlite3.sqlite3.open(badOrdPath);
    badSrc.execute(
        'CREATE TABLE col (models TEXT, decks TEXT, dconf TEXT, crt TEXT)');
    badSrc.execute(
        'CREATE TABLE notes (id TEXT, guid TEXT, mid TEXT, mod TEXT, usn TEXT, tags TEXT, flds TEXT)');
    badSrc.execute(
        'CREATE TABLE cards (id TEXT, nid TEXT, did TEXT, ord TEXT, mod TEXT, usn TEXT, type TEXT, queue TEXT, due TEXT, ivl TEXT, factor TEXT, reps TEXT, lapses TEXT)');
    badSrc.execute(
      'INSERT INTO col (models, decks, dconf, crt) VALUES (?, ?, ?, ?)',
      [models, decks, null, '1700000000'],
    );
    badSrc.execute(
      'INSERT INTO notes (id, guid, mid, mod, usn, tags, flds) VALUES (?, ?, ?, ?, ?, ?, ?)',
      ['11', 'guid-bad-ord', '500', '0', '0', '', 'f\x1fb'],
    );
    badSrc.execute(
      'INSERT INTO cards (id, nid, did, ord, mod, usn, type, queue, due, ivl, factor, reps, lapses) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      ['21', '11', '600', '-1', '0', '0', '0', '0', '0', '0', '0', '0', '0'],
    );
    badSrc.close();
    final badBytes = await File(badOrdPath).readAsBytes();
    final badArchive = Archive()
      ..addFile(ArchiveFile('collection.anki2', badBytes.length, badBytes))
      ..addFile(ArchiveFile('media', 2, utf8.encode('{}')));
    final badPkgPath = '${tmp.path}/bad_ord.apkg';
    await File(badPkgPath).writeAsBytes(ZipEncoder().encode(badArchive));
    await expectLater(
      ApkgImporter(db: db, mediaDirectory: mediaDir).import(badPkgPath),
      throwsA(isA<ImportException>().having(
          (e) => e.message, 'message', contains('negative template index'))),
    );
  });
}
