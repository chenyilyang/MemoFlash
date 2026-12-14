import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' hide Card;
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../../audio/audio_service.dart';
import '../../data/anki_database.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';
import '../../features/settings/settings_page.dart';
import '../../media/media_store.dart';
import '../../render/bridge.dart';
import '../../render/card_renderer.dart';
import '../../render/harmonization.dart';
import '../../scheduling/fsrs6.dart';
import '../../theme/app_progress_bar.dart';
import '../../theme/app_theme.dart';
import '../../theme/pressable.dart';
import '../../translation/sentence_sanitizer.dart';
import '../../translation/source_language_resolver.dart';
import '../../translation/translation_bridge_controller.dart';
import '../../translation/translation_service.dart';
import '../../translation/translation_settings.dart';

/// One queue entry: a card with the note and template it renders
/// through. Resolved once when the session opens, so rendering
/// never does repository lookups mid-review.
class ReviewEntry {
  const ReviewEntry({
    required this.card,
    required this.note,
    required this.noteType,
  });

  final Card card;
  final Note note;
  final NoteType noteType;

  ReviewEntry copyWith({Card? card, Note? note, NoteType? noteType}) {
    return ReviewEntry(
      card: card ?? this.card,
      note: note ?? this.note,
      noteType: noteType ?? this.noteType,
    );
  }
}

/// One persisted grading event, exposed for Task 9's statistics.
/// The durable record is the revlog row written by [grade]; this
/// in-memory list is the session's view of it.
class GradeRecord {
  const GradeRecord({required this.cardId, required this.rating});

  final int? cardId;
  final Rating rating;
}

/// Formats a preview interval the way the grading bar shows it:
/// whole days as "N 天", sub-day steps as "N 分钟".
String formatPreview(Duration duration) {
  if (duration.inDays >= 1) return '${duration.inDays} 天';
  if (duration.inMinutes >= 1) return '${duration.inMinutes} 分钟';
  return '不到 1 分钟';
}

/// Formats a deck name for the compact review AppBar pill.
///
/// Anki nests decks with `::` (e.g.
/// `4000 Essential English Words - Book 1::Unit 1`). Showing the full
/// path in a narrow pill truncates awkwardly through the leaf segment;
/// returning the leaf segment keeps the active subdeck readable.
String formatReviewDeckTitle(String rawName) {
  final segments = rawName
      .split('::')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  if (segments.isEmpty) return rawName.trim();
  return segments.last;
}

/// A review session: the queue, the scheduling decisions, and the
/// media/server wiring behind one [ReviewPage].
///
/// Template-led rendering (design decision): cards render ONLY
/// through Task 6's [CardRenderer] plus [Harmonization]. The page
/// adds no playback keys, no comparison card, and no native input
/// field — the template's own `[sound:]` buttons and `{{type:}}`
/// input are the controls. The brief's Step 3 reveal sequence
/// (word + phonetic → filled bold example → image → word +
/// phonetic + meaning → three playback keys → detailed meaning)
/// is template content for the reference decks, not app chrome,
/// so it is rendered by the template, not implemented here.
///
/// Audio seam (ruling R12, wired by Task 8): audio requests go
/// through Task 6's [Bridge] `playAudio` channel, and the session
/// owns the [AudioService] wired into [Bridge.onPlayAudio] — a
/// template `[sound:]` button actually plays instead of acking
/// `ok` into the void. The service reads the app's live
/// [AudioSettingsStore] when one is attached (see [open]).
///
/// Side-based autoplay (ruling R14, Task 8 fix round 1): the
/// brief never defines a field→track mapping, so no heuristic
/// guesses which note fields carry word/meaning/example audio.
/// Instead the autoplay switches drive the template's own sounds
/// by side: the word switch plays the question-side `[sound:]`
/// files on show, the example switch plays the answer-side files
/// (excluding sounds already on the question side, which the
/// answer side includes via `{{FrontSide}}`) on reveal, both
/// gated by mute. The three-track service API stays as the
/// tested service layer; per-deck field→track binding is a
/// future deck-audio configuration, not invented here.
///
/// Again/relearning contract (Task 5 review): [Fsrs6.next]
/// returns pure FSRS intervals clamped to >= 1 day, while the
/// reference implementation's Again due is a relearning step.
/// Therefore:
/// - Again previews show the deck's first lapse relearning step,
///   NEVER `nextInterval`.
/// - Grading Again on a review card lapses it: FSRS state from
///   `Fsrs6.next(again)` is stored, the card becomes type 3
///   (relearning) with `due` = now + first lapse step (epoch
///   seconds, Anki-style learning due), and the card is NOT
///   re-queued in this session — it returns in a later session
///   once its step has elapsed.
/// - A type 3 card presented later graduates on Good/Easy/Hard
///   via `Fsrs6.next(rating)` (type back to 2, interval stored);
///   Again on a type 3 card restarts the lapse (type stays 3).
/// - New cards (type 0) preview via learning steps (Again =
///   first step, Hard = second step or graduating interval,
///   Good/Easy = graduating interval). Grading Again/Hard keeps
///   the card new with FSRS state recorded; Good/Easy graduate
///   with the graduating interval and FSRS state recorded.
///
/// Due-date anchor (Anki-compatible): review-card `due` is a day
/// number relative to the collection's creation timestamp
/// (`col.crt`, captured at import time into the store's meta
/// table as a per-deck `crt_<deckId>` key, with the global `crt`
/// key as fallback for legacy stores — a second import must never
/// re-anchor an earlier deck's dues). After grading, a review
/// days-since-collection-creation + interval — the only anchor
/// desktop Anki understands, so scheduling progress does not
/// fight across sides (FSRS no-harm). A store without import
/// meta (built directly, never imported) behaves as a fresh
/// collection: its creation is treated as now. Relearning cards
/// keep epoch-second dues, Anki-style. The session queue holds
/// due cards only: new cards, review cards due by today (Anki
/// anchor), and learning/relearning cards whose step has
/// elapsed. Single-pass sessions are a deliberate phase-1
/// simplification: lapsed cards are NOT re-queued in-session;
/// with due filtering they correctly return in a later session
/// once their step has elapsed.
class ReviewSession extends ChangeNotifier {
  ReviewSession({
    required this.db,
    required this.deck,
    required List<ReviewEntry> entries,
    required this.mediaStore,
    LocalMediaServer? mediaServer,
    DeckConfig? config,
    Map<int, List<Revlog>>? revlogsByCard,
    this.collectionCrt,
    AudioService? audioService,
    TranslationService? translationService,
  })  : _entries = List.of(entries),
        _mediaServer = mediaServer ?? LocalMediaServer(mediaStore),
        _config = config ?? const DeckConfig(),
        _revlogsByCard = revlogsByCard ?? {},
        _translationService = translationService {
    _serverManaged = _mediaServer.isRunning;
    this.audioService =
        audioService ?? AudioService(store: mediaStore);
    if (translationService != null) {
      _translationController = TranslationBridgeController(
        translationService: translationService,
        onPushScript: (js) => _onPushTranslationScript?.call(js),
        onConfirmCellularDownload: (missingModels) {
          final confirmer = _onConfirmCellularDownload;
          if (confirmer == null) return Future<bool>.value(false);
          return confirmer(missingModels);
        },
      );
    }
    bridge = Bridge(
      onPlayAudio: (src) {
        _autoplayToken++;
        return this.audioService.playFile(src).then((_) {});
      },
      onSubmitAnswer: submitAnswer,
      onTranslateRegister: _translationController?.handleRegister,
      onTranslateRequest: _translationController?.handleRequest,
    );
  }

  /// Opens a session for one deck from on-disk paths (ruling R11):
  /// guarantees the database parent directory exists, opens the
  /// file-backed store, loads the deck's cards/notes/templates,
  /// and starts the media server before the first card loads.
  static Future<ReviewSession> open({
    required String dbPath,
    required Directory mediaDirectory,
    required int deckId,
    AudioSettingsStore? settingsStore,
    TranslationService? translationService,
  }) async {
    await settingsStore?.load();
    await Directory(File(dbPath).parent.path).create(recursive: true);
    final db = AnkiDatabase.openFile(dbPath);
    try {
      return await _fromDb(
        db: db,
        mediaDirectory: mediaDirectory,
        deckId: deckId,
        settingsStore: settingsStore,
        translationService: translationService,
      );
    } catch (e) {
      await db.close();
      rethrow;
    }
  }

