import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

import '../data/anki_database.dart';
import '../data/models.dart';
import '../data/repositories.dart';
import 'media_manifest.dart';

/// Thrown when an `.apkg` import cannot complete. The importer never
/// silently drops data: a package it cannot read, decode, or map
/// fails with an [ImportException] and (by the transactional import)
/// leaves no partial state behind.
class ImportException implements Exception {
  const ImportException(this.message);

  final String message;

  @override
  String toString() => 'ImportException: $message';
}

/// Result of one import.
///
/// Field meanings (ruling R2 adds the last four to the brief's shape):
/// - [importedNotes]/[importedCards]: rows written.
/// - [missingMedia]: manifest entries whose file is absent from the
///   package. Missing media never aborts the import.
/// - [skipped]: cards dropped because their note is neither in the
///   package nor already in the store.
/// - [mediaAudio]/[mediaImages]: imported media files by kind.
/// - [subdeckCount]: imported decks whose name contains `::`.
/// - [failed]: items that failed but did not abort the import. A
///   returned report always has `failed == 0`: any hard failure
///   throws [ImportException] and rolls the whole import back.
class ImportReport {
  const ImportReport({
    required this.importedNotes,
    required this.importedCards,
    required this.missingMedia,
    required this.skipped,
    required this.mediaAudio,
    required this.mediaImages,
    required this.subdeckCount,
    required this.failed,
  });

  final int importedNotes;
  final int importedCards;
  final int missingMedia;
  final int skipped;
  final int mediaAudio;
  final int mediaImages;
  final int subdeckCount;
  final int failed;
}

/// Imports `.apkg` packages into an [AnkiDatabase].
///
/// Call shape differs from the brief's schematic static
/// `ApkgImporter.import(path)`: the importer is constructed with the
/// store it writes to and the directory media files land in, so tests
/// can isolate both and the app can point media at its documents
/// directory. Task 4's media store should be pointed at the same
/// [mediaDirectory] to serve the files written here.
///
/// Mapping conventions (Task 2 shapes + Task 3 decisions):
/// - Anki `col` decks map into the local `decks` table (Task 2).
/// - A multi-template Anki model maps to one [NoteType] row per
///   template. The row for template `i` of model `m` has
///   `id = m * 1000 + i`; its name is the model name, or
///   `"<model> / <template>"` for multi-template models.
///   [Note.mid] keeps the original Anki model id, [Card.ord] is the
///   template index, so a card's template resolves as
///   `NoteType(id = note.mid * 1000 + card.ord)`.
/// - [NoteType.fieldNames] carries the model's field-name list as a
///   JSON column: Task 6's template rendering needs field names to
///   substitute `{{Field}}` placeholders, and the `.apkg` is the only
///   place they exist at import time.
/// - `col.dconf` maps into the `deck_configs` table (Task 9):
///   `new.delays` → learning steps (minutes), `new.ints[0]` →
///   graduating interval (days), `lapse.delays` → lapse relearning
///   steps (minutes); each deck's `conf` field becomes its
///   [Deck.configId], so review sessions grade with the deck's own
///   options instead of defaults. Missing/empty sections fall back
///   to Anki defaults per field; a deck whose `conf` id has no
///   `dconf` entry keeps the link and grades with defaults until a
///   re-import carries the config.
/// - `cards.data` (where desktop Anki keeps FSRS memory state) is not
///   imported: the design decision derives FSRS state from revlog in
///   Task 5, so `data` is out of scope here.
/// - Re-importing the same package overwrites same-id rows
///   (delete + insert inside the transaction), so re-import is an
///   upsert on every backend, not backend-dependent behavior.
/// - Media is staged, never written directly: extracted files land
///   in a temporary staging directory next to [mediaDirectory].
///   A basename collision — against a file already in
///   [mediaDirectory], or twice within the package — with different
///   bytes fails clearly with [ImportException] before any
///   database write; identical bytes are a no-op. Staged files move
///   into place only after the database transaction commits, and
///   staging is deleted on any failure, so a failed import leaves
///   no partial state in either the store or the media directory.
///   Imports into one media directory are assumed serialized.
/// - zstd-compressed collections (`.anki21b`, or zstd magic bytes)
///   are detected and rejected with a clear [ImportException] in
///   this build: no production-grade Dart zstd decoder with bundled
///   native libraries is available, and the brief allows clear
///   failure when decoding is not possible. This never silently
///   drops data; a zstd deck must be re-exported uncompressed.
class ApkgImporter {
  ApkgImporter({required this.db, required this.mediaDirectory});

