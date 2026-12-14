import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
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
/// - [importedNotes]/[importedCards]: newly added notes and cards.
/// - [updatedNotes]: existing notes whose fields or tags changed and
///   were updated from the package.
/// - [missingMedia]: manifest entries whose file is absent from the
///   package. Missing media never aborts the import.
/// - [skipped]: unchanged existing notes (identical fields and tags)
///   plus cards dropped because their note is neither in the package
///   nor already in the store.
/// - [mediaAudio]/[mediaImages]: imported media files by kind.
/// - [subdeckCount]: imported decks whose name contains `::`.
/// - [failed]: items that failed but did not abort the import. A
///   returned report always has `failed == 0`: any hard failure
///   throws [ImportException] and rolls the whole import back.
class ImportReport {
  const ImportReport({
    required this.importedNotes,
    required this.importedCards,
    this.updatedNotes = 0,
    required this.missingMedia,
    required this.skipped,
    required this.mediaAudio,
    required this.mediaImages,
    required this.subdeckCount,
    required this.failed,
  });

  final int importedNotes;
  final int importedCards;
  final int updatedNotes;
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
/// - Re-importing a package follows Anki merge semantics inside the
///   transaction: existing notes (matched by `guid`) update only
///   `flds`, `tags`, and `mod` when content/tags change; existing
///   cards keep their local scheduling and FSRS memory state
///   untouched; only genuinely new notes/cards (and their revlogs)
///   are inserted, and local notes/cards absent from the package are
///   preserved.
/// - Media is staged, never written directly: extracted files land
///   in a temporary staging directory next to [mediaDirectory] using
///   content-addressed blob paths (`_blobs/<sha256[:2]>/<sha256>[.ext]`),
///   with per-import deck scopes recorded in `deck_media_scopes` /
///   `media_files`. A basename appearing twice within one package with
///   different bytes fails clearly with [ImportException] before any
///   database write; cross-deck basename collisions keep each deck's
///   own content isolated, and identical bytes deduplicate to one blob.
///   Staged blobs move into place only after the database transaction
///   commits, and staging is deleted on any failure, so a failed import
///   leaves no partial state in either the store or the media directory.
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
      await _checkBlobTargets(media.blobsToCommit);
      final report = await db.transaction(
          () => _importRows(source, media, manifest));
      await _commitMedia(staging, media.blobsToCommit);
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

  static final RegExp _safeExtensionPattern = RegExp(r'^[a-z0-9]{1,10}$');

  static String _blobStoragePath(String hash, String filename) {
    final dot = filename.lastIndexOf('.');
    final rawExt = dot > 0 && dot < filename.length - 1
        ? filename.substring(dot + 1).toLowerCase()
        : '';
    final ext = _safeExtensionPattern.hasMatch(rawExt) ? '.$rawExt' : '';
    return '${DeckMediaRepository.blobsDirName}/${hash.substring(0, 2)}/$hash$ext';
  }

  /// Extracts manifest media into [staging] as content-addressed blobs
  /// (never directly into [mediaDirectory]). Returns the filename ->
  /// blob-path map, blobs needing commit, and missing/audio/image
  /// counts. A basename appearing twice in one package with different
  /// bytes fails clearly; identical bytes are deduplicated.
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
    final seenHashByFilename = <String, String>{};
    final mediaEntries = <String, String>{};
    final blobsToCommit = <String, int>{};
    final createdShardDirs = <String>{};