  /// Opens a session for the first deck with due/new cards in the store
  /// (skipping 0-card or completed decks), falls back to a deck to render
  /// the completion screen when all decks have 0 due cards, or returns null
  /// when the store holds no decks.
  static Future<ReviewSession?> openFirstDeck({
    required String dbPath,
    required Directory mediaDirectory,
    AudioSettingsStore? settingsStore,
    TranslationService? translationService,
  }) async {
    await settingsStore?.load();
    await Directory(File(dbPath).parent.path).create(recursive: true);
    final db = AnkiDatabase.openFile(dbPath);
    try {
      final decks = await DeckRepository(db).getAll();
      if (decks.isEmpty) {
        await db.close();
        return null;
      }

      final allCards = await CardRepository(db).getAll();
      final byDeck = <int, List<Card>>{};
      for (final card in allCards) {
        (byDeck[card.did] ??= []).add(card);
      }

      final notes = {
        for (final note in await NoteRepository(db).getAll())
          if (note.id != null) note.id!: note,
      };
      final noteTypes = {
        for (final type in await NoteTypeRepository(db).getAll())
          if (type.id != null) type.id!: type,
      };
      final globalCrt = await db.meta('crt');
      final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;

      int? selectedDeckId;
      for (final deck in decks) {
        final did = deck.id;
        if (did == null) continue;
        final deckCards = byDeck[did] ?? const <Card>[];
        if (deckCards.isEmpty) continue;
        final crt = (await db.meta('crt_$did')) ?? globalCrt;
        final todayAnkiDay = crt == null ? 0 : _ankiDay(crt, nowSeconds);
        final hasDueRenderable = deckCards.any((card) {
          if (!isCardDue(card, todayAnkiDay, nowSeconds)) return false;
          final note = notes[card.nid];
          if (note == null) return false;
          return noteTypes[note.mid * 1000 + card.ord] != null;
        });
        if (hasDueRenderable) {
          selectedDeckId = did;
          break;
        }
      }

      if (selectedDeckId == null) {
        for (final deck in decks) {
          final did = deck.id;
          if (did == null) continue;
          final isEmptyDefault =
              deck.name == 'Default' && (byDeck[did]?.isEmpty ?? true);
          if (!isEmptyDefault) {
            selectedDeckId = did;
            break;
          }
        }
      }
      selectedDeckId ??= decks.map((d) => d.id).whereType<int>().firstOrNull;
      if (selectedDeckId == null) {
        await db.close();
        return null;
      }

      return await _fromDb(
        db: db,
        mediaDirectory: mediaDirectory,
        deckId: selectedDeckId,
        settingsStore: settingsStore,
        translationService: translationService,
        preloadedNotes: notes,
        preloadedNoteTypes: noteTypes,
        preloadedCards: byDeck[selectedDeckId],
        preloadedGlobalCrt: globalCrt,
      );
    } catch (e) {
      await db.close();
      rethrow;
    }
  }

  static Future<ReviewSession> _fromDb({
    required AnkiDatabase db,
    required Directory mediaDirectory,
    required int deckId,
    AudioSettingsStore? settingsStore,
    TranslationService? translationService,
    Map<int, Note>? preloadedNotes,
    Map<int, NoteType>? preloadedNoteTypes,
    List<Card>? preloadedCards,
    int? preloadedGlobalCrt,
  }) async {
    await mediaDirectory.create(recursive: true);
    final deck = await DeckRepository(db).getById(deckId);
    if (deck == null) {
      throw StateError('Deck $deckId not found.');
    }
    DeckConfig? config;
    if (deck.configId != null) {
      config = await DeckConfigRepository(db).getById(deck.configId!);
    }
    final cards = preloadedCards ?? await CardRepository(db).getByDeck(deckId);
    final notes = preloadedNotes ??
        {
          for (final note in await NoteRepository(db).getAll())
            if (note.id != null) note.id!: note,
        };
    final noteTypes = preloadedNoteTypes ??
        {
          for (final type in await NoteTypeRepository(db).getAll())
            if (type.id != null) type.id!: type,
        };
    // Due filtering (fix round 1): the queue holds due cards
    // only. The anchor is THE DECK'S OWN collection creation
    // (final-review fix): per-deck `crt_<deckId>` meta, falling
    // back to the global `crt` for legacy stores. A store without
    // either behaves as a fresh collection (see [collectionCrt]).
    final globalCrt = preloadedGlobalCrt ?? await db.meta('crt');
    final crt = (deck.id != null
            ? await db.meta('crt_${deck.id}')
            : null) ??
        globalCrt;
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final todayAnkiDay = crt == null ? 0 : _ankiDay(crt, nowSeconds);
    // Batched revlog load (final-review fix): one query grouped
    // by card, not one query per card at session open.
    final revlogsByCard = <int, List<Revlog>>{};
    for (final log in await RevlogRepository(db).getAll()) {
      (revlogsByCard[log.cid] ??= []).add(log);
    }
    final entries = <ReviewEntry>[];
    var skipped = 0;
    for (final card in cards) {
      if (!isCardDue(card, todayAnkiDay, nowSeconds)) continue;
      final note = notes[card.nid];
      // Multi-template convention (Task 3): template id =
      // model id * 1000 + template index.
      final noteType = noteTypes[(note?.mid ?? 0) * 1000 + card.ord];
      if (note == null || noteType == null) {
        skipped++;
        continue;
      }
      entries.add(ReviewEntry(card: card, note: note, noteType: noteType));
    }
    final mediaMap = await DeckMediaRepository(db).mediaMapForDeck(deckId);
    final mediaStore = MediaStore(
      directory: mediaDirectory,
      mediaMap: mediaMap,
    );
    final session = ReviewSession(
      db: db,
      deck: deck,
      entries: entries,
      mediaStore: mediaStore,
      config: config,
      revlogsByCard: revlogsByCard,
      collectionCrt: crt,
      audioService: AudioService(
        store: mediaStore,
        settingsStore: settingsStore,
      ),
      translationService: translationService,
    );
    session._skippedCount = skipped;
    await session.start();
    return session;
  }

  final AnkiDatabase db;
  final Deck deck;
  final MediaStore mediaStore;
  final LocalMediaServer _mediaServer;
  final DeckConfig _config;
  final Map<int, List<Revlog>> _revlogsByCard;
  final TranslationService? _translationService;
  TranslationBridgeController? _translationController;
  void Function(String js)? _onPushTranslationScript;
  CellularDownloadConfirmer? _onConfirmCellularDownload;

  TranslationService? get translationService => _translationService;
  TranslationBridgeController? get translationController =>
      _translationController;

  /// Sets or clears the UI confirmer used when translation downloads on a
  /// cellular network.
  void setCellularDownloadConfirmer(CellularDownloadConfirmer? confirmer) {
    _onConfirmCellularDownload = confirmer;
  }

  /// Begins a card-side translation injection session and returns the
  /// harmonization JS injection script, or null when translation is unavailable.
  String? beginTranslationInjection({
    required void Function(String js) onPushScript,
  }) {
    _onPushTranslationScript = onPushScript;
    final controller = _translationController;
    final entry = current;
    if (controller == null || entry == null) return null;
    final sampleText = SentenceSanitizer.sanitize(
      _revealed ? renderAnswer() : renderQuestion(),
      revealed: _revealed,
      activeClozeOrd: entry.card.ord,
    );
    return controller.beginCardSide(
      cardKey: '${entry.card.id ?? _index}-${_revealed ? 'a' : 'q'}',
      context: CardLanguageContext(
        deckName: deck.name,
        noteTypeName: entry.noteType.name,
        noteTags: entry.note.tagsList,
        fieldNames: entry.noteType.fieldNames,
      ),
      revealed: _revealed,
      activeClozeOrd: entry.card.ord,
      sampleText: sampleText,
    );
  }

  /// Checks asynchronously (including LangID when metadata is absent) whether
  /// translation buttons may be injected for the current card side.
  Future<bool> canInjectTranslationForCurrentCard() async {
    final service = _translationService;
    final entry = current;
    if (service == null || entry == null) return false;
    final sampleText = SentenceSanitizer.sanitize(
      _revealed ? renderAnswer() : renderQuestion(),
      revealed: _revealed,
      activeClozeOrd: entry.card.ord,
    );
    return service.canInjectForCard(
      context: CardLanguageContext(
        deckName: deck.name,
        noteTypeName: entry.noteType.name,
        noteTags: entry.note.tagsList,
        fieldNames: entry.noteType.fieldNames,
      ),
      sampleText: sampleText,
    );
  }

  /// Invalidates the current card-side translation session.
  void invalidateTranslationInjection() {
    _translationController?.invalidate();
  }

  /// Collection creation timestamp (epoch seconds, Anki `col.crt`)
  /// captured at import time — THE DECK'S OWN collection, via the
  /// per-deck `crt_<deckId>` meta key (global `crt` fallback for
  /// legacy stores). Null means the store was never imported: it
  /// is treated as a fresh collection (creation = now).
  /// Review-card due day numbers are counted from here.
  final int? collectionCrt;

  /// Anki day number for [now]: whole days since collection
  /// creation, clamped at 0 for clock skew (crt in the future).
  int ankiDayNow(DateTime now) {
    final crt = collectionCrt ?? now.millisecondsSinceEpoch ~/ 1000;
    return _ankiDay(crt, now.millisecondsSinceEpoch ~/ 1000);
  }

  static int _ankiDay(int crt, int nowSeconds) {
    final day = (nowSeconds - crt) ~/ 86400;
    return day < 0 ? 0 : day;
  }

