// Top-5 AnkiWeb shared-deck acceptance (Task 10).
//
// Fixture policy: the five .apkg files in test/fixtures/top5/ are
// downloaded from AnkiWeb by the Task 10 implementer (ruling R6).
// They are LOCAL-ONLY fixtures: .apkg files are binaries and the
// largest is ~195MB, so they are never part of a snapshot push.
// Tests in this file SKIP (via package:test's declarative `skip:`,
// decided from file existence at load time) when their fixture is
// absent, so the pushed tree's suite stays green without them.
//
// Environment note for the Essential run (final-review fix): the
// importer stages media on disk before moving it in, so a machine
// with a small /tmp (the sandbox's 512MB tmpfs failed Essential
// staging with "No space left on device") must redirect TMPDIR
// to workspace scratch before running this file, e.g.
// TMPDIR=~/workspace/.tmp flutter test test/acceptance/top5_test.dart
//
// Adaptations from the brief's sketches (real interfaces win):
// - The importer is instance-based:
//   ApkgImporter(db:, mediaDirectory:).import(path), not a static
//   ApkgImporter.import(path) call.
// - CardRenderer takes (card, {required note, required noteType}),
//   not a single card argument; rendering is load() / loadError,
//   so template-interaction checks read the rendered HTML string.
// - ImportReport carries the Task 3 fields (importedNotes,
//   importedCards, missingMedia, skipped, mediaAudio, mediaImages,
//   subdeckCount, failed); there is no separate missing-audio
//   field, so JLPT missing tolerance is asserted on the import
//   succeeding and cards rendering cleanly despite EMPTY
//   SentAudio fields (probed from the package: manifest complete,
//   missingMedia 0, all VocabAudio fields carry [sound:] tags).
//   The brief sketch's missingMedia > 0 assertion is factually
//   wrong for this deck version and is not asserted.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/models.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/features/review/review_page.dart';
import 'package:memojourney/import/apkg_importer.dart';
import 'package:memojourney/media/media_store.dart';
import 'package:memojourney/render/card_renderer.dart';
import 'package:memojourney/scheduling/fsrs6.dart';

const _fixtures = 'test/fixtures/top5';

/// One imported deck: its store, media directory, and report.
/// Cleanup is via the addTearDown registered in [_import].
class _ImportedDeck {
  _ImportedDeck(this.db, this.mediaDir, this.report);

  final AnkiDatabase db;
  final Directory mediaDir;
  final ImportReport report;
}

Future<_ImportedDeck> _import(String filename) async {
  final path = '$_fixtures/$filename';
  final db = AnkiDatabase(InMemoryDatabaseBackend());
  final mediaDir =
      await Directory.systemTemp.createTemp('memojourney-top5-');
  addTearDown(() async {
    await db.close();
    if (await mediaDir.exists()) {
      await mediaDir.delete(recursive: true);
    }
  });
  final report = await ApkgImporter(db: db, mediaDirectory: mediaDir)
      .import(path);
  return _ImportedDeck(db, mediaDir, report);
}

/// First card of the deck with its note and template resolved
/// (Task 3 convention: NoteType row id = note.mid * 1000 + ord).
Future<({Card card, Note note, NoteType noteType})> _firstCard(
    AnkiDatabase db) async {
  final cards = await CardRepository(db).getAll();
  expect(cards, isNotEmpty);
  cards.sort((a, b) => (a.id ?? 0).compareTo(b.id ?? 0));
  final card = cards.first;
  final note = await NoteRepository(db).getById(card.nid);
  expect(note, isNotNull);
  final noteType =
      await NoteTypeRepository(db).getById(note!.mid * 1000 + card.ord);
  expect(noteType, isNotNull);
  return (card: card, note: note, noteType: noteType!);
}

/// Renders question + answer sides; both must build cleanly.
Future<void> _assertRenders(AnkiDatabase db, Card card, Note note,
    NoteType noteType, Directory mediaDir) async {
  final mediaMap = await DeckMediaRepository(db).mediaMapForDeck(card.did);
  final renderer = CardRenderer(card,
      note: note,
      noteType: noteType,
      mediaStore: MediaStore(directory: mediaDir, mediaMap: mediaMap));
  final question = renderer.load();
  expect(renderer.loadError, isNull);
  expect(question, isNotEmpty);
  final answer = renderer.load(showAnswer: true);
  expect(renderer.loadError, isNull);
  expect(answer, isNotEmpty);
}