  final AnkiDatabase db;
  final Directory mediaDirectory;

  /// Imports the package at [packagePath] and returns its report.
  /// Throws [ImportException] on any failure; the store is left
  /// exactly as it was before the call.
  Future<ImportReport> import(String packagePath) async {
    final bytes = await _readPackage(packagePath);
    final archive = _decodeZip(bytes);
    final collectionBytes = _extractCollection(archive);
    final manifest = _parseManifest(archive);
    final source = await _SourceData.load(collectionBytes);
    try {
      await mediaDirectory.create(recursive: true);
    } on FileSystemException catch (e) {
      throw ImportException(
          'Cannot create media directory ${mediaDirectory.path}: $e');
    }
    final staging = await _createStaging();
    try {
      final media = await _stageMedia(archive, manifest, staging);
      await _checkCollisions(staging, media.filenames);
      final report = await db.transaction(
          () => _importRows(source, media, manifest));
      await _commitMedia(staging, media.filenames);
      return report;
    } on ImportException {
      rethrow;
    } catch (e) {
      throw ImportException('Import failed: $e');
    } finally {
      if (await staging.exists()) {
        await staging.delete(recursive: true);
      }
    }
  }

  /// Staging lives next to [mediaDirectory] (same filesystem), so
  /// the commit step can rename files into place. Nothing is
  /// written to [mediaDirectory] until the database transaction
  /// has committed.
  Future<Directory> _createStaging() async {
    try {
      return await Directory(mediaDirectory.parent.path)
          .createTemp('.memojourney-staging-');
    } on FileSystemException catch (e) {
      throw ImportException('Cannot create media staging directory: $e');
    }
  }

  Future<List<int>> _readPackage(String packagePath) async {
    try {
      return await File(packagePath).readAsBytes();
    } on FileSystemException catch (e) {
      throw ImportException('Cannot read package file $packagePath: $e');
    }
  }

  Archive _decodeZip(List<int> bytes) {
    try {
      return ZipDecoder().decodeBytes(bytes);
    } catch (e) {
      throw ImportException('Not a valid .apkg (ZIP) file: $e');
    }
  }

  List<int> _extractCollection(Archive archive) {
    const names = [
      'collection.anki21b',
      'collection.anki21',
      'collection.anki2',
    ];
    for (final name in names) {
      ArchiveFile? file;
      for (final candidate in archive.files) {
        if (candidate.name == name) {
          file = candidate;
          break;
        }
      }
      if (file == null) continue;
      final bytes = file.content as List<int>;
      if (name == 'collection.anki21b' || _isZstd(bytes)) {
        // zstd-compressed collections are detected but not decoded in
        // this build: no production-grade Dart zstd decoder with
        // bundled native libraries is available (the dev-preview
        // package needs an unregistered plugin init plus a system
        // libzstd.so dev symlink, neither of which ships in the app).
        // Per the brief, this fails clearly instead of dropping data.
        throw const ImportException(
            'zstd-compressed collection (.anki21b) cannot be decoded '
            'in this build; re-export the deck without zstd compression.');
      }
      return bytes;
    }
    throw const ImportException(
        'No collection file (collection.anki2/.anki21/.anki21b) '
        'found in package.');
  }

  bool _isZstd(List<int> bytes) =>
      bytes.length >= 4 &&
      bytes[0] == 0x28 &&
      bytes[1] == 0xB5 &&
      bytes[2] == 0x2F &&
      bytes[3] == 0xFD;

  MediaManifest _parseManifest(Archive archive) {
    ArchiveFile? file;
    for (final candidate in archive.files) {
      if (candidate.name == 'media') {
        file = candidate;
        break;
      }
    }
    if (file == null) return MediaManifest({});
    String text;
    try {
      text = utf8.decode(file.content as List<int>);
    } on FormatException catch (e) {
      throw ImportException('Media manifest is not valid UTF-8: $e');
    }
    try {
      return MediaManifest.fromJson(text);
    } on FormatException catch (e) {
      throw ImportException('Media manifest: $e');
    }
  }

