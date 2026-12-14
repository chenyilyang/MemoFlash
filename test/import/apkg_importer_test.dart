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
    expect(second.importedNotes, 2);
    expect(second.importedCards, 2);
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
    final second = await importer.import('test/fixtures/mini.apkg');
    expect(second.importedNotes, 2);
    expect(second.importedCards, 2);
    expect((await CardRepository(db).getAll()).length, 2);
    expect((await NoteRepository(db).getAll()).length, 2);
    final scopes = await db.backend.query('deck_media_scopes');
    expect(scopes, hasLength(1));
    final currentScopeId = scopes.single['scope_id'];
    final mediaRows = await db.backend.query('media_files');
    expect(mediaRows.every((r) => r['scope_id'] == currentScopeId), isTrue);
    expect(await DeckMediaRepository(db).pruneUnreferencedBlobs(mediaDir), 0);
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
}