  /// Audio service behind the bridge's `playAudio` channel.
  /// Defaults to a service over this session's media store.
  late final AudioService audioService;

  late final Bridge bridge;

  final List<ReviewEntry> _entries;
  int _index = 0;
  bool _revealed = false;
  String? _typedAnswer;
  final List<GradeRecord> _grades = [];
  int _skippedCount = 0;
  bool _grading = false;
  bool _serverManaged = false;
  bool _closed = false;
  int _autoplayToken = 0;
  int? _lastAutoplayedQuestionIndex;

  /// Whether question-side autoplay has already been triggered for
  /// the current card index (prevents redundant replay when toggling
  /// visibility back to the review tab).
  bool get hasAutoplayedCurrentQuestion =>
      !isComplete && _lastAutoplayedQuestionIndex == _index;

  /// Queue entries (in review order). Exposed for tests and Task 9.
  List<ReviewEntry> get entries => List.unmodifiable(_entries);

  /// Cards skipped at open time (missing note or template).
  int get skippedCount => _skippedCount;

  DeckConfig get config => _config;

  ReviewEntry? get current => isComplete ? null : _entries[_index];

  bool get isComplete => _index >= _entries.length;

  bool get revealed => _revealed;

  String? get typedAnswer => _typedAnswer;

  List<GradeRecord> get grades => List.unmodifiable(_grades);

  int get reviewedCount => _grades.length;

  /// Whether a grade is in flight. The grading bar disables its
  /// buttons while this is true, and [grade] itself ignores
  /// re-entrant calls — so a double-tap can never grade one card
  /// twice and skip the next card.
  bool get isGrading => _grading;

  /// Whether the current card's template carries a `{{type:}}`
  /// field (input card) or is a plain flip card.
  bool get isInputCard {
    final entry = current;
    if (entry == null) return false;
    return entry.noteType.qfmt.contains('{{type:');
  }

  /// Loopback server base URI when the server is running, else
  /// null (the renderer then falls back to the media store).
  Uri? get mediaBaseUri =>
      _mediaServer.isRunning ? _mediaServer.baseUri : null;

  bool get isServerRunning => _mediaServer.isRunning;

  /// Starts the media server (idempotent). Called by [open];
  /// direct-constructed sessions start explicitly. Safe to call
  /// twice.
  Future<void> start() async {
    if (_closed) return;
    _serverManaged = true;
    await _mediaServer.start();
    notifyListeners();
  }

  /// Ensures the managed loopback media server is running and
  /// healthy, restarting it on a fresh port if needed. No-op when
  /// the session was closed, uses a non-directory store, or never
  /// started its server.
  Future<bool> ensureMediaServerRunning({
    bool forceRestart = false,
    bool notify = true,
  }) async {
    if (_closed || mediaStore.directory == null) return false;
    if (!_serverManaged && !_mediaServer.isRunning) return false;
    final changed = await _mediaServer.ensureRunning(
      forceRestart: forceRestart,
    );
    if (_closed) {
      await _mediaServer.stop();
      return false;
    }
    if (changed && notify) {
      notifyListeners();
    }
    return changed;
  }

  /// Stops the media server (idempotent). Called when the review
  /// session ends; does not close the database.
  Future<void> stopServer() async {
    _serverManaged = false;
    await _mediaServer.stop();
    notifyListeners();
  }

  /// Ends the session: stops the server, disposes the audio
  /// backend, and closes the database.
  Future<void> close() async {
    _closed = true;
    _serverManaged = false;
    _autoplayToken++;
    _translationController?.invalidate();
    _onPushTranslationScript = null;
    await _mediaServer.stop();
    await audioService.dispose();
    await db.close();
  }

  /// Renders the current card's question side (harmonized).
  String renderQuestion() {
    final entry = current;
    if (entry == null) return '';
    return _render(entry, showAnswer: false, typedAnswer: null);
  }

  /// Renders the current card's answer side (harmonized), with the
  /// typed answer wired in for the template's own comparison.
  String renderAnswer() {
    final entry = current;
    if (entry == null) return '';
    return _render(entry, showAnswer: true, typedAnswer: _typedAnswer);
  }

  String _render(
    ReviewEntry entry, {
    required bool showAnswer,
    required String? typedAnswer,
  }) {
    final renderer = CardRenderer(
      entry.card,
      note: entry.note,
      noteType: entry.noteType,
      mediaStore: mediaStore,
      mediaBaseUri: mediaBaseUri,
      typedAnswer: typedAnswer,
    );
    return Harmonization.applyTokens(renderer.load(showAnswer: showAnswer));
  }

  /// Elapsed days since the card's last review, from its newest
  /// revlog timestamp (revlog ids are millisecond timestamps).
  /// Null means "reviewed when due": [Fsrs6.next] then uses the
  /// card's interval.
  double? elapsedDaysFor(Card card) {
    final id = card.id;
    if (id == null) return null;
    final logs = _revlogsByCard[id];
    if (logs == null || logs.isEmpty) return null;
    var latest = logs.first.id ?? 0;
    for (final log in logs) {
      if ((log.id ?? 0) > latest) latest = log.id ?? 0;
    }
    if (latest <= 0) return null;
    final elapsed =
        (DateTime.now().millisecondsSinceEpoch - latest) / 86400000.0;
    return elapsed < 0 ? 0 : elapsed;
  }

  /// Interval previews for the grading bar, keyed by rating.
  /// Again shows the first lapse relearning step, never the FSRS
  /// interval; new cards preview via learning steps (see the class
  /// doc). No fuzzing: previews are exact.
  Map<Rating, String> get previews {
    final entry = current;
    if (entry == null) return {};
    final card = entry.card;
    if (card.type == 0) {
      final steps = _config.learningSteps;
      return {
        Rating.again: formatPreview(
          steps.isEmpty ? _config.graduatingInterval : steps.first,
        ),
        Rating.hard: formatPreview(
          steps.length > 1 ? steps[1] : _config.graduatingInterval,
        ),
        Rating.good: formatPreview(_config.graduatingInterval),
        Rating.easy: formatPreview(_config.graduatingInterval),
      };
    }
    final elapsed = elapsedDaysFor(card);
    return {
      Rating.again: formatPreview(
        _config.lapseRelearningSteps.isEmpty
            ? const Duration(minutes: 10)
            : _config.lapseRelearningSteps.first,
      ),
      for (final rating in [Rating.hard, Rating.good, Rating.easy])
        rating: formatPreview(
          Fsrs6.next(card, rating, elapsedDays: elapsed).nextInterval,
        ),
    };
  }

  /// Template sounds rendered on the current card's question
  /// side, in template order. Files whose media is missing are
  /// skipped via [MediaStore.exists] (non-counting probe) so
  /// autoplaying them never inflates miss counts, even when
  /// [LocalMediaServer] is running.
  List<String> questionSounds() {
    if (current == null) return [];
    return _soundNames(renderQuestion()).where(mediaStore.exists).toList();
  }

  /// Template sounds rendered on the current card's answer side
  /// that were not already on the question side (the answer side
  /// includes `{{FrontSide}}`, so question sounds would otherwise
  /// replay on reveal). Missing files are skipped, as above.
  List<String> answerSounds() {
    if (current == null) return [];
    final question = _soundNames(renderQuestion()).toSet();
    return _soundNames(renderAnswer())
        .where((name) => !question.contains(name) && mediaStore.exists(name))
        .toList();
  }

  static final _soundButtonPattern =
      RegExp(r'''<[a-zA-Z][^>]*\bdata-sound=(?:"([^"]+)"|'([^']+)')[^>]*>''');

  static String _unescapeHtmlAttr(String value) => value
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');

  static List<String> _soundNames(String html) {
    final names = <String>[];
    for (final match in _soundButtonPattern.allMatches(html)) {
      if (match.group(0)!.contains('data-missing')) continue;
      final raw = match.group(1) ?? match.group(2);
      if (raw == null || raw.isEmpty) continue;
      final unescaped = _unescapeHtmlAttr(raw);
      if (unescaped.isNotEmpty) names.add(unescaped);
    }
    return names;
  }

  /// Cancels any in-flight autoplay sequence and stops the audio player.
  /// Never throws.
  Future<void> stopAutoplay() async {
    _autoplayToken++;
    try {
      await audioService.stop();
    } catch (_) {
      // A backend failure never breaks review.
    }
  }

  Future<void> _playAutoplaySequence(List<String> sounds, Track track) async {
    final token = ++_autoplayToken;
    if (!audioService.settings.shouldAutoplay(track) || sounds.isEmpty) return;
    for (var i = 0; i < sounds.length; i++) {
      if (token != _autoplayToken ||
          !audioService.settings.shouldAutoplay(track)) {
        return;
      }
      final isLast = i == sounds.length - 1;
      try {
        if (isLast) {
          await audioService.playFile(sounds[i]);
        } else {
          await audioService.playFileAndWait(sounds[i]);
        }
      } catch (_) {
        // A backend failure never breaks review.
      }
    }
  }