  /// Extracts manifest media into [staging] (never directly into
  /// [mediaDirectory]). Returns the staged filenames plus the
  /// missing/audio/image counts. A basename appearing twice in one
  /// package with different bytes fails clearly; identical bytes
  /// are staged (and counted) once.
  Future<_MediaResult> _stageMedia(
      Archive archive, MediaManifest manifest, Directory staging) async {
    final byName = <String, ArchiveFile>{};
    for (final file in archive.files) {
      byName[file.name] = file;
    }
    final sorted = manifest.entries.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    var missing = 0;
    var audio = 0;
    var images = 0;
    final filenames = <String>[];
    for (final entry in sorted) {
      final file = byName['${entry.key}'];
      if (file == null) {
        missing++;
        continue;
      }
      final filename = _sanitizeFilename(entry.value);
      final bytes = file.content as List<int>;
      final target = File('${staging.path}/$filename');
      if (await target.exists()) {
        // Same basename twice in one package.
        final existing = await target.readAsBytes();
        if (!_bytesEqual(existing, bytes)) {
          throw ImportException(
              'Media filename collision in package: $filename maps '
              'to different content.');
        }
        continue;
      }
      try {
        await target.writeAsBytes(bytes);
      } on FileSystemException catch (e) {
        throw ImportException('Cannot stage media file $filename: $e');
      }
      filenames.add(filename);
      switch (classifyMedia(filename)) {
        case MediaKind.audio:
          audio++;
        case MediaKind.image:
          images++;
        case MediaKind.other:
          break;
      }
    }
    return _MediaResult(
        missingMedia: missing,
        mediaAudio: audio,
        mediaImages: images,
        filenames: filenames);
  }

  /// Pre-transaction guard: a staged file whose target already
  /// exists in [mediaDirectory] with different bytes fails the
  /// import clearly, before any database write. Identical bytes
  /// are a no-op (the commit step skips them). A target that is a
  /// directory rather than a file also fails clearly.
  Future<void> _checkCollisions(
      Directory staging, List<String> filenames) async {
    for (final filename in filenames) {
      final target = File('${mediaDirectory.path}/$filename');
      if (await target.exists()) {
        final existing = await target.readAsBytes();
        final staged =
            await File('${staging.path}/$filename').readAsBytes();
        if (!_bytesEqual(existing, staged)) {
          throw ImportException(
              'Media file $filename already exists with different '
              'content; refusing to overwrite.');
        }
      } else if (await Directory('${mediaDirectory.path}/$filename')
          .exists()) {
        throw ImportException(
            'Media file $filename collides with an existing '
            'directory.');
      }
    }
  }

  /// Moves staged files into [mediaDirectory]. Runs only after the
  /// database transaction has committed. Files whose target already
  /// exists were verified byte-identical by [_checkCollisions] and
  /// are skipped. Rename is atomic on the same filesystem (staging
  /// is a sibling of [mediaDirectory]); the copy fallback covers
  /// exotic cross-filesystem cases.
  Future<void> _commitMedia(
      Directory staging, List<String> filenames) async {
    for (final filename in filenames) {
      final target = File('${mediaDirectory.path}/$filename');
      if (await target.exists()) {
        continue;
      }
      final staged = File('${staging.path}/$filename');
      try {
        await staged.rename(target.path);
      } on FileSystemException {
        try {
          await staged.copy(target.path);
          await staged.delete();
        } on FileSystemException catch (e) {
          throw ImportException(
              'Cannot commit media file $filename: $e');
        }
      }
    }
  }

  bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Strips any directory part so a manifest filename can never
  /// escape [mediaDirectory] via `../`.
  String _sanitizeFilename(String filename) {
    final segments =
        filename.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty);
    final base = segments.isEmpty ? '' : segments.last;
    if (base.isEmpty || base == '.' || base == '..') {
      throw ImportException('Unsafe media filename in manifest: $filename');
    }
    return base;
  }

  Future<ImportReport> _importRows(_SourceData source, _MediaResult media,
      MediaManifest manifest) async {
    final noteRepo = NoteRepository(db);
    final cardRepo = CardRepository(db);
    final deckRepo = DeckRepository(db);
    final noteTypeRepo = NoteTypeRepository(db);
    final revlogRepo = RevlogRepository(db);

    // Inside the import transaction, so a rolled-back import leaves
    // no crt behind either. The review session reads this to
    // anchor due day numbers the way desktop Anki does.
    //
    // Per-deck keys (final-review fix): the global key alone
    // corrupts multi-deck stores — a second import's crt would be
    // applied to the first deck's dues. Every imported deck gets
    // its own `crt_<deckId>` key; readers prefer the deck's own
    // key and fall back to the global key for legacy stores.
    await db.setMeta('crt', source.collectionCrt);

    var importedNotes = 0;
    var importedCards = 0;
    var skipped = 0;

    for (final deck in source.decks) {
      if (deck.id != null) {
        await db.backend.delete('decks', 'id', deck.id);
        await db.setMeta('crt_${deck.id}', source.collectionCrt);
      }
      await deckRepo.insert(deck);
    }
    final configRepo = DeckConfigRepository(db);
    for (final config in source.configs) {
      if (config.id != null) {
        await db.backend.delete('deck_configs', 'id', config.id);
      }
      await configRepo.insert(config);
    }
    for (final noteType in source.noteTypes) {
      if (noteType.id != null) {
        await db.backend.delete('notetypes', 'id', noteType.id);
      }
      await noteTypeRepo.insert(noteType);
    }

    final packageNoteIds = <int>{};
    for (final note in source.notes) {
      if (note.guid.isEmpty) {
        throw ImportException('Note ${note.id} has an empty guid.');
      }
      if (note.id != null) {
        await db.backend.delete('notes', 'id', note.id);
      }
      await noteRepo.insert(note);
      if (note.id != null) packageNoteIds.add(note.id!);
      importedNotes++;
    }

    for (final card in source.cards) {
      final noteKnown = packageNoteIds.contains(card.nid) ||
          await noteRepo.getById(card.nid) != null;
      if (!noteKnown) {
        skipped++;
        continue;
      }
      if (card.ord < 0) {
        throw ImportException(
            'Card ${card.id} has a negative template index.');
      }
      if (card.id != null) {
        await db.backend.delete('cards', 'id', card.id);
      }
      await cardRepo.insert(card);
      importedCards++;
    }

    for (final entry in source.revlogs) {
      if (entry.id != null) {
        await db.backend.delete('revlog', 'id', entry.id);
      }
      await revlogRepo.insert(entry);
    }

    final existingGraves = await db.graves();
    final seenGraves =
        existingGraves.map((g) => '${g.oid}:${g.type}').toSet();
    for (final grave in source.graves) {
      final key = '${grave.oid}:${grave.type}';
      if (seenGraves.contains(key)) continue;
      seenGraves.add(key);
      await db.insertGrave(grave);
    }

    final subdeckCount =
        source.decks.where((d) => d.name.contains('::')).length;
    return ImportReport(
      importedNotes: importedNotes,
      importedCards: importedCards,
      missingMedia: media.missingMedia,
      skipped: skipped,
      mediaAudio: media.mediaAudio,
      mediaImages: media.mediaImages,
      subdeckCount: subdeckCount,
      failed: 0,
    );
  }
}

class _MediaResult {
  const _MediaResult({
    required this.missingMedia,
    required this.mediaAudio,
    required this.mediaImages,
    required this.filenames,
  });

  final int missingMedia;
  final int mediaAudio;
  final int mediaImages;

  /// Sanitized basenames actually staged (unique; a basename
  /// appearing twice with identical bytes is staged once).
  final List<String> filenames;
}

/// Rows parsed out of the source collection. Reading happens against
/// a temp copy of the collection file so the package itself is never
/// opened read-write; the temp directory is removed before [load]
/// returns.
class _SourceData {
  _SourceData({
    required this.decks,
    required this.noteTypes,
    required this.notes,
    required this.cards,
    required this.revlogs,
    required this.graves,
    required this.collectionCrt,
    required this.configs,
  });

  final List<Deck> decks;
  final List<NoteType> noteTypes;
  final List<Note> notes;
  final List<Card> cards;
  final List<Revlog> revlogs;
  final List<Grave> graves;

  /// Deck options parsed from `col.dconf` (Task 9). Written into
  /// `deck_configs` at import; decks link via [Deck.configId].
  final List<DeckConfig> configs;

  /// Source collection creation timestamp (epoch seconds, Anki
  /// `col.crt`). Written into the store's meta table at import so
  /// review sessions can anchor due day numbers the Anki way.
  final int collectionCrt;

  static Future<_SourceData> load(List<int> collectionBytes) async {
    final tempDir =
        await Directory.systemTemp.createTemp('memojourney-apkg-');
    try {
      final file = File('${tempDir.path}/collection.sqlite');
      await file.writeAsBytes(collectionBytes);
      final src = sqlite3.sqlite3.open(file.path);
      try {
        return _readFrom(src);
      } finally {
        src.close();
      }
    } catch (e) {
      if (e is ImportException) rethrow;
      throw ImportException('Cannot read source collection: $e');
    } finally {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    }
  }

