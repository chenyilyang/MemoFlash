// ignore_for_file: avoid_print, deprecated_member_use

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/features/review/review_page.dart';
import 'package:memojourney/import/apkg_importer.dart';
import 'package:memojourney/render/card_renderer.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _SimImportApp());
}

class _SimImportApp extends StatefulWidget {
  const _SimImportApp();

  @override
  State<_SimImportApp> createState() => _SimImportAppState();
}

class _SimImportAppState extends State<_SimImportApp> {
  String _status = 'Initializing iOS Simulator import test...';
  final List<String> _logs = <String>[];

  static const List<(String file, String label)> _decks = [
    ('gre.apkg', '极品GRE红宝书'),
    ('essential.apkg', '4000 Essential English Words'),
    ('jlpt.apkg', 'JLPT N1〜N5 一万词'),
    ('french.apkg', '5000 most frequently used French words'),
    ('kaoyan.apkg', '考研词汇'),
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_runTests());
  }

  void _log(String line) {
    print(line);
    if (!mounted) return;
    setState(() {
      _logs.add(line);
      _status = line;
    });
  }

  Future<void> _writeReport(
    File reportFile, {
    required bool completed,
    required List<Map<String, dynamic>> results,
    Map<String, dynamic>? finalStoreSummary,
    Map<String, dynamic>? crossDeckVerification,
  }) async {
    final payload = <String, dynamic>{
      'completed': completed,
      'updatedAt': DateTime.now().toIso8601String(),
      'results': results,
      'finalStoreSummary': ?finalStoreSummary,
      'crossDeckVerification': ?crossDeckVerification,
    };
    await reportFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(payload),
    );
  }

  Future<(int statusCode, List<int> bytes)> _httpGet(Uri uri) async {
    final client = HttpClient();
    try {
      final req = await client.getUrl(uri);
      final res = await req.close();
      final bytes =
          await res.fold<List<int>>([], (prev, chunk) => prev..addAll(chunk));
      return (res.statusCode, bytes);
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _verifyAudioInSession({
    required String label,
    required String dbPath,
    required Directory mediaDir,
    required int deckId,
    required String filename,
    required int expectedLen,
    required String expectedSha16,
    bool testAudioPlay = false,
  }) async {
    final session = await ReviewSession.open(
      dbPath: dbPath,
      mediaDirectory: mediaDir,
      deckId: deckId,
    );
    try {
      final matchingEntries = session.entries
          .where((e) => e.note.flds.contains('[sound:$filename]'))
          .toList();
      var renderedHasButton = false;
      if (matchingEntries.isNotEmpty) {
        final entry = matchingEntries.first;
        final renderer = CardRenderer(
          entry.card,
          note: entry.note,
          noteType: entry.noteType,
          mediaStore: session.mediaStore,
          mediaBaseUri: session.mediaBaseUri,
        );
        final html = '${renderer.load()}\n${renderer.load(showAnswer: true)}';
        renderedHasButton = html.contains('data-sound="$filename"');
      }

      final uri = session.mediaStore.resolve(filename);
      if (uri == null) {
        throw StateError('$label: $filename resolved to null');
      }
      final fileBytes = await File.fromUri(uri).readAsBytes();
      final fileSha16 =
          sha256.convert(fileBytes).toString().substring(0, 16);

      final httpUri = session.mediaBaseUri?.resolve('/${Uri.encodeComponent(filename)}');
      if (httpUri == null) {
        throw StateError('$label: mediaBaseUri is null');
      }
      final (statusCode, httpBytes) = await _httpGet(httpUri);
      final httpSha16 =
          sha256.convert(httpBytes).toString().substring(0, 16);

      bool? playedOk;
      if (testAudioPlay) {
        playedOk = await session.audioService.playFile(filename);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await session.audioService.stop();
      }

      final passed = fileBytes.length == expectedLen &&
          fileSha16 == expectedSha16 &&
          statusCode == HttpStatus.ok &&
          httpBytes.length == expectedLen &&
          httpSha16 == expectedSha16 &&
          (matchingEntries.isEmpty || renderedHasButton) &&
          (playedOk ?? true);

      return <String, dynamic>{
        'deck': label,
        'deckId': deckId,
        'filename': filename,
        'matchingCardCount': matchingEntries.length,
        'renderedHasButton': renderedHasButton,
        'resolvedPath': uri.path,
        'fileLen': fileBytes.length,
        'fileSha16': fileSha16,
        'httpStatus': statusCode,
        'httpLen': httpBytes.length,
        'httpSha16': httpSha16,
        'audioPlayed': ?playedOk,
        'passed': passed,
      };
    } finally {
      await session.close();
    }
  }

  Future<void> _runTests() async {
    final docs = await getApplicationDocumentsDirectory();
    final fixturesDir = Directory('${docs.path}/import_fixtures');
    final base = Directory('${docs.path}/memojourney');
    final mediaDir = Directory('${base.path}/media');
    final dbPath = '${base.path}/collection.db';
    final reportFile = File('${docs.path}/import_test_report.json');

    if (await base.exists()) {
      await base.delete(recursive: true);
    }
    await base.create(recursive: true);
    await mediaDir.create(recursive: true);

    final results = <Map<String, dynamic>>[];
    await _writeReport(reportFile, completed: false, results: results);

    // Phase 1: Cumulative sequential import into the real app store.
    for (final (filename, label) in _decks) {
      final packagePath = '${fixturesDir.path}/$filename';
      _log('[SIM_IMPORT] START $filename ($label)');

      final db = AnkiDatabase.openFile(dbPath);
      final stopwatch = Stopwatch();
      Map<String, dynamic> entry;
      try {
        final decksBefore = await DeckRepository(db).getAll();
        final beforeIds = decksBefore.map((d) => d.id).whereType<int>().toSet();
        final notesBefore = (await NoteRepository(db).getAll()).length;
        final cardsBefore = (await CardRepository(db).getAll()).length;

        stopwatch.start();
        try {
          final report = await ApkgImporter(db: db, mediaDirectory: mediaDir)
              .import(packagePath);
          stopwatch.stop();

          final decksAfter = await DeckRepository(db).getAll();
          final addedDecks = decksAfter
              .where((d) => d.id != null && !beforeIds.contains(d.id))
              .toList();
          final notesAfter = (await NoteRepository(db).getAll()).length;
          final cardsAfter = (await CardRepository(db).getAll()).length;

          entry = <String, dynamic>{
            'file': filename,
            'label': label,
            'success': true,
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'addedDeckCount': addedDecks.length,
            'addedDeckNames':
                addedDecks.take(10).map((d) => d.name).toList(),
            'totalDecksInDbAfter': decksAfter.length,
            'subdeckCount': report.subdeckCount,
            'importedNotes': report.importedNotes,
            'importedCards': report.importedCards,
            'skipped': report.skipped,
            'mediaAudio': report.mediaAudio,
            'mediaImages': report.mediaImages,
            'missingMedia': report.missingMedia,
            'failed': report.failed,
            'notesDelta': notesAfter - notesBefore,
            'cardsDelta': cardsAfter - cardsBefore,
            'error': null,
          };
          _log(
            '[SIM_IMPORT] PASS $filename '
            'time=${stopwatch.elapsedMilliseconds}ms '
            'addedDecks=${addedDecks.length} '
            'notes=${report.importedNotes} '
            'cards=${report.importedCards} '
            'audio=${report.mediaAudio} '
            'images=${report.mediaImages} '
            'missing=${report.missingMedia}',
          );
        } on ImportException catch (e) {
          stopwatch.stop();
          final decksAfter = await DeckRepository(db).getAll();
          final notesAfter = (await NoteRepository(db).getAll()).length;
          final cardsAfter = (await CardRepository(db).getAll()).length;
          entry = <String, dynamic>{
            'file': filename,
            'label': label,
            'success': false,
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'totalDecksInDbAfter': decksAfter.length,
            'notesAfter': notesAfter,
            'cardsAfter': cardsAfter,
            'rollbackVerified':
                notesAfter == notesBefore && cardsAfter == cardsBefore,
            'error': e.toString(),
          };
          _log(
            '[SIM_IMPORT] FAIL $filename '
            'time=${stopwatch.elapsedMilliseconds}ms '
            'rollback=${entry['rollbackVerified']} '
            'error=${e.toString()}',
          );
        } catch (e, st) {
          stopwatch.stop();
          final decksAfter = await DeckRepository(db).getAll();
          final notesAfter = (await NoteRepository(db).getAll()).length;
          final cardsAfter = (await CardRepository(db).getAll()).length;
          entry = <String, dynamic>{
            'file': filename,
            'label': label,
            'success': false,
            'elapsedMs': stopwatch.elapsedMilliseconds,
            'totalDecksInDbAfter': decksAfter.length,
            'notesAfter': notesAfter,
            'cardsAfter': cardsAfter,
            'rollbackVerified':
                notesAfter == notesBefore && cardsAfter == cardsBefore,
            'error': '$e\n$st',
          };
          _log(
            '[SIM_IMPORT] ERROR $filename '
            'time=${stopwatch.elapsedMilliseconds}ms '
            'error=$e',
          );
        }
      } finally {
        await db.close();
      }

      results.add(entry);
      await _writeReport(reportFile, completed: false, results: results);
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }

    // Phase 2: Isolated standalone import verification for decks that failed Phase 1.
    for (final entry in results) {
      if (entry['success'] == true) continue;
      final filename = entry['file'] as String;
      final stem = filename.replaceAll('.apkg', '');
      final packagePath = '${fixturesDir.path}/$filename';
      final isoBase = Directory('${docs.path}/isolated_test_$stem');
      final isoMedia = Directory('${isoBase.path}/media');
      final isoDbPath = '${isoBase.path}/collection.db';

      _log('[SIM_IMPORT_ISOLATED] START $filename');
      if (await isoBase.exists()) {
        await isoBase.delete(recursive: true);
      }
      await isoBase.create(recursive: true);
      await isoMedia.create(recursive: true);

      final isoDb = AnkiDatabase.openFile(isoDbPath);
      final sw = Stopwatch()..start();
      Map<String, dynamic> isoResult;
      try {
        final report = await ApkgImporter(db: isoDb, mediaDirectory: isoMedia)
            .import(packagePath);
        sw.stop();
        final allDecks = await DeckRepository(isoDb).getAll();
        final nonDefaultDecks =
            allDecks.where((d) => d.name != 'Default').toList();
        isoResult = <String, dynamic>{
          'success': true,
          'elapsedMs': sw.elapsedMilliseconds,
          'totalDecks': allDecks.length,
          'nonDefaultDecks': nonDefaultDecks.length,
          'nonDefaultDeckNames':
              nonDefaultDecks.take(10).map((d) => d.name).toList(),
          'subdeckCount': report.subdeckCount,
          'importedNotes': report.importedNotes,
          'importedCards': report.importedCards,
          'skipped': report.skipped,
          'mediaAudio': report.mediaAudio,
          'mediaImages': report.mediaImages,
          'missingMedia': report.missingMedia,
          'failed': report.failed,
          'error': null,
        };
        _log(
          '[SIM_IMPORT_ISOLATED] PASS $filename '
          'time=${sw.elapsedMilliseconds}ms '
          'decks=${allDecks.length} '
          'nonDefaultDecks=${nonDefaultDecks.length} '
          'notes=${report.importedNotes} '
          'cards=${report.importedCards} '
          'audio=${report.mediaAudio} '
          'images=${report.mediaImages} '
          'missing=${report.missingMedia}',
        );
      } catch (e) {
        sw.stop();
        isoResult = <String, dynamic>{
          'success': false,
          'elapsedMs': sw.elapsedMilliseconds,
          'error': e.toString(),
        };
        _log('[SIM_IMPORT_ISOLATED] FAIL $filename error=$e');
      } finally {
        await isoDb.close();
        if (await isoBase.exists()) {
          await isoBase.delete(recursive: true);
        }
      }

      entry['isolatedResult'] = isoResult;
      await _writeReport(reportFile, completed: false, results: results);
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }

    // Final real store summary.
    final finalDb = AnkiDatabase.openFile(dbPath);
    Map<String, dynamic> finalStoreSummary;
    try {
      final decks = await DeckRepository(finalDb).getAll();
      final notes = await NoteRepository(finalDb).getAll();
      final cards = await CardRepository(finalDb).getAll();
      final mediaFiles = await mediaDir
          .list(recursive: true, followLinks: false)
          .where((e) => e is File)
          .length;
      finalStoreSummary = <String, dynamic>{
        'deckCount': decks.length,
        'deckNames': decks.take(20).map((d) => d.name).toList(),
        'noteCount': notes.length,
        'cardCount': cards.length,
        'mediaFileCount': mediaFiles,
      };
    } finally {
      await finalDb.close();
    }

    // Phase 3: Cross-deck collision & playback verification.
    _log('[SIM_VERIFY] START cross-deck media verification');
    final checks = <Map<String, dynamic>>[];
    var verifyPassed = true;
    try {
      final specs = <({
        String label,
        int deckId,
        String file,
        int len,
        String sha16,
        bool play,
      })>[
        (
          label: 'gre',
          deckId: 1448927191118,
          file: 'fragment.mp3',
          len: 2010,
          sha16: '0f70bb2503bf75d7',
          play: true,
        ),
        (
          label: 'essential',
          deckId: 1434549471428,
          file: 'fragment.mp3',
          len: 5720,
          sha16: '4499e1357dab125c',
          play: true,
        ),
        (
          label: 'kaoyan',
          deckId: 1507861477119,
          file: 'fragment.mp3',
          len: 1945,
          sha16: '3bb39db3f88984d9',
          play: false,
        ),
        (
          label: 'gre',
          deckId: 1448927191118,
          file: 'jog.mp3',
          len: 2118,
          sha16: '7a3d4f58a531bece',
          play: false,
        ),
        (
          label: 'essential',
          deckId: 1434549471428,
          file: 'jog.mp3',
          len: 5336,
          sha16: '429810ccae7735e0',
          play: false,
        ),
        (
          label: 'kaoyan',
          deckId: 1507861477119,
          file: 'jog.mp3',
          len: 2053,
          sha16: '4a1bfe73c85b74f9',
          play: false,
        ),
      ];
      for (final s in specs) {
        final check = await _verifyAudioInSession(
          label: s.label,
          dbPath: dbPath,
          mediaDir: mediaDir,
          deckId: s.deckId,
          filename: s.file,
          expectedLen: s.len,
          expectedSha16: s.sha16,
          testAudioPlay: s.play,
        );
        checks.add(check);
        if (check['passed'] != true) verifyPassed = false;
        _log(
          '[SIM_VERIFY] ${s.label}/${s.file} '
          'passed=${check['passed']} '
          'len=${check['fileLen']} sha16=${check['fileSha16']} '
          'play=${check['audioPlayed']}',
        );
      }

      // Check essential image and jlpt font over LocalMediaServer.
      final essSession = await ReviewSession.open(
        dbPath: dbPath,
        mediaDirectory: mediaDir,
        deckId: 1434549471428,
      );
      try {
        final (imgStatus, imgBytes) =
            await _httpGet(essSession.mediaBaseUri!.resolve('/angry.jpg'));
        final imgOk = imgStatus == HttpStatus.ok && imgBytes.isNotEmpty;
        checks.add({
          'deck': 'essential',
          'filename': 'angry.jpg',
          'httpStatus': imgStatus,
          'httpLen': imgBytes.length,
          'passed': imgOk,
        });
        if (!imgOk) verifyPassed = false;
      } finally {
        await essSession.close();
      }

      final jlptSession = await ReviewSession.open(
        dbPath: dbPath,
        mediaDirectory: mediaDir,
        deckId: 1756820802991,
      );
      try {
        final (fontStatus, fontBytes) = await _httpGet(
          jlptSession.mediaBaseUri!.resolve('/_SourceHanSerifCN-Medium.otf'),
        );
        final fontOk = fontStatus == HttpStatus.ok && fontBytes.isNotEmpty;
        checks.add({
          'deck': 'jlpt',
          'filename': '_SourceHanSerifCN-Medium.otf',
          'httpStatus': fontStatus,
          'httpLen': fontBytes.length,
          'passed': fontOk,
        });
        if (!fontOk) verifyPassed = false;
      } finally {
        await jlptSession.close();
      }
    } catch (e, st) {
      verifyPassed = false;
      checks.add({'error': '$e\n$st', 'passed': false});
      _log('[SIM_VERIFY] ERROR $e');
    }

    final crossDeckVerification = <String, dynamic>{
      'allPassed': verifyPassed,
      'checks': checks,
    };

    await _writeReport(
      reportFile,
      completed: true,
      results: results,
      finalStoreSummary: finalStoreSummary,
      crossDeckVerification: crossDeckVerification,
    );
    _log('[SIM_IMPORT] ALL_DONE verifyPassed=$verifyPassed');
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('MemoJourney Sim Import Test')),
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _status,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: ListView.builder(
                  itemCount: _logs.length,
                  itemBuilder: (_, i) => Text(
                    _logs[i],
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