  /// Plays the current card's question-side sounds in template
  /// order, when the word autoplay switch allows it (gated by
  /// mute via [AudioSettings.shouldAutoplay]). Never throws: a
  /// missing file is a no-op ([AudioService.playFile]) and a
  /// backend failure must not break the review session.
  Future<void> autoplayQuestion() async {
    if (isComplete || !audioService.settings.shouldAutoplay(Track.word)) return;
    _lastAutoplayedQuestionIndex = _index;
    await _playAutoplaySequence(questionSounds(), Track.word);
  }

  /// Plays the current card's answer-side sounds in template
  /// order, when the example autoplay switch allows it (gated by
  /// mute). Never throws, as above.
  Future<void> autoplayAnswer() async {
    if (isComplete || !audioService.settings.shouldAutoplay(Track.example)) {
      return;
    }
    await _playAutoplaySequence(answerSounds(), Track.example);
  }

  /// Reveals the answer side, optionally with a typed answer
  /// (from the bridge's `submitAnswer` channel).
  void reveal({String? typedAnswer}) {
    if (isComplete) return;
    final wasRevealed = _revealed;
    _autoplayToken++;
    _translationController?.invalidate();
    _typedAnswer = typedAnswer ?? _typedAnswer;
    _revealed = true;
    notifyListeners();
    unawaited(
      ensureMediaServerRunning().catchError((Object _) => false),
    );
    if (!wasRevealed) {
      unawaited(autoplayAnswer());
    }
  }

  /// Records a bridge-submitted answer: reveals with it.
  void submitAnswer(String value) => reveal(typedAnswer: value);

  /// Grades the current card, persists the card + revlog, and
  /// advances. See the class doc for the Again/relearning and
  /// new-card rules. Re-entrant calls (a double-tap) are ignored
  /// while a grade is in flight; the flag resets in `finally` so
  /// a failed grade never wedges the session.
  Future<void> grade(Rating rating) async {
    final entry = current;
    if (entry == null || _grading) return;
    _translationController?.invalidate();
    _grading = true;
    notifyListeners();
    try {
      await stopAutoplay();
      await _grade(entry, rating);
    } finally {
      _grading = false;
      notifyListeners();
    }
  }

  Future<void> _grade(ReviewEntry entry, Rating rating) async {
    final card = entry.card;
    final oldIvl = card.ivl;
    final result =
        Fsrs6.next(card, rating, elapsedDays: elapsedDaysFor(card));
    final now = DateTime.now();
    final todayAnkiDay = ankiDayNow(now);
    final epochSeconds = now.millisecondsSinceEpoch ~/ 1000;
    late final Card updated;
    late final int revlogType;
    if (card.type == 0) {
      // New card: Again/Hard stay new with FSRS state recorded;
      // Good/Easy graduate with the graduating interval.
      // Queue tracks type: new → 0, review → 2, relearning → 1.
      if (rating == Rating.again || rating == Rating.hard) {
        updated = card.copyWith(
          stability: result.stability,
          difficulty: result.difficulty,
          queue: 0,
        );
      } else {
        updated = card.copyWith(
          stability: result.stability,
          difficulty: result.difficulty,
          type: 2,
          queue: 2,
          ivl: _config.graduatingInterval.inDays,
          due: todayAnkiDay + _config.graduatingInterval.inDays,
        );
      }
      revlogType = 0;
    } else if (card.type == 3) {
      // Relearning card: Again restarts the lapse; anything else
      // graduates via the FSRS result.
      if (rating == Rating.again) {
        updated = card.copyWith(
          stability: result.stability,
          difficulty: result.difficulty,
          queue: 1,
          due: epochSeconds +
              (_config.lapseRelearningSteps.isEmpty
                  ? 600
                  : _config.lapseRelearningSteps.first.inSeconds),
        );
      } else {
        updated = card.copyWith(
          stability: result.stability,
          difficulty: result.difficulty,
          type: 2,
          queue: 2,
          ivl: result.nextInterval.inDays,
          due: todayAnkiDay + result.nextInterval.inDays,
        );
      }
      revlogType = 2;
    } else {
      // Review card: Again lapses into relearning (FSRS state
      // stored, due = now + first lapse step); anything else
      // stores the FSRS result directly.
      if (rating == Rating.again) {
        updated = card.copyWith(
          stability: result.stability,
          difficulty: result.difficulty,
          type: 3,
          queue: 1,
          due: epochSeconds +
              (_config.lapseRelearningSteps.isEmpty
                  ? 600
                  : _config.lapseRelearningSteps.first.inSeconds),
        );
      } else {
        updated = card.copyWith(
          stability: result.stability,
          difficulty: result.difficulty,
          type: 2,
          queue: 2,
          ivl: result.nextInterval.inDays,
          due: todayAnkiDay + result.nextInterval.inDays,
        );
      }
      revlogType = 1;
    }
    if (card.id != null) {
      // One transaction: a kill between the card update and the
      // revlog insert must never leave a graded card with no
      // revlog (or vice versa).
      await db.transaction(() async {
        await CardRepository(db).update(updated);
        await RevlogRepository(db).insert(
          Revlog(
            id: now.millisecondsSinceEpoch,
            cid: card.id!,
            ease: rating.value,
            ivl: updated.ivl,
            lastIvl: oldIvl,
            type: revlogType,
          ),
        );
      });
    }
    _entries[_index] = entry.copyWith(card: updated);
    _grades.add(GradeRecord(cardId: card.id, rating: rating));
    if (_index + 1 < _entries.length) {
      try {
        await ensureMediaServerRunning(notify: false);
      } catch (_) {
        // Media server check never blocks grading or card advancement.
      }
    }
    _index++;
    _revealed = false;
    _typedAnswer = null;
    notifyListeners();
    // The next card is now showing: autoplay its question-side
    // sounds (a completed session has no next card).
    if (!isComplete) unawaited(autoplayQuestion());
  }
}

/// The review page widget: WebView card area (via an injectable
/// page host) plus native grading chrome.
///
/// [pageHost] is the render seam that makes this widget testable
/// without a live WebView: it receives the current page HTML and
/// the session bridge and returns the card-area widget. Production
/// passes null and gets the webview_flutter host ([_WebViewHost]),
/// which registers the `MemoBridgeChannel` JavaScript channel and
/// maps [Bridge.iosConfig]/[Bridge.androidConfig] to controller
/// settings. iOS file access is NOT mapped from the `allowFileAccess`
/// flag (WKWebView gates file access through read-access URLs);
/// the loopback server base URL is the loading mechanism on both
/// platforms, with explicit file access only on Android.
class ReviewPage extends StatefulWidget {
  const ReviewPage({
    super.key,
    required this.session,
    this.pageHost,
    this.onAudioSettingsTap,
    this.showAppBar = true,
    this.hostVisible,
  });

  final ReviewSession session;

  /// Card-area builder for tests. Null means the real WebView host.
  final Widget Function(BuildContext context, String html, Bridge bridge)?
      pageHost;

  /// Audio-settings entry point. Null shows a note pointing at
  /// 我的→设置 (the loader passes navigation there in-app).
  final VoidCallback? onAudioSettingsTap;

  /// Whether this page renders its own AppBar. False when embedded
  /// as an AppShell tab (the shell already renders the
  /// tab bar); true (default) for pushed routes, where back
  /// navigation needs this page's own bar.
  final bool showAppBar;