  static _SourceData _readFrom(sqlite3.Database src) {
    final colRows =
        src.select('SELECT models, decks, dconf, crt FROM col LIMIT 1');
    if (colRows.isEmpty) {
      throw const ImportException('Source collection has no col row.');
    }
    final col = colRows.first;
    final modelsJson = col['models'] as String?;
    final decksJson = col['decks'] as String?;
    if (modelsJson == null || decksJson == null) {
      throw const ImportException(
          'Source collection col row lacks models/decks.');
    }
    // col.crt is the collection creation timestamp (epoch seconds).
    // It anchors review-card due day numbers; without it the app
    // cannot write dues desktop Anki understands, so a package
    // lacking it fails clearly instead of importing with a wrong
    // anchor. Real Anki collections always carry crt.
    final crt = col['crt'] as int?;
    if (crt == null || crt <= 0) {
      throw const ImportException(
          'Source collection col row lacks a valid crt.');
    }
    final decks = _parseDecks(decksJson);
    final configs = _parseDconf(col['dconf'] as String?);
    final noteTypes = _parseModels(modelsJson);
    final notes = src
        .select('SELECT id, guid, mid, mod, usn, tags, flds FROM notes')
        .map((row) => Note(
              id: row['id'] as int?,
              guid: row['guid'] as String? ?? '',
              mid: row['mid'] as int? ?? 0,
              mod: row['mod'] as int? ?? 0,
              usn: row['usn'] as int? ?? 0,
              tags: row['tags'] as String? ?? '',
              flds: row['flds'] as String? ?? '',
            ))
        .toList();
    final cards = src
        .select(
            'SELECT id, nid, did, ord, mod, usn, type, queue, due, ivl, '
            'factor, reps, lapses FROM cards')
        .map((row) => Card(
              id: row['id'] as int?,
              nid: row['nid'] as int? ?? 0,
              did: row['did'] as int? ?? 0,
              ord: row['ord'] as int? ?? 0,
              mod: row['mod'] as int? ?? 0,
              usn: row['usn'] as int? ?? 0,
              type: row['type'] as int? ?? 0,
              queue: row['queue'] as int? ?? 0,
              due: row['due'] as int? ?? 0,
              ivl: row['ivl'] as int? ?? 0,
              factor: row['factor'] as int? ?? 0,
              reps: row['reps'] as int? ?? 0,
              lapses: row['lapses'] as int? ?? 0,
            ))
        .toList();
    final revlogs = _tableExists(src, 'revlog')
        ? src
            .select(
                'SELECT id, cid, usn, ease, ivl, lastIvl, factor, time, '
                'type FROM revlog')
            .map((row) => Revlog(
                  id: row['id'] as int?,
                  cid: row['cid'] as int? ?? 0,
                  usn: row['usn'] as int? ?? 0,
                  ease: row['ease'] as int? ?? 0,
                  ivl: row['ivl'] as int? ?? 0,
                  lastIvl: row['lastIvl'] as int? ?? 0,
                  factor: row['factor'] as int? ?? 0,
                  time: row['time'] as int? ?? 0,
                  type: row['type'] as int? ?? 0,
                ))
            .toList()
        : <Revlog>[];
    final graves = _tableExists(src, 'graves')
        ? src
            .select('SELECT oid, type, usn FROM graves')
            .map((row) => Grave(
                  oid: row['oid'] as int? ?? 0,
                  type: row['type'] as int? ?? 0,
                  usn: row['usn'] as int? ?? 0,
                ))
            .toList()
        : <Grave>[];
    return _SourceData(
      decks: decks,
      noteTypes: noteTypes,
      notes: notes,
      cards: cards,
      revlogs: revlogs,
      graves: graves,
      collectionCrt: crt,
      configs: configs,
    );
  }

  static bool _tableExists(sqlite3.Database src, String name) {
    final rows = src.select(
        "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
        [name]);
    return rows.isNotEmpty;
  }

  static List<Deck> _parseDecks(String decksJson) {
    final decoded = jsonDecode(decksJson);
    if (decoded is! Map<String, dynamic>) {
      throw const ImportException('Source col decks is not an object.');
    }
    final decks = <Deck>[];
    for (final entry in decoded.entries) {
      final value = entry.value;
      if (value is! Map<String, dynamic>) {
        throw ImportException(
            'Source col deck ${entry.key} is not an object.');
      }
      final id = value['id'] as int? ?? int.tryParse(entry.key);
      if (id == null) {
        throw ImportException(
            'Source col deck ${entry.key} has no id.');
      }
      decks.add(Deck(
        id: id,
        name: value['name'] as String? ?? '',
        configId: value['conf'] as int?,
      ));
    }
    return decks;
  }

