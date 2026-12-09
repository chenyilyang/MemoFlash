import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/import/apkg_importer.dart';
import 'package:memojourney/media/media_store.dart';
import 'package:memojourney/render/card_renderer.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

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
    expect(await File('${mediaDir.path}/pic.png').exists(), isTrue);
    expect(await File('${mediaDir.path}/sound.mp3').exists(), isTrue);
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

  test('media collision with different bytes fails clearly', () async {
    // mini.apkg manifest maps index 0 -> pic.png; pre-seed the
    // media directory with a same-named file of different bytes.
    await File('${mediaDir.path}/pic.png').writeAsBytes([0, 1, 2, 3]);
    await expectLater(
      ApkgImporter(db: db, mediaDirectory: mediaDir)
          .import('test/fixtures/mini.apkg'),
      throwsA(isA<ImportException>().having(
          (e) => e.message, 'message', contains('different'))),
    );
    expect(await CardRepository(db).count(), 0);
    // Pre-existing file untouched, and no other file landed.
    expect(await File('${mediaDir.path}/pic.png').readAsBytes(),
        [0, 1, 2, 3]);
    expect(await mediaDir.list().toList(), hasLength(1));
  });

  test('media collision with identical bytes is a no-op success', () async {
    final bytes = await File('test/fixtures/mini.apkg').readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);
    final pic = archive.files.firstWhere((f) => f.name == '0');
    final picBytes = pic.content as List<int>;
    await File('${mediaDir.path}/pic.png').writeAsBytes(picBytes);
    final report = await ApkgImporter(db: db, mediaDirectory: mediaDir)
        .import('test/fixtures/mini.apkg');
    expect(report.importedNotes, 2);
    expect(report.importedCards, 2);
    expect(report.mediaImages, 1);
    expect(report.mediaAudio, 1);
    expect(await File('${mediaDir.path}/pic.png').readAsBytes(), picBytes);
    expect(await File('${mediaDir.path}/sound.mp3').exists(), isTrue);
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

  test('re-import upserts without duplicating rows', () async {
    final importer = ApkgImporter(db: db, mediaDirectory: mediaDir);
    final first = await importer.import('test/fixtures/mini.apkg');
    expect(first.importedNotes, 2);
    expect(first.importedCards, 2);
    final second = await importer.import('test/fixtures/mini.apkg');
    expect(second.importedNotes, 2);
    expect(second.importedCards, 2);
    expect((await CardRepository(db).getAll()).length, 2);
    expect((await NoteRepository(db).getAll()).length, 2);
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
    expect(await File('${fileMedia.path}/pic.png').exists(), isTrue);
  });
}