  /// Visibility signal for the card-area host (Task 16): when
  /// false, the card area renders a layout-preserving placeholder
  /// and no WebViewHost is built, so a native overlay-window
  /// WebView cannot linger over other tabs or pushed routes.
  /// Null means always visible. Honored only on Linux/Windows,
  /// where overlay-window WebView implementations are used;
  /// texture platforms (Android/iOS/macOS) keep the host mounted
  /// (current behavior, including unsubmitted in-WebView input).
  final ValueNotifier<bool>? hostVisible;

  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> with WidgetsBindingObserver {
  Future<bool>? _pendingCellularConfirm;
  bool _needsResumeRecovery = false;
  DateTime? _inactiveSince;
  bool _resumeRecoveryInFlight = false;
  int _resumeRenderVersion = 0;
  static const Duration _inactiveRecoveryThreshold = Duration(seconds: 10);

  bool get _isVisible => widget.hostVisible?.value ?? true;

  void _maybeAutoplayCurrentQuestion() {
    if (!_isVisible) return;
    final session = widget.session;
    if (session.isComplete || session.revealed) return;
    if (session.hasAutoplayedCurrentQuestion) return;
    unawaited(session.autoplayQuestion());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.hostVisible?.addListener(_onHostVisibleChanged);
    // The widget does NOT manage server lifecycle: the session
    // owner starts the server (open() does) and stops it on
    // session end (close()). Auto-starting here left an in-flight
    // server close at widget-test teardown, and auto-stopping
    // would stop a server the widget does not own. Without a
    // running server the renderer falls back to store-resolved
    // URLs, so the page still renders.
    widget.session.addListener(_onSessionChanged);
    widget.session.setCellularDownloadConfirmer(_confirmCellularDownload);
    // First card showing: autoplay its question-side sounds only
    // when visible (ruling R14). When hosted inside IndexedStack
    // while hidden, _onHostVisibleChanged triggers it on tab entry.
    _maybeAutoplayCurrentQuestion();
  }

  @override
  void didUpdateWidget(ReviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.hostVisible != widget.hostVisible) {
      oldWidget.hostVisible?.removeListener(_onHostVisibleChanged);
      widget.hostVisible?.addListener(_onHostVisibleChanged);
    }
    if (oldWidget.session != widget.session) {
      oldWidget.session.removeListener(_onSessionChanged);
      oldWidget.session.setCellularDownloadConfirmer(null);
      unawaited(oldWidget.session.stopAutoplay());
      _needsResumeRecovery = false;
      _inactiveSince = null;
      widget.session.addListener(_onSessionChanged);
      widget.session.setCellularDownloadConfirmer(_confirmCellularDownload);
      _maybeAutoplayCurrentQuestion();
    } else if (oldWidget.hostVisible != widget.hostVisible) {
      if (_isVisible) {
        _maybeAutoplayCurrentQuestion();
      } else {
        unawaited(widget.session.stopAutoplay());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.hostVisible?.removeListener(_onHostVisibleChanged);
    widget.session.removeListener(_onSessionChanged);
    widget.session.setCellularDownloadConfirmer(null);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        _needsResumeRecovery = true;
        _inactiveSince = null;
      case AppLifecycleState.inactive:
        _inactiveSince ??= DateTime.now();
      case AppLifecycleState.resumed:
        final inactiveSince = _inactiveSince;
        _inactiveSince = null;
        final longInactive = inactiveSince != null &&
            DateTime.now().difference(inactiveSince) >=
                _inactiveRecoveryThreshold;
        if (_needsResumeRecovery || longInactive) {
          if (_isVisible) {
            _needsResumeRecovery = false;
            unawaited(_recoverAfterResume());
          } else {
            _needsResumeRecovery = true;
          }
        }
      case AppLifecycleState.detached:
        break;
    }
  }

  Future<void> _recoverAfterResume() async {
    if (_resumeRecoveryInFlight || !mounted || widget.session.isComplete) {
      return;
    }
    _resumeRecoveryInFlight = true;
    try {
      await widget.session.ensureMediaServerRunning(notify: false);
    } catch (_) {
      // Best-effort: still re-render the WebView below.
    } finally {
      _resumeRecoveryInFlight = false;
    }
    if (!mounted || !_isVisible || widget.session.isComplete) return;
    widget.session.invalidateTranslationInjection();
    setState(() {
      _resumeRenderVersion++;
    });
  }

  Future<bool> _confirmCellularDownload(List<TranslateLanguage> missingModels) {
    if (!mounted) return Future<bool>.value(false);
    final existing = _pendingCellularConfirm;
    if (existing != null) return existing;

    final message = missingModels.length > 1
        ? '当前为蜂窝网络，本次需下载 ${missingModels.length} 个离线翻译模型（单个约 30MB）。Wi-Fi 下下载不花流量，是否继续下载？'
        : '当前为蜂窝网络，离线翻译模型约 30MB。Wi-Fi 下下载不花流量，是否继续下载？';

    final future = showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: AppTheme.card,
            borderRadius: BorderRadius.circular(AppTheme.cardRadius),
            border: Border.all(color: AppTheme.hairline),
            boxShadow: AppTheme.raisedLg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '使用蜂窝网络下载模型',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.ink900,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                message,
                style: const TextStyle(
                  fontSize: 13.5,
                  height: 1.55,
                  color: AppTheme.ink700,
                ),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Pressable(
                    onTap: () => Navigator.of(dialogContext).pop(false),
                    builder: (context, pressed) => Transform.scale(
                      scale: pressed ? 0.97 : 1.0,
                      child: Container(
                        key: const ValueKey('cellular-confirm-cancel'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 9,
                        ),
                        decoration: ShapeDecoration(
                          color: AppTheme.surface,
                          shape: const StadiumBorder(
                            side: BorderSide(color: AppTheme.hairline),
                          ),
                          shadows: pressed
                              ? AppTheme.pressedShadow
                              : AppTheme.pillShadow,
                        ),
                        child: const Text(
                          '取消',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.ink700,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Pressable(
                    onTap: () => Navigator.of(dialogContext).pop(true),
                    builder: (context, pressed) => Transform.scale(
                      scale: pressed ? 0.97 : 1.0,
                      child: Container(
                        key: const ValueKey('cellular-confirm-ok'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 9,
                        ),
                        decoration: ShapeDecoration(
                          gradient: AppTheme.primaryButtonGradient,
                          shape: const StadiumBorder(
                            side: BorderSide(
                              color: AppTheme.primaryButtonBorder,
                            ),
                          ),
                          shadows: pressed
                              ? AppTheme.primaryPressedShadow
                              : AppTheme.primaryButtonShadow,
                        ),
                        child: const Text(
                          '继续下载',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.primaryButtonText,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ).then((value) => value ?? false).whenComplete(() {
      _pendingCellularConfirm = null;
    });

    _pendingCellularConfirm = future;
    return future;
  }

  void _onHostVisibleChanged() {
    if (!mounted) return;
    if (_isVisible) {
      _maybeAutoplayCurrentQuestion();
      if (_needsResumeRecovery) {
        _needsResumeRecovery = false;
        unawaited(_recoverAfterResume());
      }
    } else {
      unawaited(widget.session.stopAutoplay());
    }
    setState(() {});
  }

  void _onSessionChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final remaining = session.entries.length - session.reviewedCount;
    final newRemaining = session.entries
        .skip(session.reviewedCount)
        .where((e) => e.card.type == 0)
        .length;
    final reviewRemaining = remaining - newRemaining;
    final fraction = session.entries.isEmpty
        ? 0.0
        : (session.reviewedCount / session.entries.length).clamp(0.0, 1.0);
    return Scaffold(
      backgroundColor: AppTheme.surface,
      resizeToAvoidBottomInset: true,
      appBar: widget.showAppBar
          // Top-bar exception (2026-11-03): raised above the
          // WebView card below; other native chrome stays flat.
          ? AppBar(
              centerTitle: true,
              backgroundColor: AppTheme.surface,
              foregroundColor: AppTheme.ink900,
              scrolledUnderElevation: 0.0,
              title: Tooltip(
                message: session.deck.name,
                child: Container(
                  key: const ValueKey('deck-pill'),
                  padding:
                      const EdgeInsets.symmetric(vertical: 7, horizontal: 14),
                  decoration: const ShapeDecoration(
                    color: AppTheme.card,
                    shape: StadiumBorder(
                      side: BorderSide(color: AppTheme.hairline),
                    ),
                    shadows: AppTheme.pillShadow,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Text(
                        formatReviewDeckTitle(session.deck.name),
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.ink900,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '待复习 $reviewRemaining · 新卡 $newRemaining',
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.ink500,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ),
              elevation: 4.0,
              actions: [
                IconButton(
                  tooltip: '音频设置',
                  icon: const Icon(Icons.volume_up),
                  onPressed: widget.onAudioSettingsTap ??
                      () {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('音频设置在「我的」页中'),
                          ),
                        );
                      },
                ),
              ],
            )
          : null,
      body: session.isComplete
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('复习完成'),
                  Text('已复习 ${session.reviewedCount} 张'),
                ],
              ),
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: AppProgressBar(
                    key: const ValueKey('review-progress-track'),
                    value: fraction,
                  ),
                ),
                Expanded(
                  child: _animatedCardArea(context, session),
                ),
                if (session.revealed)
                  _GradingBar(
                    // One bar state per card: when the session
                    // advances, the key changes and the submission
                    // latch resets instead of leaking into the next card.
                    key: ValueKey(session.current?.card.id),
                    session: session,
                  )
                else
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                      child: SizedBox(
                        width: double.infinity,
                        child: Pressable(
                          onTap: () => session.reveal(),
                          builder: (context, pressed) => Transform.scale(
                            scale: pressed ? 0.98 : 1.0,
                            child: Container(
                              key: const ValueKey('show-answer-button'),
                              decoration: ShapeDecoration(
                                gradient: AppTheme.primaryButtonGradient,
                                shape: const StadiumBorder(
                                  side: BorderSide(
                                    color: AppTheme.primaryButtonBorder,
                                  ),
                                ),
                                shadows: pressed
                                    ? AppTheme.primaryPressedShadow
                                    : AppTheme.primaryButtonShadow,
                              ),
                              child: const Padding(
                                padding: EdgeInsets.symmetric(
                                  vertical: 15,
                                  horizontal: 24,
                                ),
                                child: Center(
                                  child: Text(
                                    '显示答案',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.primaryButtonText,
                                      letterSpacing: 0.3,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _cardArea(BuildContext context, ReviewSession session) {
    // Overlay-window WebView implementations (Task 16: webkit2gtk
    // on Linux/Windows) render a native window Flutter cannot hide
    // or clip. When the visibility signal says hidden, build no
    // host at all — the empty Expanded child keeps the layout
    // (grading bar / button below) from jumping. Remounting on
    // show rebuilds the host from session state; only unsubmitted
    // in-WebView input is lost. Other platforms ignore the signal
    // (see the hostVisible doc) and keep the host mounted.
    if ((Platform.isLinux || Platform.isWindows) &&
        widget.hostVisible?.value == false) {
      return const SizedBox.expand();
    }
    final html =
        session.revealed ? session.renderAnswer() : session.renderQuestion();
    final host = widget.pageHost;
    if (host != null) return host(context, html, session.bridge);
    final cardKey =
        '${session.current?.card.id ?? session.reviewedCount}-${session.revealed ? 'a' : 'q'}';
    return _WebViewHost(
      html: html,
      bridge: session.bridge,
      baseUri: session.mediaBaseUri,
      cardKey: cardKey,
      isRevealed: session.revealed,
      reloadToken: _resumeRenderVersion,
      mediaExists: session.mediaStore.exists,
      onEnsureMediaServer: () => session.ensureMediaServerRunning(),
      onRecoverMedia: () =>
          session.ensureMediaServerRunning(forceRestart: true),
      translationService: session.translationService,
      beginTranslationInjection: session.beginTranslationInjection,
      canInjectTranslation: session.canInjectTranslationForCurrentCard,
      invalidateTranslationInjection: session.invalidateTranslationInjection,
    );
  }

  Widget _animatedCardArea(BuildContext context, ReviewSession session) {
    // Card switch slide (Task R8): the card area lives in an
    // AnimatedSwitcher keyed by card id, so grading to a new card
    // slides the old card out left and the new card in from the
    // right (~300ms, easeOut). Two instant-swap cases, both
    // deliberate (RUL-8: AnimatedSwitcher does NOT honor
    // disableAnimations on its own):
    // - reduce motion (MediaQuery.disableAnimations): zero duration.
    // - overlay platforms (Linux/Windows) with the real WebView
    //   host: a native overlay window cannot follow a Flutter
    //   transform, so the card swaps instantly. The pageHost check
    //   keeps the slide testable: widget tests run on Linux but
    //   use a Flutter test host, which is not an overlay window.
    // The transition never advances the session: the in-flight
    // guard stays the only double-grade protection.
    final instant = MediaQuery.of(context).disableAnimations ||
        ((Platform.isLinux || Platform.isWindows) &&
            widget.pageHost == null);
    final currentId = session.current?.card.id;
    return AnimatedSwitcher(
      duration:
          instant ? Duration.zero : const Duration(milliseconds: 300),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeOut,
      layoutBuilder: (Widget? currentChild, List<Widget> previousChildren) {
        return Stack(
          fit: StackFit.expand,
          alignment: Alignment.center,
          children: <Widget>[
            ...previousChildren,
            ?currentChild,
          ],
        );
      },
      transitionBuilder: (child, animation) {
        // Outgoing entries run their animation in reverse (1 -> 0):
        // the outgoing tween therefore starts at center (value 1)
        // and ends left (value 0); the incoming tween starts right
        // (value 0) and ends at center (value 1).
        final outgoing = child.key != ValueKey(currentId);
        final tween = outgoing
            ? Tween<Offset>(begin: const Offset(-1, 0), end: Offset.zero)
            : Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero);
        return SlideTransition(
          position: tween.animate(animation),
          child: child,
        );
      },
      child: KeyedSubtree(
        key: ValueKey(currentId),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Container(
            key: const ValueKey('review-card-container'),
            width: double.infinity,
            height: double.infinity,
            decoration: BoxDecoration(
              color: AppTheme.card,
              borderRadius: BorderRadius.circular(AppTheme.cardRadius),
              border: Border.all(color: AppTheme.hairline),
              boxShadow: AppTheme.raisedLg,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.cardRadius - 1),
              child: _cardArea(context, session),
            ),
          ),
        ),
      ),
    );
  }
}

/// Grading bar (Draft E): four equal neumorphic rating buttons
/// with Good emphasized in dark primary gradient. While a grade
/// is in flight (or already submitted for the current card), the
/// whole row fades to 0.48 opacity, ignores pointer events, and
/// disables taps; the session's in-flight guard remains the true
/// double-grade protection. Interval previews sit above each label.
class _GradingBar extends StatefulWidget {
  const _GradingBar({super.key, required this.session});

  final ReviewSession session;

  @override
  State<_GradingBar> createState() => _GradingBarState();
}

class _GradingBarState extends State<_GradingBar> {
  static const _labels = {
    Rating.again: '重来',
    Rating.hard: '困难',
    Rating.good: '良好',
    Rating.easy: '容易',
  };

  bool _submitted = false;

  void _onRate(Rating rating) {
    if (_submitted || widget.session.isGrading) return;
    setState(() => _submitted = true);
    unawaited(
      widget.session.grade(rating).catchError((Object error, StackTrace stack) {
        if (mounted) setState(() => _submitted = false);
        Error.throwWithStackTrace(error, stack);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final previews = widget.session.previews;
    final locked = widget.session.isGrading || _submitted;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Opacity(
          opacity: locked ? 0.48 : 1.0,
          child: IgnorePointer(
            ignoring: locked,
            child: Row(
              children: [
                for (var i = 0; i < Rating.values.length; i++) ...[
                  if (i > 0) const SizedBox(width: 9),
                  Expanded(
                    child: _RateButton(
                      rating: Rating.values[i],
                      label: _labels[Rating.values[i]]!,
                      preview: previews[Rating.values[i]] ?? '',
                      emphasized: Rating.values[i] == Rating.good,
                      onPressed:
                          locked ? null : () => _onRate(Rating.values[i]),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RateButton extends StatelessWidget {
  const _RateButton({
    required this.rating,
    required this.label,
    required this.preview,
    required this.emphasized,
    required this.onPressed,
  });

  final Rating rating;
  final String label;
  final String preview;
  final bool emphasized;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onPressed,
      builder: (context, pressed) => Transform.scale(
        scale: pressed ? 0.96 : 1.0,
        child: Container(
          key: ValueKey('rate-${rating.name}'),
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: emphasized
                  ? AppTheme.primaryButtonBorder
                  : AppTheme.hairline,
            ),
            gradient: emphasized
                ? AppTheme.primaryButtonGradient
                : const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [AppTheme.elevated, AppTheme.card],
                  ),
            boxShadow: emphasized
                ? (pressed
                    ? AppTheme.primaryPressedShadow
                    : AppTheme.primaryButtonShadow)
                : (pressed ? AppTheme.pressedShadow : AppTheme.raisedSm),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                preview,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: emphasized
                      ? AppTheme.primaryButtonText
                      : AppTheme.ink500,
                ),
              ),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  color: emphasized
                      ? AppTheme.primaryButtonText
                      : AppTheme.ink900,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Production card-area host: a webview_flutter WebView that loads
/// the rendered page with the loopback server as base URL.
class _WebViewHost extends StatefulWidget {
  const _WebViewHost({
    required this.html,
    required this.bridge,
    required this.baseUri,
    required this.cardKey,
    required this.isRevealed,
    required this.reloadToken,
    this.mediaExists,
    this.onEnsureMediaServer,
    this.onRecoverMedia,
    this.translationService,
    this.beginTranslationInjection,
    this.canInjectTranslation,
    this.invalidateTranslationInjection,
  });

  final String html;
  final Bridge bridge;
  final Uri? baseUri;
  final String cardKey;
  final bool isRevealed;
  final int reloadToken;
  final bool Function(String filename)? mediaExists;
  final Future<bool> Function()? onEnsureMediaServer;
  final Future<bool> Function()? onRecoverMedia;
  final TranslationService? translationService;
  final String? Function({required void Function(String js) onPushScript})?
      beginTranslationInjection;
  final Future<bool> Function()? canInjectTranslation;
  final VoidCallback? invalidateTranslationInjection;

  @override
  State<_WebViewHost> createState() => _WebViewHostState();
}

class _WebViewHostState extends State<_WebViewHost> {
  static const int _maxMediaRecoveryAttempts = 2;
  static const int _maxWebViewRecoveryAttempts = 3;

  // Null when no WebView platform implementation exists (e.g.
  // Linux desktop builds): creation below catches that failure
  // and build() renders the friendly fallback card instead of
  // letting the platform assertion red-screen the review page.
  WebViewController? _controller;
  int _loadGeneration = 0;
  int _mediaRecoveryAttempts = 0;
  bool _mediaRecoveryInFlight = false;
  int _webViewRecoveryAttempts = 0;
  bool _webViewRecoveryInFlight = false;
  bool _recreatedControllerForCurrentLoad = false;
  String? _draftInput;
  double? _scrollY;
  Timer? _recoveryTimer;
  bool _translationInjected = false;
  int? _injectedLoadGeneration;
  TranslateLanguage? _injectedTargetLanguage;

  @override
  void initState() {
    super.initState();
    widget.translationService?.settingsStore
        .addListener(_onTargetLanguageChanged);
    widget.translationService?.addListener(_onTranslationServiceChanged);
    _controller = _createController();
    _load();
  }

  WebViewController? _createController() {
    // Platform-branch autoplay configuration (brief Step 3; NOT a
    // 1:1 flag mapping — see the class doc):
    // - iOS: creation params with an empty
    //   mediaTypesRequiringUserAction set (WKWebView then requires
    //   no user action for any media) plus inline playback.
    // - Android: default creation params plus the explicit
    //   setMediaPlaybackRequiresUserGesture(false) call, which
    //   exists only on AndroidWebViewController.
    try {
      final params = Platform.isIOS
          ? WebKitWebViewControllerCreationParams(
              allowsInlineMediaPlayback: true,
              mediaTypesRequiringUserAction: const {},
            )
          : const PlatformWebViewControllerCreationParams();
      final controller =
          WebViewController.fromPlatformCreationParams(params)
            ..setJavaScriptMode(JavaScriptMode.unrestricted)
            ..setBackgroundColor(AppTheme.card)
            ..setNavigationDelegate(
              NavigationDelegate(
                onPageFinished: (_) => _onPageFinished(),
                onWebResourceError: _onWebResourceError,
              ),
            )
            ..addJavaScriptChannel(
              'MemoBridgeChannel',
              onMessageReceived: (message) async {
                try {
                  final decoded = jsonDecode(message.message);
                  if (decoded is Map<String, Object?>) {
                    await widget.bridge.request(decoded);
                  }
                } catch (_) {
                  // Malformed page messages never break the session.
                }
              },
            )
            ..addJavaScriptChannel(
              'MemoHostChannel',
              onMessageReceived: (message) {
                _handleHostMessage(message.message);
              },
            );
      final platform = controller.platform;
      if (platform is AndroidWebViewController) {
        unawaited(platform.setMediaPlaybackRequiresUserGesture(false));
        unawaited(platform.setUseWideViewPort(true));
        unawaited(controller.enableZoom(false));
      }
      return controller;
    } catch (_) {
      // No platform implementation (or a stub that refuses
      // creation): _controller stays null and build() shows the
      // fallback card. Raw exception text never reaches the screen.
      return null;
    }
  }

  @override
  void didUpdateWidget(_WebViewHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.translationService != widget.translationService) {
      oldWidget.translationService?.settingsStore
          .removeListener(_onTargetLanguageChanged);
      oldWidget.translationService?.removeListener(_onTranslationServiceChanged);
      widget.translationService?.settingsStore
          .addListener(_onTargetLanguageChanged);
      widget.translationService?.addListener(_onTranslationServiceChanged);
    }
    if (oldWidget.cardKey != widget.cardKey) {
      _draftInput = null;
      _scrollY = null;
      _mediaRecoveryAttempts = 0;
      _webViewRecoveryAttempts = 0;
      _recreatedControllerForCurrentLoad = false;
      _recoveryTimer?.cancel();
      _webViewRecoveryInFlight = false;
    } else if (oldWidget.reloadToken != widget.reloadToken) {
      _mediaRecoveryAttempts = 0;
      _webViewRecoveryAttempts = 0;
      _recreatedControllerForCurrentLoad = false;
      _recoveryTimer?.cancel();
      _webViewRecoveryInFlight = false;
    }
    if (oldWidget.html != widget.html ||
        oldWidget.baseUri != widget.baseUri ||
        oldWidget.reloadToken != widget.reloadToken) {
      _load();
    }
  }

  @override
  void dispose() {
    _recoveryTimer?.cancel();
    widget.translationService?.settingsStore
        .removeListener(_onTargetLanguageChanged);
    widget.translationService?.removeListener(_onTranslationServiceChanged);
    super.dispose();
  }

  void _onTargetLanguageChanged() {
    if (!mounted) return;
    unawaited(_injectTranslation());
  }

  void _onTranslationServiceChanged() {
    if (!mounted) return;
    unawaited(_injectTranslation());
  }

  void _onPageFinished() {
    if (!mounted || _controller == null) return;
    _translationInjected = false;
    _injectedLoadGeneration = null;
    _injectedTargetLanguage = null;
    _installHostRuntime();
    unawaited(_injectTranslation());
  }

  void _onWebResourceError(WebResourceError error) {
    if (!mounted) return;
    // Ignore cancelled navigations (e.g. fast card flip replacing an in-flight load).
    if (error.errorCode == -999) return;
    final terminated =
        error.errorType == WebResourceErrorType.webContentProcessTerminated;
    if (!terminated && error.isForMainFrame != true) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle == AppLifecycleState.paused ||
        lifecycle == AppLifecycleState.hidden) {
      // Avoid reloading while backgrounded (iOS may kill the new
      // WebContent process again); ReviewPage triggers resume recovery.
      return;
    }
    _scheduleWebViewRecovery();
  }

  void _scheduleWebViewRecovery() {
    if (_webViewRecoveryInFlight ||
        _webViewRecoveryAttempts >= _maxWebViewRecoveryAttempts) {
      return;
    }
    _webViewRecoveryInFlight = true;
    _webViewRecoveryAttempts++;
    _recoveryTimer?.cancel();
    _recoveryTimer = Timer(const Duration(milliseconds: 50), () {
      unawaited(_runWebViewRecovery());
    });
  }

  Future<void> _runWebViewRecovery() async {
    final loadGenBefore = _loadGeneration;
    try {
      try {
        await (widget.onEnsureMediaServer?.call() ?? Future<bool>.value(false));
      } catch (_) {
        // Still reload the WebView even if health check threw.
      }
      if (!mounted) return;
      if (_loadGeneration == loadGenBefore) {
        _load();
      }
    } finally {
      _webViewRecoveryInFlight = false;
    }
  }

  void _handleHostMessage(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return;
      switch (decoded['type']) {
        case 'draftInput':
          final value = decoded['value'];
          if (!widget.isRevealed && value is String) {
            _draftInput = value;
          }
        case 'scroll':
          final y = decoded['y'];
          if (y is num && y.isFinite) {
            _scrollY = y.toDouble();
          }
        case 'mediaError':
          final src = decoded['src'];
          if (src is String) {
            unawaited(_handleMediaError(src));
          }
      }
    } catch (_) {
      // Malformed host messages never break the session.
    }
  }

  static String? _extractLocalMediaFilename(String rawSrc) {
    final trimmed = rawSrc.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('data:') || trimmed.startsWith('blob:')) return null;
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null) return null;
    if (parsed.hasScheme) {
      final scheme = parsed.scheme.toLowerCase();
      if (scheme == 'http' || scheme == 'https') {
        final host = parsed.host.toLowerCase();
        if (host != '127.0.0.1' && host != 'localhost' && host != '::1') {
          return null;
        }
      } else if (scheme != 'file') {
        return null;
      }
    }
    final segments = parsed.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;
    try {
      return Uri.decodeComponent(segments.last);
    } catch (_) {
      return segments.last;
    }
  }

  Future<void> _handleMediaError(String rawSrc) async {
    final filename = _extractLocalMediaFilename(rawSrc);
    if (filename == null) return;
    final exists = widget.mediaExists?.call(filename) ?? false;
    if (!exists) return;
    if (_mediaRecoveryInFlight ||
        _mediaRecoveryAttempts >= _maxMediaRecoveryAttempts) {
      return;
    }
    _mediaRecoveryInFlight = true;
    _mediaRecoveryAttempts++;
    final loadGenBefore = _loadGeneration;
    try {
      final restarted =
          await (widget.onRecoverMedia?.call() ?? Future<bool>.value(false));
      if (!mounted) return;
      if (!restarted || _loadGeneration == loadGenBefore) {
        _load();
      }
    } catch (_) {
      if (mounted && _loadGeneration == loadGenBefore) {
        _load();
      }
    } finally {
      _mediaRecoveryInFlight = false;
    }
  }

  void _installHostRuntime() {
    final draftJson =
        (!widget.isRevealed && _draftInput != null) ? jsonEncode(_draftInput) : 'null';
    final scrollY = (_scrollY != null && _scrollY! > 0) ? _scrollY! : 0.0;
    final js = '''
(function(){
  function postHost(msg){
    try{
      if(window.MemoHostChannel){window.MemoHostChannel.postMessage(JSON.stringify(msg));}
    }catch(_){}
  }
  var savedDraft=$draftJson;
  if(savedDraft!==null){
    var input=document.querySelector('input.memo-type');
    if(input&&input.value!==savedDraft){input.value=savedDraft;}
  }
  var savedScroll=$scrollY;
  if(savedScroll>0){
    try{window.scrollTo(0,savedScroll);}catch(_){}
  }
  if(!window.__mjHostRuntime){
    window.__mjHostRuntime=true;
    var reported=Object.create(null);
    function reportImgError(img){
      if(!img||img.tagName!=='IMG')return;
      var src=img.getAttribute('src')||img.currentSrc||'';
      if(!src||reported[src])return;
      reported[src]=true;
      postHost({type:'mediaError',src:src});
    }
    document.addEventListener('error',function(e){
      var t=e&&e.target;
      if(t&&t.tagName==='IMG'){reportImgError(t);}
    },true);
    document.addEventListener('input',function(e){
      var t=e&&e.target;
      if(t&&t.classList&&t.classList.contains('memo-type')){
        postHost({type:'draftInput',value:String(t.value||'')});
      }
    },true);
    var scrollTimer=null;
    window.addEventListener('scroll',function(){
      if(scrollTimer)return;
      scrollTimer=setTimeout(function(){
        scrollTimer=null;
        var y=window.scrollY||window.pageYOffset||0;
        postHost({type:'scroll',y:y});
      },150);
    },{passive:true});
    var imgs=document.querySelectorAll('img');
    for(var i=0;i<imgs.length;i++){
      if(imgs[i].complete&&imgs[i].naturalWidth===0){reportImgError(imgs[i]);}
    }
  }
})();
''';
    _runJsSafely(js);
  }

  Future<void> _injectTranslation() async {
    final service = widget.translationService;
    if (service == null || !mounted || _controller == null) return;
    final gen = _loadGeneration;
    final available = await service.ensureAvailabilityChecked();
    if (!mounted || _controller == null || gen != _loadGeneration) return;
    final canInject = available &&
        await (widget.canInjectTranslation?.call() ?? Future<bool>.value(true));
    if (!mounted || _controller == null || gen != _loadGeneration) return;
    if (!canInject) {
      _translationInjected = false;
      _injectedLoadGeneration = null;
      _injectedTargetLanguage = null;
      widget.invalidateTranslationInjection?.call();
      _runJsSafely(Harmonization.cleanupTranslationScript());
      return;
    }
    final currentTarget = service.settingsStore.settings.targetLanguage;
    if (_translationInjected &&
        _injectedLoadGeneration == gen &&
        _injectedTargetLanguage == currentTarget) {
      return;
    }
    final script = widget.beginTranslationInjection?.call(
      onPushScript: _runJsSafely,
    );
    if (!mounted || gen != _loadGeneration) return;
    if (script != null) {
      _translationInjected = true;
      _injectedLoadGeneration = gen;
      _injectedTargetLanguage = currentTarget;
      _runJsSafely(script);
    } else {
      _translationInjected = false;
      _injectedLoadGeneration = null;
      _injectedTargetLanguage = null;
      _runJsSafely(Harmonization.cleanupTranslationScript());
    }
  }

  void _runJsSafely(String js) {
    final controller = _controller;
    if (controller == null || !mounted) return;
    unawaited(controller.runJavaScript(js).catchError((Object _) {}));
  }

  void _load() {
    // Loopback base URL on both platforms: it is the read-access
    // mechanism on iOS (no allowFileAccess flag is mapped there)
    // and the uniform media base on Android.
    final controller = _controller;
    if (controller == null) return;
    _translationInjected = false;
    _injectedLoadGeneration = null;
    _injectedTargetLanguage = null;
    final gen = ++_loadGeneration;
    unawaited(
      controller
          .loadHtmlString(
            widget.html,
            baseUrl: widget.baseUri?.toString(),
          )
          .catchError((Object _) {
            if (!mounted ||
                gen != _loadGeneration ||
                _recreatedControllerForCurrentLoad) {
              return;
            }
            _recreatedControllerForCurrentLoad = true;
            final fresh = _createController();
            if (fresh == null || !mounted) return;
            setState(() {
              _controller = fresh;
            });
            unawaited(
              fresh
                  .loadHtmlString(
                    widget.html,
                    baseUrl: widget.baseUri?.toString(),
                  )
                  .catchError((Object _) {}),
            );
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return const _WebViewUnavailableCard();
    return WebViewWidget(controller: controller);
  }
}

/// Card-area fallback for platforms with no WebView implementation
/// (Linux desktop builds ship none): same white-card language as
/// Task 12's LoadErrorCard, but deliberately WITHOUT a retry button
/// — a missing implementation is not a transient failure, so retry
/// would be meaningless. Raw exception text never reaches the screen.
class _WebViewUnavailableCard extends StatelessWidget {
  const _WebViewUnavailableCard();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('当前平台暂不支持卡片预览'),
            SizedBox(height: 8),
            Text('此平台没有可用的 WebView 实现，卡片内容无法加载。'),
          ],
        ),
      ),
    );
  }
}

/// Loads the first deck's review session from the app documents
/// directory (ruling R11's session-owner wiring) and shows it.
/// Shows a loading spinner, an error, or an empty-deck note when
/// there is nothing to review.
class ReviewSessionLoader extends StatefulWidget {
  const ReviewSessionLoader({
    super.key,
    this.pageHost,
    this.settingsStore,
    this.showAppBar = true,
    this.refreshSignal,
    this.hostVisible,
    this.translationSettingsStore,
    this.translationService,
  });

  final Widget Function(BuildContext context, String html, Bridge bridge)?
      pageHost;

  /// Shared live audio settings (the same store the 我的 tab's
  /// settings page edits). Null means default settings.
  final AudioSettingsStore? settingsStore;

  /// Forwarded to [ReviewPage]: false when this loader IS the
  /// 复习 tab body (the shell renders the tab bar).
  final bool showAppBar;

  /// When this notifies (Task 11: after an import), the loader
  /// re-opens from the store — the tab shell keeps pages alive
  /// in an IndexedStack, so without this a newly imported deck
  /// would not appear until an app restart.
  final Listenable? refreshSignal;

  /// Visibility signal forwarded to [ReviewPage] (Task 16): the
  /// tab shell (W1) drives it, and the audio-settings push below
  /// (W2) toggles it. Null means always visible.
  final ValueNotifier<bool>? hostVisible;

  final TranslationSettingsStore? translationSettingsStore;
  final TranslationService? translationService;

  @override
  State<ReviewSessionLoader> createState() => _ReviewSessionLoaderState();
}

class _ReviewSessionLoaderState extends State<ReviewSessionLoader> {
  late Future<ReviewSession?> _future;
  ReviewSession? _session;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _future = _track(_open());
    widget.refreshSignal?.addListener(_refresh);
  }

  /// Tracks a freshly opened session the way initState does, so a
  /// refresh reuses the same dispose/leak rules.
  Future<ReviewSession?> _track(Future<ReviewSession?> opened) {
    return opened.then((session) {
      // A pop during the load window must not leak the session:
      // a session arriving after dispose is closed immediately.
      if (_disposed) {
        if (session != null) unawaited(session.close());
      } else {
        _session = session;
      }
      return session;
    });
  }

  void _refresh() {
    if (!mounted) return;
    // Close the previous session before replacing it: it owns a
    // running media server and an open database.
    unawaited(_session?.close());
    _session = null;
    setState(() {
      _future = _track(_open());
    });
  }

  Future<ReviewSession?> _open() async {
    final dir = await getApplicationDocumentsDirectory();
    final base = Directory('${dir.path}/memojourney');
    return ReviewSession.openFirstDeck(
      dbPath: '${base.path}/collection.db',
      mediaDirectory: Directory('${base.path}/media'),
      settingsStore: widget.settingsStore,
      translationService: widget.translationService,
    );
  }

  @override
  void dispose() {
    // Full cleanup for a loader-owned session: stop the server and
    // close the database it opened. The flag above covers the
    // session that arrives after this dispose runs.
    _disposed = true;
    widget.refreshSignal?.removeListener(_refresh);
    unawaited(_session?.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ReviewSession?>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(child: Text('加载失败：${snapshot.error}'));
        }
        final session = snapshot.data;
        if (session == null) {
          return const Center(child: Text('暂无卡组，请先导入'));
        }
        final settingsStore = widget.settingsStore;
        return ReviewPage(
          session: session,
          pageHost: widget.pageHost,
          showAppBar: widget.showAppBar,
          hostVisible: widget.hostVisible,
          onAudioSettingsTap: settingsStore == null
              ? null
              : () {
                  // Task 16 (W2): hide the overlay host before
                  // pushing a route above it; restore on pop.
                  // No-op when no signal is wired.
                  final signal = widget.hostVisible;
                  if (signal != null) signal.value = false;
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => SettingsPage(
                        settingsStore: settingsStore,
                        missingCounts: session.audioService.missingCounts,
                        translationSettingsStore:
                            widget.translationSettingsStore,
                        translationService: widget.translationService,
                      ),
                    ),
                  ).then((_) {
                    if (mounted && signal != null) signal.value = true;
                  });
                },
        );
      },
    );
  }
}