    for (final entry in sorted) {
      final file = byName['${entry.key}'];
      if (file == null) {
        missing++;
        continue;
      }
      final filename = _sanitizeFilename(entry.value);
      final bytes = file.content as List<int>;
      final hash = sha256.convert(bytes).toString();
      final prevHash = seenHashByFilename[filename];
      if (prevHash != null) {
        if (prevHash != hash) {
          throw ImportException(
              'Media filename collision in package: $filename maps '
              'to different content.');
        }
        continue;
      }
      seenHashByFilename[filename] = hash;

      final storagePath = _blobStoragePath(hash, filename);
      mediaEntries[filename] = storagePath;

      final existingTarget = File('${mediaDirectory.path}/$storagePath');
      final alreadyPresent = await existingTarget.exists() &&
          await existingTarget.length() == bytes.length;
      if (!alreadyPresent && !blobsToCommit.containsKey(storagePath)) {
        final stagedFile = File('${staging.path}/$storagePath');
        final shardRel = '${DeckMediaRepository.blobsDirName}/${hash.substring(0, 2)}';
        if (createdShardDirs.add(shardRel)) {
          try {
            await stagedFile.parent.create(recursive: true);
          } on FileSystemException catch (e) {
            throw ImportException('Cannot stage media file $filename: $e');
          }
        }
        try {
          await stagedFile.writeAsBytes(bytes);
        } on FileSystemException catch (e) {
          throw ImportException('Cannot stage media file $filename: $e');
        }
        blobsToCommit[storagePath] = bytes.length;
      }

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
      mediaEntries: mediaEntries,
      blobsToCommit: blobsToCommit,
    );
  }

  /// Pre-transaction guard: verifies that `_blobs`, its shard paths,
  /// and target blob paths do not collide with incompatible filesystem
  /// entries (e.g. a file where a directory is expected or vice versa).
  Future<void> _checkBlobTargets(Map<String, int> blobsToCommit) async {
    if (blobsToCommit.isEmpty) return;
    if (await File('${mediaDirectory.path}/${DeckMediaRepository.blobsDirName}')
        .exists()) {
      throw const ImportException(
          'Media blobs path collides with an existing file.');
    }
    final checkedShards = <String>{};
    for (final storagePath in blobsToCommit.keys) {
      final slash = storagePath.lastIndexOf('/');
      final shardRel = storagePath.substring(0, slash);
      if (checkedShards.add(shardRel) &&
          await File('${mediaDirectory.path}/$shardRel').exists()) {
        throw ImportException(
            'Media shard $shardRel collides with an existing file.');
      }
      if (await Directory('${mediaDirectory.path}/$storagePath').exists()) {
        throw ImportException(
            'Media blob $storagePath collides with an existing directory.');
      }
    }
  }

  /// Moves staged blobs into `<mediaDirectory>/_blobs`. Runs only after
  /// the database transaction has committed. Blobs already present with
  /// matching size are skipped. Rename is atomic on the same filesystem;
  /// copy fallback covers exotic cross-filesystem cases.
  Future<void> _commitMedia(
      Directory staging, Map<String, int> blobsToCommit) async {
    if (blobsToCommit.isEmpty) return;
    final committedTargets = <File>[];
    final ensuredShards = <String>{};
    try {
      for (final entry in blobsToCommit.entries) {
        final storagePath = entry.key;
        final expectedLength = entry.value;
        final target = File('${mediaDirectory.path}/$storagePath');
        if (await target.exists() && await target.length() == expectedLength) {
          continue;
        }
        final slash = storagePath.lastIndexOf('/');
        final shardRel = storagePath.substring(0, slash);
        if (ensuredShards.add(shardRel)) {
          await target.parent.create(recursive: true);
        }
        final staged = File('${staging.path}/$storagePath');
        try {
          await staged.rename(target.path);
        } on FileSystemException {
          await staged.copy(target.path);
          await staged.delete();
        }
        committedTargets.add(target);
      }
    } catch (e) {
      for (final file in committedTargets) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
      throw ImportException('Cannot commit media blobs: $e');
    }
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
    var updatedNotes = 0;
    var importedCards = 0;
    var skipped = 0;

    final existingDeckCrts = <int, int>{};
    for (final deck in source.decks) {
      if (deck.id != null) {
        final existingCrt = await db.meta('crt_${deck.id}');
        if (existingCrt != null) {
          existingDeckCrts[deck.id!] = existingCrt;
        } else {
          await db.setMeta('crt_${deck.id}', source.collectionCrt);
        }
        await db.backend.delete('decks', 'id', deck.id);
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

    final existingNotes = await noteRepo.getAll();
    final existingNotesByGuid = <String, Note>{};
    final existingNotesById = <int, Note>{};
    var maxNoteId = 0;
    for (final existing in existingNotes) {
      if (existing.guid.isNotEmpty) {
        existingNotesByGuid[existing.guid] = existing;
      }
      final id = existing.id;
      if (id != null) {
        existingNotesById[id] = existing;
        if (id > maxNoteId) maxNoteId = id;
      }
    }
    for (final note in source.notes) {
      final id = note.id;
      if (id != null && id > maxNoteId) maxNoteId = id;
    }
    var nextNoteId = maxNoteId + 1;

    final existingCards = await cardRepo.getAll();
    final existingCardsById = <int, Card>{};
    final existingCardsByNoteAndOrd = <(int, int), Card>{};
    var maxCardId = 0;
    for (final existing in existingCards) {
      final id = existing.id;
      if (id != null) {
        existingCardsById[id] = existing;
        if (id > maxCardId) maxCardId = id;
      }
      existingCardsByNoteAndOrd[(existing.nid, existing.ord)] = existing;
    }
    for (final card in source.cards) {
      final id = card.id;
      if (id != null && id > maxCardId) maxCardId = id;
    }
    var nextCardId = maxCardId + 1;

    final existingRevlogIds = source.revlogs.isEmpty
        ? <int>{}
        : (await revlogRepo.getAll())
            .map((r) => r.id)
            .whereType<int>()
            .toSet();

    final sourceToLocalNoteId = <int, int>{};
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    for (final note in source.notes) {
      if (note.guid.isEmpty) {
        throw ImportException('Note ${note.id} has an empty guid.');
      }
      final existing = existingNotesByGuid[note.guid];
      if (existing != null) {
        final localId = existing.id;
        if (note.id != null && localId != null) {
          sourceToLocalNoteId[note.id!] = localId;
        }
        if (existing.flds != note.flds || existing.tags != note.tags) {
          final updatedMod = note.mod > existing.mod ? note.mod : nowSeconds;
          final updated = existing.copyWith(
            flds: note.flds,
            tags: note.tags,
            mod: updatedMod,
          );
          await noteRepo.update(updated);
          existingNotesByGuid[updated.guid] = updated;
          if (localId != null) {
            existingNotesById[localId] = updated;
          }
          updatedNotes++;
        } else {
          skipped++;
        }
      } else {
        final targetId =
            note.id != null && existingNotesById.containsKey(note.id!)
                ? nextNoteId++
                : note.id;
        final noteToInsert =
            targetId == note.id ? note : note.copyWith(id: targetId);
        final insertedId = await noteRepo.insert(noteToInsert);
        final stored = noteToInsert.copyWith(id: insertedId);
        existingNotesByGuid[stored.guid] = stored;
        existingNotesById[insertedId] = stored;
        if (note.id != null) {
          sourceToLocalNoteId[note.id!] = insertedId;
        }
        importedNotes++;
      }
    }

    final touchedCardDeckIds = <int>{};
    final sourceToInsertedNewCardId = <int, int>{};
    for (final card in source.cards) {
      final targetNid = sourceToLocalNoteId[card.nid] ?? card.nid;
      final noteKnown = existingNotesById.containsKey(targetNid);
      if (!noteKnown) {
        skipped++;
        continue;
      }
      if (card.ord < 0) {
        throw ImportException(
            'Card ${card.id} has a negative template index.');
      }
      touchedCardDeckIds.add(card.did);

      final existingByKey = existingCardsByNoteAndOrd[(targetNid, card.ord)];
      final existingById =
          card.id != null ? existingCardsById[card.id!] : null;
      final existingCard = existingByKey ??
          (existingById != null && existingById.nid == targetNid
              ? existingById
              : null);
      if (existingCard != null) {
        // Preserve local scheduling and FSRS state on re-import.
        continue;
      }

      final targetCardId =
          card.id != null && existingCardsById.containsKey(card.id!)
              ? nextCardId++
              : card.id;
      var adjustedDue = card.due;
      final existingCrt = existingDeckCrts[card.did];
      if (card.type == 2 &&
          existingCrt != null &&
          existingCrt != source.collectionCrt) {
        final dayDelta =
            ((source.collectionCrt - existingCrt) / 86400).round();
        adjustedDue = (card.due + dayDelta).clamp(0, 1 << 30);
      }
      final cardToInsert = card.copyWith(
        id: targetCardId,
        nid: targetNid,
        due: adjustedDue,
      );
      final insertedCardId = await cardRepo.insert(cardToInsert);
      final storedCard = cardToInsert.copyWith(id: insertedCardId);
      existingCardsById[insertedCardId] = storedCard;
      existingCardsByNoteAndOrd[(targetNid, card.ord)] = storedCard;
      if (card.id != null) {
        sourceToInsertedNewCardId[card.id!] = insertedCardId;
      }
      importedCards++;
    }

    final scopeDeckIds = <int>{};
    for (final deck in source.decks) {
      final id = deck.id;
      if (id == null) continue;
      if (id == 1 &&
          deck.name == 'Default' &&
          !touchedCardDeckIds.contains(1)) {
        continue;
      }
      scopeDeckIds.add(id);
    }
    scopeDeckIds.addAll(touchedCardDeckIds);
    if (scopeDeckIds.isNotEmpty) {
      await DeckMediaRepository(db).bindImportMedia(
        deckIds: scopeDeckIds,
        mediaEntries: media.mediaEntries,
      );
    }

    for (final entry in source.revlogs) {
      final insertedCid = sourceToInsertedNewCardId[entry.cid];
      if (insertedCid == null) continue;
      if (entry.id != null && existingRevlogIds.contains(entry.id!)) {
        continue;
      }
      final toInsert =
          insertedCid == entry.cid ? entry : entry.copyWith(cid: insertedCid);
      final insertedId = await revlogRepo.insert(toInsert);
      existingRevlogIds.add(insertedId);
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
      updatedNotes: updatedNotes,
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
    required this.mediaEntries,
    required this.blobsToCommit,
  });

  final int missingMedia;
  final int mediaAudio;
  final int mediaImages;

  /// Sanitized basename -> relative blob path (`_blobs/<shard>/<sha256>[.ext]`).
  final Map<String, String> mediaEntries;

  /// Relative blob path -> expected byte length for blobs staged in temp.
  final Map<String, int> blobsToCommit;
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

  static int? _tryInt(Object? raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.isFinite ? raw.toInt() : null;
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      final asInt = int.tryParse(trimmed);
      if (asInt != null) return asInt;
      final asDouble = double.tryParse(trimmed);
      if (asDouble != null && asDouble.isFinite) return asDouble.toInt();
    }
    return null;
  }

  static int _asInt(Object? raw, [int fallback = 0]) =>
      _tryInt(raw) ?? fallback;

  static double? _tryDouble(Object? raw) {
    if (raw == null) return null;
    if (raw is num) return raw.isFinite ? raw.toDouble() : null;
    if (raw is String) {
      final parsed = double.tryParse(raw.trim());
      if (parsed != null && parsed.isFinite) return parsed;
    }
    return null;
  }

  static String _asString(Object? raw, [String fallback = '']) {
    if (raw == null) return fallback;
    if (raw is String) return raw;
    if (raw is num || raw is bool) return raw.toString();
    return fallback;
  }

  static String? _tryString(Object? raw) => raw is String ? raw : null;

  static _SourceData _readFrom(sqlite3.Database src) {
    final colRows =
        src.select('SELECT models, decks, dconf, crt FROM col LIMIT 1');
    if (colRows.isEmpty) {
      throw const ImportException('Source collection has no col row.');
    }
    final col = colRows.first;
    final modelsJson = _tryString(col['models']);
    final decksJson = _tryString(col['decks']);
    if (modelsJson == null || decksJson == null) {
      throw const ImportException(
          'Source collection col row lacks models/decks.');
    }
    // col.crt is the collection creation timestamp (epoch seconds).
    // It anchors review-card due day numbers; without it the app
    // cannot write dues desktop Anki understands, so a package
    // lacking it fails clearly instead of importing with a wrong
    // anchor. Real Anki collections always carry crt.
    final crt = _tryInt(col['crt']);
    if (crt == null || crt <= 0) {
      throw const ImportException(
          'Source collection col row lacks a valid crt.');
    }
    final decks = _parseDecks(decksJson);
    final configs = _parseDconf(_tryString(col['dconf']));
    final noteTypes = _parseModels(modelsJson);
    final notes = src
        .select('SELECT id, guid, mid, mod, usn, tags, flds FROM notes')
        .map((row) => Note(
              id: _tryInt(row['id']),
              guid: _asString(row['guid']),
              mid: _asInt(row['mid']),
              mod: _asInt(row['mod']),
              usn: _asInt(row['usn']),
              tags: _asString(row['tags']),
              flds: _asString(row['flds']),
            ))
        .toList();
    final cards = src
        .select(
            'SELECT id, nid, did, ord, mod, usn, type, queue, due, ivl, '
            'factor, reps, lapses FROM cards')
        .map((row) => Card(
              id: _tryInt(row['id']),
              nid: _asInt(row['nid']),
              did: _asInt(row['did']),
              ord: _asInt(row['ord']),
              mod: _asInt(row['mod']),
              usn: _asInt(row['usn']),
              type: _asInt(row['type']),
              queue: _asInt(row['queue']),
              due: _asInt(row['due']),
              ivl: _asInt(row['ivl']),
              factor: _asInt(row['factor']),
              reps: _asInt(row['reps']),
              lapses: _asInt(row['lapses']),
            ))
        .toList();
    final revlogs = _tableExists(src, 'revlog')
        ? src
            .select(
                'SELECT id, cid, usn, ease, ivl, lastIvl, factor, time, '
                'type FROM revlog')
            .map((row) => Revlog(
                  id: _tryInt(row['id']),
                  cid: _asInt(row['cid']),
                  usn: _asInt(row['usn']),
                  ease: _asInt(row['ease']),
                  ivl: _asInt(row['ivl']),
                  lastIvl: _asInt(row['lastIvl']),
                  factor: _asInt(row['factor']),
                  time: _asInt(row['time']),
                  type: _asInt(row['type']),
                ))
            .toList()
        : <Revlog>[];
    final graves = _tableExists(src, 'graves')
        ? src
            .select('SELECT oid, type, usn FROM graves')
            .map((row) => Grave(
                  oid: _asInt(row['oid']),
                  type: _asInt(row['type']),
                  usn: _asInt(row['usn']),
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
      final id = _tryInt(value['id']) ?? _tryInt(entry.key);
      if (id == null) {
        throw ImportException(
            'Source col deck ${entry.key} has no id.');
      }
      decks.add(Deck(
        id: id,
        name: _asString(value['name']),
        configId: _tryInt(value['conf']),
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
      final id = _tryInt(value['id']) ?? _tryInt(entry.key);
      if (id == null) {
        throw ImportException(
            'Source col dconf ${entry.key} has no id.');
      }
      final rawNew = value['new'];
      final newSection = rawNew is Map<String, dynamic> ? rawNew : null;
      final rawLapse = value['lapse'];
      final lapseSection = rawLapse is Map<String, dynamic> ? rawLapse : null;
      configs.add(DeckConfig(
        id: id,
        name: _asString(value['name']),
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
        .map(_tryDouble)
        .whereType<double>()
        .map((n) => Duration(seconds: (n * 60).round()))
        .where((d) => d > Duration.zero)
        .toList();
    return steps.isEmpty ? null : steps;
  }

  /// Anki `new.ints` (graduating intervals in days) → the first
  /// interval. Null when missing, non-numeric, or non-positive.
  static Duration? _parseGraduatingInterval(Object? raw) {
    if (raw is! List) return null;
    for (final value in raw) {
      final days = _tryInt(value);
      if (days != null && days > 0) {
        return Duration(days: days);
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
      final modelId = _tryInt(value['id']) ?? _tryInt(entry.key);
      if (modelId == null) {
        throw ImportException(
            'Source col model ${entry.key} has no id.');
      }
      final modelName = _asString(value['name']);
      final css = _asString(value['css']);
      final rawFields = value['flds'];
      final fieldNames = (rawFields is List ? rawFields : const [])
          .whereType<Map<String, dynamic>>()
          .map((f) => _asString(f['name']))
          .where((n) => n.isNotEmpty)
          .toList();
      final rawTemplates = value['tmpls'];
      final templates = (rawTemplates is List ? rawTemplates : const [])
          .whereType<Map<String, dynamic>>()
          .toList();
      if (templates.isEmpty) {
        throw ImportException(
            'Source model $modelId ($modelName) has no templates.');
      }
      for (var i = 0; i < templates.length; i++) {
        final tmpl = templates[i];
        final tmplName = _asString(tmpl['name'], 'Card ${i + 1}');
        noteTypes.add(NoteType(
          id: modelId * 1000 + i,
          name: templates.length == 1
              ? modelName
              : '$modelName / $tmplName',
          qfmt: _asString(tmpl['qfmt']),
          afmt: _asString(tmpl['afmt']),
          css: css,
          fieldNames: fieldNames,
        ));
      }
    }
    return noteTypes;
  }
}
