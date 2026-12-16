// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/import/apkg_importer.dart';
import 'package:path_provider/path_provider.dart';

const deckFile = String.fromEnvironment('DECK_FILE', defaultValue: 'deck.apkg');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _App());
}

class _App extends StatefulWidget {
  const _App();
  @override
  State<_App> createState() => _AppState();
}

class _AppState extends State<_App> {
  String _status = 'running';
  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    final docs = await getApplicationDocumentsDirectory();
    final base = Directory('${docs.path}/memojourney_single_test');
    if (await base.exists()) await base.delete(recursive: true);
    final mediaDir = Directory('${base.path}/media');
    await mediaDir.create(recursive: true);
    final packagePath = '${docs.path}/import_fixtures/$deckFile';
    final result = <String, dynamic>{'file': deckFile};
    final sw = Stopwatch()..start();
    final db = AnkiDatabase.openFile('${base.path}/collection.db');
    try {
      final report =
          await ApkgImporter(db: db, mediaDirectory: mediaDir).import(packagePath);
      sw.stop();
      final decks = await DeckRepository(db).getAll();
      result.addAll({
        'success': true,
        'elapsedMs': sw.elapsedMilliseconds,
        'deckNames': decks.map((d) => d.name).take(20).toList(),
        'subdeckCount': report.subdeckCount,
        'importedNotes': report.importedNotes,
        'importedCards': report.importedCards,
        'updatedNotes': report.updatedNotes,
        'skipped': report.skipped,
        'mediaAudio': report.mediaAudio,
        'mediaImages': report.mediaImages,
        'missingMedia': report.missingMedia,
        'failed': report.failed,
      });
      print('[SINGLE_IMPORT] PASS $deckFile ${jsonEncode(result)}');
    } catch (e) {
      sw.stop();
      result.addAll({
        'success': false,
        'elapsedMs': sw.elapsedMilliseconds,
        'error': e.toString(),
      });
      print('[SINGLE_IMPORT] FAIL $deckFile ${jsonEncode(result)}');
    } finally {
      db.close();
      await File('${docs.path}/single_import_report.json')
          .writeAsString(jsonEncode(result));
      if (mounted) setState(() => _status = jsonEncode(result));
    }
  }

  @override
  Widget build(BuildContext context) =>
      MaterialApp(home: Scaffold(body: Center(child: Text(_status))));
}