/// Skip reason when a local-only fixture is absent, null otherwise.
/// Decided at test-declaration time (package:test's `skip:`), because
/// markTestSkipped() inside a body does NOT stop the test — the body
/// would keep running into the import and fail. Skipping must be
/// declared, not called mid-test.
String? _skipIfMissing(String filename) =>
    File('$_fixtures/$filename').existsSync()
        ? null
        : 'fixture $filename not present (local-only download)';

void main() {
  test('gre imports with published counts', () async {
    final deck = await _import('gre.apkg');
    expect(deck.report.importedNotes, 7512);
    expect(deck.report.mediaAudio, 7512);
    expect(deck.report.failed, 0);
    final first = await _firstCard(deck.db);
    await _assertRenders(
        deck.db, first.card, first.note, first.noteType, deck.mediaDir);
  }, skip: _skipIfMissing('gre.apkg'), timeout: const Timeout(Duration(minutes: 10)));

  test('gre review smoke: grading persists a revlog', () async {
    final deck = await _import('gre.apkg');
    final first = await _firstCard(deck.db);
    final decks = await DeckRepository(deck.db).getAll();
    final mediaMap =
        await DeckMediaRepository(deck.db).mediaMapForDeck(first.card.did);
    final session = ReviewSession(
      db: deck.db,
      deck: decks.first,
      entries: [
        ReviewEntry(
            card: first.card, note: first.note, noteType: first.noteType)
      ],
      mediaStore: MediaStore(directory: deck.mediaDir, mediaMap: mediaMap),
    );
    addTearDown(() async {
      await session.close();
    });
    await session.grade(Rating.good);
    expect(session.reviewedCount, 1);
    final logs =
        await RevlogRepository(deck.db).getByCard(first.card.id ?? -1);
    expect(logs, hasLength(1));
    expect(logs.single.ease, Rating.good.value);
  }, skip: _skipIfMissing('gre.apkg'), timeout: const Timeout(Duration(minutes: 10)));

  test('essential imports with published counts', () async {
    final deck = await _import('essential.apkg');
    expect(deck.report.importedNotes, 3599);
    expect(deck.report.mediaAudio, 10765);
    expect(deck.report.mediaImages, 3589);
    expect(deck.report.failed, 0);
    final first = await _firstCard(deck.db);
    await _assertRenders(
        deck.db, first.card, first.note, first.noteType, deck.mediaDir);
  }, skip: _skipIfMissing('essential.apkg'), timeout: const Timeout(Duration(minutes: 15)));

  test('jlpt imports with published counts, subdecks, missing tolerated',
      () async {
    final deck = await _import('jlpt.apkg');
    expect(deck.report.importedNotes, 10641);
    expect(deck.report.subdeckCount, greaterThan(1));
    expect(deck.report.failed, 0);
    // The AnkiWeb JLPT build intentionally lacks example audio —
    // but NOT as dangling references: probing the package shows
    // its manifest is complete (missingMedia == 0) and every
    // SentAudio1-4 field is EMPTY, while all 10641 VocabAudio
    // fields carry [sound:] tags. So "missing tolerated" here
    // means: the import succeeds and cards render cleanly even
    // though the example-audio fields are empty. The brief
    // sketch's missingMedia > 0 assertion is factually wrong
    // for this deck version and is NOT asserted.
    expect(deck.report.missingMedia, 0);
    final noteTypes = await NoteTypeRepository(deck.db).getAll();
    final notes = await NoteRepository(deck.db).getAll();
    expect(notes, hasLength(10641));
    // SentAudio field indices per model (one row per template
    // shares the model's fieldNames, so take the first row per mid).
    final audioIndicesByModel = <int, List<int>>{};
    for (final noteType in noteTypes) {
      final mid = (noteType.id ?? 0) ~/ 1000;
      if (audioIndicesByModel.containsKey(mid)) continue;
      final indices = <int>[];
      for (var i = 0; i < noteType.fieldNames.length; i++) {
        if (noteType.fieldNames[i].startsWith('SentAudio')) {
          indices.add(i);
        }
      }
      if (indices.isNotEmpty) audioIndicesByModel[mid] = indices;
    }
    expect(audioIndicesByModel, isNotEmpty);
    var nonemptyExampleAudio = 0;
    for (final note in notes) {
      final indices = audioIndicesByModel[note.mid];
      if (indices == null) continue;
      final fields = note.fields;
      for (final i in indices) {
        if (i < fields.length && fields[i].trim().isNotEmpty) {
          nonemptyExampleAudio++;
        }
      }
    }
    expect(nonemptyExampleAudio, 0);
    // Render tolerance: a sample of cards renders cleanly despite
    // the empty example-audio fields.
    final cards = await CardRepository(deck.db).getAll();
    cards.sort((a, b) => (a.id ?? 0).compareTo(b.id ?? 0));
    for (final card in cards.take(20)) {
      final note = await NoteRepository(deck.db).getById(card.nid);
      expect(note, isNotNull);
      final noteType = await NoteTypeRepository(deck.db)
          .getById(note!.mid * 1000 + card.ord);
      expect(noteType, isNotNull);
      await _assertRenders(
          deck.db, card, note, noteType!, deck.mediaDir);
    }
  }, skip: _skipIfMissing('jlpt.apkg'), timeout: const Timeout(Duration(minutes: 15)));

  test('kaoyan imports with published counts', () async {
    final deck = await _import('kaoyan.apkg');
    expect(deck.report.importedNotes, 5494);
    expect(deck.report.mediaAudio, 5491);
    expect(deck.report.failed, 0);
    final first = await _firstCard(deck.db);
    await _assertRenders(
        deck.db, first.card, first.note, first.noteType, deck.mediaDir);
  }, skip: _skipIfMissing('kaoyan.apkg'), timeout: const Timeout(Duration(minutes: 10)));

  test('french custom template interactions render', () async {
    final deck = await _import('french.apkg');
    // The design doc's three French interactions, in their concrete
    // verified forms (probed from the deck itself):
    // - Wiktionary jump + show-examples buttons live on the ANSWER
    //   side of the "5000 French Words" templates (ShowWikt /
    //   ShowExs handlers), not the question side.
    // - Color styling ships in the template CSS (e.g. cm b color
    //   rules), carried into the rendered page's <style> block.
    // - Conjugation tables render as <table> in French Verbs cards.
    final cards = await CardRepository(deck.db).getAll();
    expect(cards, isNotEmpty);
    String? answer;
    String? answerTemplateCss;
    for (final card in cards) {
      final note = await NoteRepository(deck.db).getById(card.nid);
      if (note == null) continue;
      final noteType = await NoteTypeRepository(deck.db)
          .getById(note.mid * 1000 + card.ord);
      if (noteType == null) continue;
      if (!noteType.name.startsWith('5000 French Words')) continue;
      if (!noteType.afmt.contains('ShowWikt') ||
          !noteType.afmt.contains('ShowExs')) {
        continue;
      }
      final mediaMap =
          await DeckMediaRepository(deck.db).mediaMapForDeck(card.did);
      final renderer = CardRenderer(card,
          note: note,
          noteType: noteType,
          mediaStore: MediaStore(directory: deck.mediaDir, mediaMap: mediaMap));
      answer = renderer.load(showAnswer: true);
      answerTemplateCss = noteType.css;
      expect(renderer.loadError, isNull);
      break;
    }
    expect(answer, isNotNull);
    expect(answer!.contains('ShowWikt'), isTrue);
    expect(answer.contains('>wikt<'), isTrue);
    expect(answer.contains('ShowExs'), isTrue);
    expect(answer.contains('show exs'), isTrue);
    // Template-specific color check (final-review fix): the color
    // must come from the template's OWN css (the `cm b` rule),
    // not from the harmonization block — a bare contains('color')
    // would pass on harmonization output alone. The renderer
    // embeds noteType.css verbatim, so the rule text itself must
    // appear in the rendered page.
    final cmColor = RegExp(r'cm b\{\s*color:\s*([^;}]+)')
        .firstMatch(answerTemplateCss ?? '')
        ?.group(1)
        ?.trim();
    expect(cmColor, isNotNull,
        reason: 'French template css must carry a cm b color rule');
    expect(answer.contains('cm b'), isTrue);
    expect(answer.contains(cmColor!), isTrue);

    String? verbAnswer;
    for (final card in cards) {
      final note = await NoteRepository(deck.db).getById(card.nid);
      if (note == null) continue;
      final noteType = await NoteTypeRepository(deck.db)
          .getById(note.mid * 1000 + card.ord);
      if (noteType == null || noteType.name != 'French Verbs') continue;
      final mediaMap =
          await DeckMediaRepository(deck.db).mediaMapForDeck(card.did);
      final renderer = CardRenderer(card,
          note: note,
          noteType: noteType,
          mediaStore: MediaStore(directory: deck.mediaDir, mediaMap: mediaMap));
      verbAnswer = renderer.load(showAnswer: true);
      expect(renderer.loadError, isNull);
      break;
    }
    expect(verbAnswer, isNotNull);
    expect(verbAnswer!.contains('<table>'), isTrue);
  }, skip: _skipIfMissing('french.apkg'), timeout: const Timeout(Duration(minutes: 15)));
}