  /// Parses `col.dconf` (id → config object) into [DeckConfig]
  /// rows. A null/empty blob means no configs (decks keep their
  /// `conf` link and grade with defaults). Each section falls back
  /// to Anki defaults independently when missing or empty, so a
  /// partial config still yields usable options. Delays are Anki
  /// minutes (fractional values round to whole seconds; the
  /// existing minute-granular storage truncates sub-minute
  /// precision on write, as noted in Task 5).
  static List<DeckConfig> _parseDconf(String? dconfJson) {
    if (dconfJson == null || dconfJson.isEmpty) return [];
    final decoded = jsonDecode(dconfJson);
    if (decoded is! Map<String, dynamic>) {
      throw const ImportException('Source col dconf is not an object.');
    }
    const defaults = DeckConfig();
    final configs = <DeckConfig>[];
    for (final entry in decoded.entries) {
      final value = entry.value;
      if (value is! Map<String, dynamic>) {
        throw ImportException(
            'Source col dconf ${entry.key} is not an object.');
      }
      final id = value['id'] as int? ?? int.tryParse(entry.key);
      if (id == null) {
        throw ImportException(
            'Source col dconf ${entry.key} has no id.');
      }
      final newSection = value['new'] as Map<String, dynamic>?;
      final lapseSection = value['lapse'] as Map<String, dynamic>?;
      configs.add(DeckConfig(
        id: id,
        name: value['name'] as String? ?? '',
        learningSteps:
            _parseMinuteSteps(newSection?['delays']) ??
                defaults.learningSteps,
        graduatingInterval:
            _parseGraduatingInterval(newSection?['ints']) ??
                defaults.graduatingInterval,
        lapseRelearningSteps:
            _parseMinuteSteps(lapseSection?['delays']) ??
                defaults.lapseRelearningSteps,
      ));
    }
    return configs;
  }

  /// Anki delay list (minutes, possibly fractional) → durations.
  /// Null when the list is missing, non-numeric, or all non-positive.
  static List<Duration>? _parseMinuteSteps(Object? raw) {
    if (raw is! List) return null;
    final steps = raw
        .whereType<num>()
        .map((n) => Duration(seconds: (n.toDouble() * 60).round()))
        .where((d) => d > Duration.zero)
        .toList();
    return steps.isEmpty ? null : steps;
  }

  /// Anki `new.ints` (graduating intervals in days) → the first
  /// interval. Null when missing, non-numeric, or non-positive.
  static Duration? _parseGraduatingInterval(Object? raw) {
    if (raw is! List) return null;
    for (final value in raw) {
      if (value is num && value > 0) {
        return Duration(days: value.toInt());
      }
    }
    return null;
  }

  static List<NoteType> _parseModels(String modelsJson) {
    final decoded = jsonDecode(modelsJson);
    if (decoded is! Map<String, dynamic>) {
      throw const ImportException('Source col models is not an object.');
    }
    final noteTypes = <NoteType>[];
    for (final entry in decoded.entries) {
      final value = entry.value;
      if (value is! Map<String, dynamic>) {
        throw ImportException(
            'Source col model ${entry.key} is not an object.');
      }
      final modelId = value['id'] as int? ?? int.tryParse(entry.key);
      if (modelId == null) {
        throw ImportException(
            'Source col model ${entry.key} has no id.');
      }
      final modelName = value['name'] as String? ?? '';
      final css = value['css'] as String? ?? '';
      final fieldNames = ((value['flds'] as List?) ?? [])
          .whereType<Map<String, dynamic>>()
          .map((f) => f['name'] as String? ?? '')
          .where((n) => n.isNotEmpty)
          .toList();
      final templates = ((value['tmpls'] as List?) ?? [])
          .whereType<Map<String, dynamic>>()
          .toList();
      if (templates.isEmpty) {
        throw ImportException(
            'Source model $modelId ($modelName) has no templates.');
      }
      for (var i = 0; i < templates.length; i++) {
        final tmpl = templates[i];
        noteTypes.add(NoteType(
          id: modelId * 1000 + i,
          name: templates.length == 1
              ? modelName
              : '$modelName / ${tmpl['name'] as String? ?? 'Card ${i + 1}'}',
          qfmt: tmpl['qfmt'] as String? ?? '',
          afmt: tmpl['afmt'] as String? ?? '',
          css: css,
          fieldNames: fieldNames,
        ));
      }
    }
    return noteTypes;
  }
}
