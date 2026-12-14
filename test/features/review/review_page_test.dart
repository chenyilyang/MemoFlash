import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:memojourney/audio/audio_service.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/models.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/features/review/review_page.dart';
import 'package:memojourney/features/settings/settings_page.dart';
import 'package:memojourney/import/apkg_importer.dart';
import 'package:memojourney/media/media_store.dart';
import 'package:memojourney/render/bridge.dart';
import 'package:memojourney/scheduling/fsrs6.dart';
import 'package:memojourney/theme/app_progress_bar.dart';
import 'package:memojourney/theme/app_theme.dart';
import 'package:memojourney/theme/pressable.dart';
import 'package:memojourney/translation/network_status.dart';
import 'package:memojourney/translation/translation_backend.dart';
import 'package:memojourney/translation/translation_cache.dart';
import 'package:memojourney/translation/translation_service.dart';
import 'package:memojourney/translation/translation_settings.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:webview_flutter/webview_flutter.dart';
// ignore: depend_on_referenced_packages
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

/// Test page host: renders the page HTML as text instead of a real
/// WebView (no platform views under `flutter test`). The production
/// host is the webview_flutter widget; see the report.
Widget testHost(BuildContext context, String html, Bridge bridge) {
  return SingleChildScrollView(child: Text(html));
}

NoteType typeNoteType() => NoteType(
      id: 1000,
      name: 'Basic',
      qfmt: '{{type:Word}}',
      // No {{type:}} on the answer side: no template comparison
      // renders (ruling R4 fixture rule).
      afmt: '{{Word}} — {{Meaning}}',
      css: '',
      fieldNames: const ['Word', 'Meaning'],
    );

NoteType plainNoteType() => NoteType(
      id: 1000,
      name: 'Basic',
      qfmt: '{{Word}}',
      afmt: '{{Word}} — {{Meaning}}',
      css: '',
      fieldNames: const ['Word', 'Meaning'],
    );

Note testNote() => Note(id: 1, mid: 1, flds: 'afraid\x1f害怕');

/// Fake playback backend: records play requests instead of
/// producing sound (mirrors the Task 8 audio test fake; test
/// files do not import each other, so the small fake is
/// duplicated here).
class FakePlayer implements AudioPlayerBackend {
  final List<Uri> played = [];
  int stopCount = 0;
  Completer<void>? pendingWait;

  @override
  Future<void> play(Uri uri) async {
    played.add(uri);
  }

  @override
  Future<void> playAndWait(Uri uri) async {
    played.add(uri);
    final wait = pendingWait;
    if (wait != null) {
      await wait.future;
    }
  }

  @override
  Future<void> stop() async {
    stopCount++;
    final wait = pendingWait;
    if (wait != null && !wait.isCompleted) {
      wait.complete();
    }
  }

  @override
  Future<void> dispose() async {}
}

/// Sound fixtures (ruling R14): the Word field carries a
/// question-side sound, the Meaning field an answer-side sound.
/// The answer template also renders the Word field, so the
/// question sound must NOT replay on reveal.
NoteType soundNoteType() => NoteType(
      id: 1000,
      name: 'Basic',
      qfmt: '{{Word}}',
      afmt: '{{Word}} — {{Meaning}}',
      css: '',
      fieldNames: const ['Word', 'Meaning'],
    );

Note soundNote() => Note(
      id: 1,
      mid: 1,
      flds: 'afraid [sound:word.mp3]\x1f害怕 [sound:example.mp3]',
    );

Note soundNote2() => Note(
      id: 2,
      mid: 1,
      flds: 'brave [sound:word2.mp3]\x1f勇敢',
    );

/// Flushes the microtask/event queue so unawaited autoplay work
/// triggered by reveal()/grade() has run before asserting.
Future<void> flushMicrotasks() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Reference card from the Task 5 vector: S = 1.0, D = 5.0,
/// ivl = 1, reviewed when due, so Good previews 4 days.
Card refCard() => const Card(
      id: 1,
      nid: 1,
      did: 1,
      ord: 0,
      due: 1,
      ivl: 1,
      type: 2,
      queue: 2,
      stability: 1.0,
      difficulty: 5.0,
    );

Future<ReviewSession> buildSession({
  required Card card,
  required Note note,
  required NoteType noteType,
  required Directory mediaDir,
  DeckConfig? config,
  bool insertFixtures = false,
  int? collectionCrt,
}) async {
  final db = AnkiDatabase(InMemoryDatabaseBackend());
  if (insertFixtures) {
    await NoteRepository(db).insert(note);
    await NoteTypeRepository(db).insert(noteType);
    await CardRepository(db).insert(card);
  }
  final session = ReviewSession(
    db: db,
    deck: Deck(id: 1, name: 'Test'),
    entries: [ReviewEntry(card: card, note: note, noteType: noteType)],
    mediaStore: MediaStore(directory: mediaDir),
    config: config,
    collectionCrt: collectionCrt,
  );
  addTearDown(() async {
    await session.close();
  });
  return session;
}

/// Builds a single-entry session over the sound fixtures with a
/// fake playback backend, so autoplay can be observed. Writes
/// [files] into [mediaDir] (directory-mode store resolves real
/// files); any referenced file not written renders as missing.
Future<(ReviewSession, FakePlayer)> buildSoundSession({
  required Directory mediaDir,
  AudioSettings settings = const AudioSettings(),
  List<String> files = const ['word.mp3', 'example.mp3', 'word2.mp3'],
}) async {
  for (final name in files) {
    await File('${mediaDir.path}/$name').writeAsString('');
  }
  final player = FakePlayer();
  final settingsStore = AudioSettingsStore()..update(settings);
  final store = MediaStore(directory: mediaDir);
  final session = ReviewSession(
    db: AnkiDatabase(InMemoryDatabaseBackend()),
    deck: Deck(id: 1, name: 'Test'),
    entries: [
      ReviewEntry(
        card: refCard(),
        note: soundNote(),
        noteType: soundNoteType(),
      ),
    ],
    mediaStore: store,
    audioService: AudioService(
      store: store,
      player: player,
      settingsStore: settingsStore,
    ),
  );
  addTearDown(() async {
    await session.close();
  });
  return (session, player);
}

/// Test-only session (Task R3) whose grade() records without
/// advancing: the real grade completes inside tap+pump
/// (probe-verified: after tap + single pump the session is already
/// complete and the grading bar is gone), so the segmented-row test
/// observes the bar against this stub while the real grade flow
/// stays covered by the existing grading tests below.
class _RecordingSession extends ReviewSession {
  _RecordingSession({
    required super.db,
    required super.deck,
    required super.entries,
    required super.mediaStore,
  });

  final List<Rating> graded = [];

  /// Test seam for the in-flight state: the page disables the bar
  /// while [isGrading] is true.
  bool gradingOverride = false;

  @override
  bool get isGrading => gradingOverride;

  @override
  Future<void> grade(Rating rating) async {
    graded.add(rating);
  }
}

Future<_RecordingSession> _buildRecordingSession({
  required Directory mediaDir,
}) async {
  final db = AnkiDatabase(InMemoryDatabaseBackend());
  await NoteRepository(db).insert(testNote());
  await NoteTypeRepository(db).insert(plainNoteType());
  await CardRepository(db).insert(refCard());
  final session = _RecordingSession(
    db: db,
    deck: Deck(id: 1, name: 'Test'),
    entries: [
      ReviewEntry(
          card: refCard(), note: testNote(), noteType: plainNoteType()),
    ],
    mediaStore: MediaStore(directory: mediaDir),
  );
  addTearDown(() async {
    await session.close();
  });
  return session;
}

/// Pumps the review page with the answer shown and returns the
/// recording session. (Setup only — the R3 sketch's sync helper is
/// unimplementable as written because session setup is async; the
/// test's assertions below are the sketch's verbatim.)
Future<_RecordingSession> _pumpReviewPageWithAnswerShown(
    WidgetTester tester, Directory mediaDir) async {
  final session = await _buildRecordingSession(mediaDir: mediaDir);
  await tester.pumpWidget(
    MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('显示答案'));
  await tester.pumpAndSettle();
  return session;
}

/// Two-card live session (Task R8): card 1 renders 'card 1', card 2
/// renders 'card 2' on the question side, so advancing is observable
/// through the test host's raw HTML text.
Future<ReviewSession> _buildTwoCardSession({
  required Directory mediaDir,
}) async {
  final db = AnkiDatabase(InMemoryDatabaseBackend());
  final note1 = Note(id: 1, mid: 1, flds: 'card 1\x1fmeaning 1');
  final note2 = Note(id: 2, mid: 1, flds: 'card 2\x1fmeaning 2');
  await NoteRepository(db).insert(note1);
  await NoteRepository(db).insert(note2);
  await NoteTypeRepository(db).insert(plainNoteType());
  const card1 = Card(
    id: 1,
    nid: 1,
    did: 1,
    ord: 0,
    due: 1,
    ivl: 1,
    type: 2,
    queue: 2,
    stability: 1.0,
    difficulty: 5.0,
  );
  const card2 = Card(
    id: 2,
    nid: 2,
    did: 1,
    ord: 0,
    due: 1,
    ivl: 1,
    type: 2,
    queue: 2,
    stability: 1.0,
    difficulty: 5.0,
  );
  await CardRepository(db).insert(card1);
  await CardRepository(db).insert(card2);
  final session = ReviewSession(
    db: db,
    deck: Deck(id: 1, name: 'Test'),
    entries: [
      ReviewEntry(card: card1, note: note1, noteType: plainNoteType()),
      ReviewEntry(card: card2, note: note2, noteType: plainNoteType()),
    ],
    mediaStore: MediaStore(directory: mediaDir),
  );
  addTearDown(() async {
    await session.close();
  });
  return session;
}

/// SlideTransitions of the card switcher ONLY. The page route itself
/// contributes SlideTransitions, so an unscoped byType finder is
/// polluted — RED proved it (4 route transitions pre-implementation).
/// Pre-implementation (no switcher) this finds nothing, which is the
/// correct RED reason for the slide tests.
Finder _cardSlideTransitions() => find.descendant(
      of: find.byType(AnimatedSwitcher),
      matching: find.byType(SlideTransition),
    );

/// Pumps the two-card page with card 1's answer shown (grading bar
/// visible) and returns the live session.
Future<ReviewSession> _pumpTwoCardsAnswerShown(
    WidgetTester tester, Directory mediaDir) async {
  final session = await _buildTwoCardSession(mediaDir: mediaDir);
  await tester.pumpWidget(
    MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('显示答案'));
  await tester.pumpAndSettle();
  return session;
}

void main() {
  late Directory mediaDir;

  setUp(() async {
    mediaDir = await Directory.systemTemp.createTemp('memo-review-');
  });

  tearDown(() async {
    if (await mediaDir.exists()) {
      await mediaDir.delete(recursive: true);
    }
  });

  testWidgets('type field renders input card, otherwise flip card',
      (tester) async {
    // Adapted per ruling R13: template-led rendering puts the
    // input inside the WebView HTML, not a native TextField. The
    // assertion is on the rendered HTML / controller state.
    final typeSession = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: typeNoteType(),
      mediaDir: mediaDir,
    );
    expect(typeSession.isInputCard, isTrue);
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: typeSession, pageHost: testHost)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('class="memo-type"'), findsOneWidget);

    final plainSession = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
    );
    expect(plainSession.isInputCard, isFalse);
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: plainSession, pageHost: testHost)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('class="memo-type"'), findsNothing);
  });

  testWidgets('top bar carries elevation (top-bar exception)',
      (tester) async {
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
    );
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
    );
    await tester.pumpAndSettle();
    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.elevation, 4.0);
  });

  testWidgets('grading shows interval previews', (tester) async {
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示答案'));
    await tester.pumpAndSettle();
    expect(find.textContaining('4 天'), findsOneWidget);
    expect(find.textContaining('10 分钟'), findsOneWidget);
  });

  testWidgets('grading is four neumorphic buttons with Good emphasized',
      (tester) async {
    final session =
        await _pumpReviewPageWithAnswerShown(tester, mediaDir);
    expect(find.byType(SegmentedButton), findsNothing);
    expect(find.text('重来'), findsOneWidget);
    expect(find.text('困难'), findsOneWidget);
    expect(find.text('良好'), findsOneWidget);
    expect(find.text('容易'), findsOneWidget);

    final goodContainer =
        tester.widget<Container>(find.byKey(const ValueKey('rate-good')));
    expect(goodContainer.decoration, isA<BoxDecoration>());
    final goodDecoration = goodContainer.decoration! as BoxDecoration;
    expect(goodDecoration.gradient, AppTheme.primaryButtonGradient);
    final goodLabel = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('rate-good')),
        matching: find.text('良好'),
      ),
    );
    expect(goodLabel.style?.color, AppTheme.primaryButtonText);

    final againContainer =
        tester.widget<Container>(find.byKey(const ValueKey('rate-again')));
    expect(againContainer.decoration, isA<BoxDecoration>());
    final againDecoration = againContainer.decoration! as BoxDecoration;
    expect(againDecoration.gradient, isNot(AppTheme.primaryButtonGradient));
    expect(againDecoration.boxShadow, AppTheme.raisedSm);

    await tester.tap(find.text('良好'));
    await tester.pump();
    expect(session.graded, [Rating.good]);
  });

  testWidgets('grading bar locks and fades while a grade is in flight',
      (tester) async {
    final session =
        await _pumpReviewPageWithAnswerShown(tester, mediaDir);
    session.gradingOverride = true;
    session.notifyListeners();
    await tester.pump();

    final opacity = tester.widget<Opacity>(
      find.ancestor(
        of: find.text('良好'),
        matching: find.byType(Opacity),
      ),
    );
    expect(opacity.opacity, 0.48);

    final pressable = tester.widget<Pressable>(
      find.ancestor(
        of: find.text('良好'),
        matching: find.byType(Pressable),
      ),
    );
    expect(pressable.onTap, isNull);

    await tester.tap(find.text('良好'));
    await tester.pump();
    expect(session.graded, isEmpty);
  });

  testWidgets('deck capsule is a StadiumBorder pill in the AppBar and excludes new cards from 待复习', (tester) async {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    final session = ReviewSession(
      db: db,
      deck: Deck(id: 1, name: 'Test'),
      entries: [
        ReviewEntry(card: refCard(), note: testNote(), noteType: plainNoteType()),
        ReviewEntry(
          card: const Card(
            id: 2,
            nid: 1,
            did: 1,
            ord: 0,
            due: 0,
            ivl: 0,
            type: 0,
            queue: 0,
          ),
          note: testNote(),
          noteType: plainNoteType(),
        ),
      ],
      mediaStore: MediaStore(directory: mediaDir),
    );
    addTearDown(() async => session.close());
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
    );
    await tester.pumpAndSettle();

    final pillFinder = find.byKey(const ValueKey('deck-pill'));
    expect(pillFinder, findsOneWidget);
    final pill = tester.widget<Container>(pillFinder);
    expect(pill.decoration, isA<ShapeDecoration>());
    final decoration = pill.decoration! as ShapeDecoration;
    expect(
      decoration.shape,
      const StadiumBorder(side: BorderSide(color: AppTheme.hairline)),
    );
    expect(decoration.shadows, AppTheme.pillShadow);
    expect(
      find.descendant(of: pillFinder, matching: find.text('Test')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: pillFinder, matching: find.text('待复习 1 · 新卡 1')),
      findsOneWidget,
    );
  });

  testWidgets('progress bar uses shared AppProgressBar with minFillWidth >= 8 on tiny ratio',
      (tester) async {
    final session = await _buildTwoCardSession(mediaDir: mediaDir);
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
    );
    await tester.pumpAndSettle();

    final trackFinder = find.byKey(const ValueKey('review-progress-track'));
    final barBefore = tester.widget<AppProgressBar>(trackFinder);
    expect(barBefore.value, 0.0);
    expect(barBefore.minFillWidth, 8.0);

    await tester.tap(find.text('显示答案'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('良好'));
    await tester.pumpAndSettle();

    final barAfter = tester.widget<AppProgressBar>(trackFinder);
    expect(barAfter.value, 0.5);

    // Tiny ratio check via AppProgressBar directly (e.g. 1 / 600).
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            child: AppProgressBar(
              key: ValueKey('tiny-review-bar'),
              value: 1 / 600,
            ),
          ),
        ),
      ),
    );
    final tinyContainers = find.descendant(
      of: find.byKey(const ValueKey('tiny-review-bar')),
      matching: find.byType(Container),
    );
    expect(tinyContainers, findsNWidgets(2));
    expect(tester.getRect(tinyContainers.last).width, greaterThanOrEqualTo(8.0));
  });

  testWidgets('show-answer is a full-width dark StadiumBorder pill button', (tester) async {
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
    );
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
    );
    await tester.pumpAndSettle();

    final button = tester.widget<Container>(
      find.byKey(const ValueKey('show-answer-button')),
    );
    expect(button.decoration, isA<ShapeDecoration>());
    final decoration = button.decoration! as ShapeDecoration;
    expect(decoration.gradient, AppTheme.primaryButtonGradient);
    expect(
      decoration.shape,
      const StadiumBorder(side: BorderSide(color: AppTheme.primaryButtonBorder)),
    );
    expect(decoration.shadows, AppTheme.primaryButtonShadow);

    await tester.tap(find.text('显示答案'));
    await tester.pumpAndSettle();
    expect(find.text('良好'), findsOneWidget);
  });

  testWidgets('rate button shows pressed shadow while held without BlurStyle.inner',
      (tester) async {
    final session =
        await _pumpReviewPageWithAnswerShown(tester, mediaDir);

    BoxDecoration goodDecoration() =>
        tester.widget<Container>(find.byKey(const ValueKey('rate-good')))
            .decoration! as BoxDecoration;
    BoxDecoration againDecoration() =>
        tester.widget<Container>(find.byKey(const ValueKey('rate-again')))
            .decoration! as BoxDecoration;
    expect(goodDecoration().boxShadow, AppTheme.primaryButtonShadow);
    expect(againDecoration().boxShadow, AppTheme.raisedSm);

    final againGesture =
        await tester.startGesture(tester.getCenter(find.text('重来')));
    await tester.pump();
    expect(againDecoration().boxShadow, AppTheme.pressedShadow);
    await againGesture.cancel();
    await tester.pump();
    expect(againDecoration().boxShadow, AppTheme.raisedSm);

    final goodGesture =
        await tester.startGesture(tester.getCenter(find.text('良好')));
    await tester.pump();
    expect(goodDecoration().boxShadow, AppTheme.primaryPressedShadow);

    await goodGesture.up();
    await tester.pump();
    expect(session.graded, [Rating.good]);
  });

  testWidgets('show-answer shows the reduced pressed shadow while held',
      (tester) async {
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
    );
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
    );
    await tester.pumpAndSettle();

    ShapeDecoration decorationOf() =>
        tester.widget<Container>(
          find.byKey(const ValueKey('show-answer-button')),
        ).decoration! as ShapeDecoration;
    expect(decorationOf().shadows, AppTheme.primaryButtonShadow);

    final gesture =
        await tester.startGesture(tester.getCenter(find.text('显示答案')));
    await tester.pump();
    expect(decorationOf().shadows, AppTheme.primaryPressedShadow);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('良好'), findsOneWidget);
  });

  testWidgets('no comparison card below input', (tester) async {
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: typeNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示答案'));
    await tester.pumpAndSettle();
    expect(find.text('对照卡'), findsNothing);
    // Markup-anchored (Task 14): the harmonization style block
    // legitimately mentions this class name as a CSS selector,
    // so the no-comparison property must be asserted on the
    // element, not on the bare substring.
    expect(session.renderAnswer(),
        isNot(contains('<span class="memo-type-answer"')));
  });

  testWidgets('grading advances to completion', (tester) async {
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示答案'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('良好'));
    await tester.pumpAndSettle();
    expect(find.textContaining('复习完成'), findsOneWidget);
    expect(find.textContaining('已复习 1 张'), findsOneWidget);
  });

  test('grading persists card and revlog and advances', () async {
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    await session.grade(Rating.good);
    final stored =
        await CardRepository(session.db).getById(1);
    expect(stored, isNotNull);
    expect(stored!.ivl, 4);
    expect(stored.stability, greaterThan(4.0));
    final logs = await RevlogRepository(session.db).getByCard(1);
    expect(logs, hasLength(1));
    expect(logs.single.ease, Rating.good.value);
    expect(session.reviewedCount, 1);
    expect(session.isComplete, isTrue);
  });

  test('Again presents lapse step and lapses the card', () async {
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    expect(session.previews[Rating.again], '10 分钟');
    await session.grade(Rating.again);
    final stored =
        await CardRepository(session.db).getById(1);
    expect(stored, isNotNull);
    expect(stored!.type, 3);
    expect(stored.stability, lessThan(1.0));
    final logs = await RevlogRepository(session.db).getByCard(1);
    expect(logs.single.ease, Rating.again.value);
  });

  test('relearning card graduates on Good', () async {
    const lapsed = Card(
      id: 1,
      nid: 1,
      did: 1,
      ord: 0,
      type: 3,
      queue: 1,
      ivl: 1,
      stability: 0.3168,
      difficulty: 8.3418,
    );
    final session = await buildSession(
      card: lapsed,
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    await session.grade(Rating.good);
    final stored =
        await CardRepository(session.db).getById(1);
    expect(stored, isNotNull);
    expect(stored!.type, 2);
    expect(stored.ivl, greaterThanOrEqualTo(1));
  });

  test('new card uses learning steps for previews', () async {
    const newCard = Card(id: 1, nid: 1, did: 1, ord: 0, type: 0);
    final session = await buildSession(
      card: newCard,
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
    );
    expect(session.previews[Rating.again], '1 分钟');
    expect(session.previews[Rating.good], '1 天');
  });

  test('ReviewSession.open wires store and server from paths',
      () async {
    final base =
        await Directory.systemTemp.createTemp('memo-open-');
    addTearDown(() async {
      if (await base.exists()) {
        await base.delete(recursive: true);
      }
    });
    final dbPath = '${base.path}/nested/collection.db';
    final mediaDirectory = Directory('${base.path}/media');
    await Directory(File(dbPath).parent.path).create(recursive: true);
    final setupDb = AnkiDatabase.openFile(dbPath);
    await DeckRepository(setupDb).insert(Deck(id: 1, name: 'D'));
    await NoteRepository(setupDb).insert(testNote());
    await NoteTypeRepository(setupDb).insert(plainNoteType());
    await CardRepository(setupDb).insert(refCard());
    // Collection created 5 days ago, so refCard (due 1, an Anki
    // day number) is due and stays in the queue.
    final openNow = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await setupDb.setMeta('crt', openNow - 5 * 86400);
    await setupDb.close();
    final session = await ReviewSession.open(
      dbPath: dbPath,
      mediaDirectory: mediaDirectory,
      deckId: 1,
    );
    addTearDown(() async {
      await session.close();
    });
    expect(session.entries, hasLength(1));
    expect(session.mediaBaseUri, isNotNull);
    expect(session.deck.name, 'D');
  });

  test('graded review card due uses the Anki anchor', () async {
    // Collection created 100 days ago: today is Anki day ~100, so
    // a Good grade (interval 4 on the Task 5 reference fixture)
    // must land on today + 4 — not epoch-day (~20000) + 4, which
    // desktop Anki would read as decades out.
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final crt = nowSeconds - 100 * 86400;
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
      collectionCrt: crt,
    );
    await session.grade(Rating.good);
    final stored = await CardRepository(session.db).getById(1);
    expect(stored, isNotNull);
    expect(stored!.ivl, 4);
    final todayAnkiDay =
        (DateTime.now().millisecondsSinceEpoch ~/ 1000 - crt) ~/ 86400;
    expect(stored.due, todayAnkiDay + stored.ivl);
    // The anchor proof: an epoch-day due would be ~20000+.
    expect(stored.due, lessThan(1000));
  });

  test('session queue contains only due cards', () async {
    final base = await Directory.systemTemp.createTemp('memo-due-');
    addTearDown(() async {
      if (await base.exists()) {
        await base.delete(recursive: true);
      }
    });
    final dbPath = '${base.path}/collection.db';
    final mediaDirectory = Directory('${base.path}/media');
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final crt = nowSeconds - 100 * 86400; // today = Anki day 100
    final setupDb = AnkiDatabase.openFile(dbPath);
    await DeckRepository(setupDb).insert(Deck(id: 1, name: 'D'));
    await NoteRepository(setupDb).insert(testNote());
    await NoteTypeRepository(setupDb).insert(plainNoteType());
    await setupDb.setMeta('crt', crt);
    // New card: always due.
    await CardRepository(setupDb).insert(
        const Card(id: 1, nid: 1, did: 1, ord: 0, type: 0));
    // Review card due in the past (day 99).
    await CardRepository(setupDb).insert(const Card(
        id: 2, nid: 1, did: 1, ord: 0, type: 2, due: 99, ivl: 5));
    // Review card due in the future (day 130).
    await CardRepository(setupDb).insert(const Card(
        id: 3, nid: 1, did: 1, ord: 0, type: 2, due: 130, ivl: 5));
    // Relearning card whose step elapsed.
    await CardRepository(setupDb).insert(Card(
        id: 4, nid: 1, did: 1, ord: 0, type: 3, due: nowSeconds - 60));
    // Relearning card whose step has not elapsed.
    await CardRepository(setupDb).insert(Card(
        id: 5, nid: 1, did: 1, ord: 0, type: 3, due: nowSeconds + 3600));
    await setupDb.close();
    final session = await ReviewSession.open(
      dbPath: dbPath,
      mediaDirectory: mediaDirectory,
      deckId: 1,
    );
    addTearDown(() async {
      await session.close();
    });
    expect(session.entries.map((e) => e.card.id).toSet(), {1, 2, 4});
  });

  test('side sounds split question from answer', () async {
    final (session, _) = await buildSoundSession(mediaDir: mediaDir);
    expect(session.questionSounds(), ['word.mp3']);
    // The answer template renders the Word field too, so the
    // question sound must not appear in the answer-side list.
    expect(session.answerSounds(), ['example.mp3']);
  });

  test('autoplay plays question-side sounds on show', () async {
    final (session, player) = await buildSoundSession(mediaDir: mediaDir);
    await session.autoplayQuestion();
    expect(
      player.played.map((u) => u.pathSegments.last),
      ['word.mp3'],
    );
  });

  test('autoplay does not fire when muted', () async {
    final (session, player) = await buildSoundSession(
      mediaDir: mediaDir,
      settings: const AudioSettings(muted: true),
    );
    await session.autoplayQuestion();
    expect(player.played, isEmpty);
  });

  test('autoplay does not fire when the word switch is off', () async {
    final (session, player) = await buildSoundSession(
      mediaDir: mediaDir,
      settings: const AudioSettings(autoplayWord: false),
    );
    await session.autoplayQuestion();
    expect(player.played, isEmpty);
  });

  test('reveal autoplays answer-side sounds only', () async {
    final (session, player) = await buildSoundSession(
      mediaDir: mediaDir,
      settings: const AudioSettings(autoplayExample: true),
    );
    session.reveal();
    await flushMicrotasks();
    expect(
      player.played.map((u) => u.pathSegments.last),
      ['example.mp3'],
    );
  });

  test('reveal does not autoplay when the example switch is off',
      () async {
    final (session, player) = await buildSoundSession(mediaDir: mediaDir);
    session.reveal();
    await flushMicrotasks();
    expect(player.played, isEmpty);
  });

  test('autoplay skips sounds whose files are missing', () async {
    // word.mp3 is referenced but not written: it renders as a
    // greyed missing button, and autoplay must not attempt it.
    final (session, player) = await buildSoundSession(
      mediaDir: mediaDir,
      files: const ['example.mp3'],
    );
    await session.autoplayQuestion();
    expect(player.played, isEmpty);
  });

  test('manual template-sound playback still works via the bridge',
      () async {
    final (session, player) = await buildSoundSession(mediaDir: mediaDir);
    final reply = await session.bridge.request(
      {'type': 'playAudio', 'src': 'word.mp3'},
    );
    expect(reply['status'], 'ok');
    expect(
      player.played.map((u) => u.pathSegments.last),
      ['word.mp3'],
    );
    await session.bridge.request(
      {'type': 'playAudio', 'src': 'gone.mp3'},
    );
    expect(player.played, hasLength(1));
  });

  test('grading advances autoplay to the next card', () async {
    await File('${mediaDir.path}/word.mp3').writeAsString('');
    await File('${mediaDir.path}/word2.mp3').writeAsString('');
    final player = FakePlayer();
    final store = MediaStore(directory: mediaDir);
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    await NoteRepository(db).insert(soundNote());
    await NoteRepository(db).insert(soundNote2());
    await NoteTypeRepository(db).insert(soundNoteType());
    await CardRepository(db).insert(refCard());
    const secondCard = Card(
      id: 2,
      nid: 2,
      did: 1,
      ord: 0,
      due: 1,
      ivl: 1,
      type: 2,
      queue: 2,
      stability: 1.0,
      difficulty: 5.0,
    );
    await CardRepository(db).insert(secondCard);
    final session = ReviewSession(
      db: db,
      deck: Deck(id: 1, name: 'Test'),
      entries: [
        ReviewEntry(
          card: refCard(),
          note: soundNote(),
          noteType: soundNoteType(),
        ),
        ReviewEntry(
          card: secondCard,
          note: soundNote2(),
          noteType: soundNoteType(),
        ),
      ],
      mediaStore: store,
      audioService: AudioService(store: store, player: player),
    );
    addTearDown(() async {
      await session.close();
    });
    await session.grade(Rating.good);
    await flushMicrotasks();
    expect(
      player.played.map((u) => u.pathSegments.last),
      ['word2.mp3'],
    );
  });

  testWidgets('ReviewPage autoplays question sounds on first show',
      (tester) async {
    // File writes are real async I/O: inside testWidgets they
    // must run via runAsync, or the FakeAsync zone never
    // completes them and the test hangs.
    final built = await tester
        .runAsync(() => buildSoundSession(mediaDir: mediaDir));
    final (session, player) = built!;
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
    );
    await tester.pumpAndSettle();
    expect(
      player.played.map((u) => u.pathSegments.last),
      ['word.mp3'],
    );
  });

  group('Autoplay trigger chain (first card, grade, reveal, mute, live settings)',
      () {
    Future<(ReviewSession, FakePlayer, AudioSettingsStore)>
        buildTwoCardSoundSession({
      AudioSettings settings = const AudioSettings(),
      List<String> files = const [
        'word.mp3',
        'example.mp3',
        'word2.mp3',
        'example2.mp3',
      ],
    }) async {
      for (final name in files) {
        await File('${mediaDir.path}/$name').writeAsString('');
      }
      final player = FakePlayer();
      final settingsStore = AudioSettingsStore()..update(settings);
      final store = MediaStore(directory: mediaDir);
      final db = AnkiDatabase(InMemoryDatabaseBackend());
      final n1 = soundNote();
      final n2 = Note(
        id: 2,
        mid: 1,
        flds: 'brave [sound:word2.mp3]\x1f勇敢 [sound:example2.mp3]',
      );
      await NoteRepository(db).insert(n1);
      await NoteRepository(db).insert(n2);
      await NoteTypeRepository(db).insert(soundNoteType());
      const c2 = Card(
        id: 2,
        nid: 2,
        did: 1,
        ord: 0,
        due: 1,
        ivl: 1,
        type: 2,
        queue: 2,
        stability: 1.0,
        difficulty: 5.0,
      );
      await CardRepository(db).insert(refCard());
      await CardRepository(db).insert(c2);
      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'Test'),
        entries: [
          ReviewEntry(
            card: refCard(),
            note: n1,
            noteType: soundNoteType(),
          ),
          ReviewEntry(
            card: c2,
            note: n2,
            noteType: soundNoteType(),
          ),
        ],
        mediaStore: store,
        audioService: AudioService(
          store: store,
          player: player,
          settingsStore: settingsStore,
        ),
      );
      addTearDown(() async {
        await session.close();
      });
      return (session, player, settingsStore);
    }

    testWidgets(
        'hidden hostVisible defers first-card autoplay until visible and reflects latest settings',
        (tester) async {
      final built = await tester.runAsync(
        () => buildTwoCardSoundSession(
          settings: const AudioSettings(autoplayWord: false),
        ),
      );
      final (session, player, settingsStore) = built!;
      final hostVisible = ValueNotifier<bool>(false);
      addTearDown(hostVisible.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: ReviewPage(
            session: session,
            pageHost: testHost,
            hostVisible: hostVisible,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(player.played, isEmpty);

      // User turns autoplayWord on in Settings before switching to Review tab.
      settingsStore.update(const AudioSettings(autoplayWord: true));
      hostVisible.value = true;
      await tester.pumpAndSettle();
      expect(
        player.played.map((u) => u.pathSegments.last),
        ['word.mp3'],
      );

      // Switching away stops playback; returning to the same ungraded card
      // does not redundantly replay.
      hostVisible.value = false;
      await tester.pumpAndSettle();
      expect(player.stopCount, 1);
      hostVisible.value = true;
      await tester.pumpAndSettle();
      expect(
        player.played.map((u) => u.pathSegments.last),
        ['word.mp3'],
      );
    });

    testWidgets(
        'widget flow: first card -> reveal -> grade next card -> mid-session live settings',
        (tester) async {
      final built = await tester.runAsync(
        () => buildTwoCardSoundSession(
          settings: const AudioSettings(
            autoplayWord: true,
            autoplayExample: false,
          ),
        ),
      );
      final (session, player, settingsStore) = built!;

      await tester.pumpWidget(
        MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
      );
      await tester.pumpAndSettle();
      expect(
        player.played.map((u) => u.pathSegments.last),
        ['word.mp3'],
      );

      // Mid-session setting change: enable answer-side autoplay before reveal.
      settingsStore.update(
        const AudioSettings(autoplayWord: true, autoplayExample: true),
      );
      await tester.tap(find.text('显示答案'));
      await tester.pumpAndSettle();
      expect(
        player.played.map((u) => u.pathSegments.last),
        ['word.mp3', 'example.mp3'],
      );

      // Grade to next card: stops previous audio and autoplays card 2 question.
      await tester.tap(find.text('良好'));
      await tester.pumpAndSettle();
      expect(
        player.played.map((u) => u.pathSegments.last),
        ['word.mp3', 'example.mp3', 'word2.mp3'],
      );

      // Mid-session mute before revealing card 2 suppresses answer autoplay.
      settingsStore.update(
        const AudioSettings(
          autoplayWord: true,
          autoplayExample: true,
          muted: true,
        ),
      );
      await tester.tap(find.text('显示答案'));
      await tester.pumpAndSettle();
      expect(
        player.played.map((u) => u.pathSegments.last),
        ['word.mp3', 'example.mp3', 'word2.mp3'],
      );
    });

    testWidgets(
        'mute suppresses all autoplay (first card, reveal, next card) while manual tap still plays',
        (tester) async {
      final built = await tester.runAsync(
        () => buildTwoCardSoundSession(
          settings: const AudioSettings(
            autoplayWord: true,
            autoplayExample: true,
            muted: true,
          ),
        ),
      );
      final (session, player, _) = built!;

      await tester.pumpWidget(
        MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
      );
      await tester.pumpAndSettle();
      expect(player.played, isEmpty);

      await tester.tap(find.text('显示答案'));
      await tester.pumpAndSettle();
      expect(player.played, isEmpty);

      // Manual tap via bridge still plays when muted.
      final reply = await tester.runAsync(
        () => session.bridge.request({'type': 'playAudio', 'src': 'word.mp3'}),
      );
      expect(reply?['status'], 'ok');
      expect(
        player.played.map((u) => u.pathSegments.last),
        ['word.mp3'],
      );

      await tester.tap(find.text('良好'));
      await tester.pumpAndSettle();
      expect(
        player.played.map((u) => u.pathSegments.last),
        ['word.mp3'],
      );
    });

    test('bridge submitAnswer reveals and autoplays answer-side sounds',
        () async {
      final (session, player) = await buildSoundSession(
        mediaDir: mediaDir,
        settings: const AudioSettings(autoplayExample: true),
      );
      final reply = await session.bridge.request({
        'type': 'submitAnswer',
        'value': 'afraid',
      });
      expect(reply['status'], 'ok');
      await flushMicrotasks();
      expect(session.revealed, isTrue);
      expect(session.typedAnswer, 'afraid');
      expect(
        player.played.map((u) => u.pathSegments.last),
        ['example.mp3'],
      );
    });

    test('multi-sound answer sequence waits between tracks and cancels on grade',
        () async {
      await File('${mediaDir.path}/ex1.mp3').writeAsString('');
      await File('${mediaDir.path}/ex2.mp3').writeAsString('');
      await File('${mediaDir.path}/word2.mp3').writeAsString('');
      final player = FakePlayer()..pendingWait = Completer<void>();
      final settingsStore = AudioSettingsStore()
        ..update(const AudioSettings(autoplayWord: true, autoplayExample: true));
      final store = MediaStore(directory: mediaDir);
      final db = AnkiDatabase(InMemoryDatabaseBackend());
      final n1 = Note(
        id: 1,
        mid: 1,
        flds: 'afraid\x1f[sound:ex1.mp3] [sound:ex2.mp3]',
      );
      final n2 = soundNote2();
      await NoteRepository(db).insert(n1);
      await NoteRepository(db).insert(n2);
      await NoteTypeRepository(db).insert(soundNoteType());
      await CardRepository(db).insert(refCard());
      const c2 = Card(
        id: 2,
        nid: 2,
        did: 1,
        ord: 0,
        due: 1,
        ivl: 1,
        type: 2,
        queue: 2,
        stability: 1.0,
        difficulty: 5.0,
      );
      await CardRepository(db).insert(c2);
      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'Test'),
        entries: [
          ReviewEntry(card: refCard(), note: n1, noteType: soundNoteType()),
          ReviewEntry(card: c2, note: n2, noteType: soundNoteType()),
        ],
        mediaStore: store,
        audioService: AudioService(
          store: store,
          player: player,
          settingsStore: settingsStore,
        ),
      );
      addTearDown(session.close);

      session.reveal();
      await flushMicrotasks();
      // First answer sound is playing and awaiting completion; ex2 has not started yet.
      expect(
        player.played.map((u) => u.pathSegments.last),
        ['ex1.mp3'],
      );

      // Grading mid-sequence stops/cancels ex2 and plays card 2's word2.mp3.
      await session.grade(Rating.good);
      await flushMicrotasks();
      expect(
        player.played.map((u) => u.pathSegments.last),
        ['ex1.mp3', 'word2.mp3'],
      );
    });

    test('HTML-escaped filenames autoplay and missing files skip cleanly with media server running',
        () async {
      await File('${mediaDir.path}/rock&roll.mp3').writeAsString('');
      final player = FakePlayer();
      final store = MediaStore(directory: mediaDir);
      final db = AnkiDatabase(InMemoryDatabaseBackend());
      final note = Note(
        id: 1,
        mid: 1,
        flds: 'rock [sound:rock&roll.mp3] [sound:missing.mp3]\x1fmeaning',
      );
      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'Test'),
        entries: [
          ReviewEntry(card: refCard(), note: note, noteType: soundNoteType()),
        ],
        mediaStore: store,
        audioService: AudioService(
          store: store,
          player: player,
          settingsStore: AudioSettingsStore(),
        ),
      );
      addTearDown(session.close);
      await session.start();

      expect(session.questionSounds(), ['rock&roll.mp3']);
      await session.autoplayQuestion();
      expect(
        player.played.map((u) => Uri.decodeComponent(u.pathSegments.last)),
        ['rock&roll.mp3'],
      );
      expect(session.audioService.missingCounts.total, 0);
    });
  });

  test('Again on a relearning card restarts the lapse', () async {
    const lapsed = Card(
      id: 1,
      nid: 1,
      did: 1,
      ord: 0,
      type: 3,
      queue: 1,
      ivl: 1,
      stability: 0.3168,
      difficulty: 8.3418,
    );
    final session = await buildSession(
      card: lapsed,
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    await session.grade(Rating.again);
    final stored = await CardRepository(session.db).getById(1);
    expect(stored, isNotNull);
    // Type stays 3 (lapse restarts, card does not graduate) and
    // queue stays 1; due resets to now + first lapse step.
    expect(stored!.type, 3);
    expect(stored.queue, 1);
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    expect(stored.due, greaterThan(nowSeconds));
    expect(stored.due, lessThanOrEqualTo(nowSeconds + 600));
    final logs = await RevlogRepository(session.db).getByCard(1);
    expect(logs.single.ease, Rating.again.value);
  });

  test('grading sets queue alongside type', () async {
    // Review card graded Good: type 2, queue 2.
    var session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    await session.grade(Rating.good);
    var stored = await CardRepository(session.db).getById(1);
    expect(stored!.type, 2);
    expect(stored.queue, 2);
    // Review card graded Again: type 3, queue 1.
    session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    await session.grade(Rating.again);
    stored = await CardRepository(session.db).getById(1);
    expect(stored!.type, 3);
    expect(stored.queue, 1);
    // Relearning card graduating on Good: type 2, queue 2.
    const lapsed = Card(
      id: 1,
      nid: 1,
      did: 1,
      ord: 0,
      type: 3,
      queue: 1,
      ivl: 1,
      stability: 0.3168,
      difficulty: 8.3418,
    );
    session = await buildSession(
      card: lapsed,
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    await session.grade(Rating.good);
    stored = await CardRepository(session.db).getById(1);
    expect(stored!.type, 2);
    expect(stored.queue, 2);
    // New card graded Again: stays type 0, queue 0.
    const newCard = Card(id: 1, nid: 1, did: 1, ord: 0, type: 0);
    session = await buildSession(
      card: newCard,
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    await session.grade(Rating.again);
    stored = await CardRepository(session.db).getById(1);
    expect(stored!.type, 0);
    expect(stored.queue, 0);
  });

  test('concurrent grades grade a card only once', () async {
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
      insertFixtures: true,
    );
    // Two grades fired without awaiting the first (a double-tap):
    // the session-side guard ignores the second, so exactly one
    // revlog exists and the session advanced exactly once.
    final first = session.grade(Rating.good);
    final second = session.grade(Rating.good);
    await Future.wait([first, second]);
    expect(session.reviewedCount, 1);
    expect(session.isGrading, isFalse);
    final logs = await RevlogRepository(session.db).getByCard(1);
    expect(logs, hasLength(1));
  });

  test('cross-deck sessions use each deck\'s own crt', () async {
    final base = await Directory.systemTemp.createTemp('memo-crossdeck-');
    addTearDown(() async {
      if (await base.exists()) await base.delete(recursive: true);
    });
    final mediaDirectory = Directory('${base.path}/media');
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final crtA = nowSeconds - 100 * 86400; // Deck A: today = day 100.
    final crtB = nowSeconds - 10 * 86400; // Deck B: today = day 10.
    final packageA = await buildPackage(
      dir: base,
      filename: 'a.apkg',
      crt: crtA,
      decks: {1: 'A'},
      cards: [
        (id: 1, nid: 1, did: 1, type: 2, due: 99),
      ],
    );
    final packageB = await buildPackage(
      dir: base,
      filename: 'b.apkg',
      crt: crtB,
      decks: {2: 'B'},
      cards: [
        (id: 2, nid: 2, did: 2, type: 2, due: 50),
      ],
    );
    final dbPath = '${base.path}/collection.db';
    final db = AnkiDatabase.openFile(dbPath);
    await ApkgImporter(db: db, mediaDirectory: mediaDirectory)
        .import(packageA);
    await ApkgImporter(db: db, mediaDirectory: mediaDirectory)
        .import(packageB);
    // Per-deck keys + global fallback (last import wins globally).
    expect(await db.meta('crt_1'), crtA);
    expect(await db.meta('crt_2'), crtB);
    expect(await db.meta('crt'), crtB);
    await db.close();
    // Deck A's card (due 99) is due under A's anchor (today 100)
    // even though the global crt is B's (today 10): a global-only
    // anchor would wrongly exclude it.
    final sessionA = await ReviewSession.open(
      dbPath: dbPath,
      mediaDirectory: mediaDirectory,
      deckId: 1,
    );
    addTearDown(() async {
      await sessionA.close();
    });
    expect(sessionA.entries.map((e) => e.card.id), [1]);
    expect(sessionA.collectionCrt, crtA);
    // Deck B's card (due 50) is NOT due under B's anchor (today
    // 10) even though it would be due under A's anchor.
    final sessionB = await ReviewSession.open(
      dbPath: dbPath,
      mediaDirectory: mediaDirectory,
      deckId: 2,
    );
    addTearDown(() async {
      await sessionB.close();
    });
    expect(sessionB.entries, isEmpty);
    expect(sessionB.collectionCrt, crtB);
  });

  testWidgets('WebView 平台创建失败时显示友好卡片而非红屏', (tester) async {
    // Production host (no pageHost): the test host has no
    // WebViewPlatform implementation, exactly like Linux desktop,
    // so _WebViewHost's controller creation fails here.
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
    );
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: session)),
    );
    await tester.pumpAndSettle();
    expect(find.text('当前平台暂不支持卡片预览'), findsOneWidget);
    expect(find.byType(ErrorWidget), findsNothing);
    expect(find.textContaining('WebViewPlatform'), findsNothing);
    expect(find.textContaining('Failed assertion'), findsNothing);
  });

  testWidgets('可见性信号为 false 时不建 WebViewHost', (tester) async {
    // Production host (no pageHost): invisible must render a
    // layout-preserving placeholder — no host widget, no fallback
    // card — while the page chrome stays intact.
    final session = await buildSession(
      card: refCard(),
      note: testNote(),
      noteType: plainNoteType(),
      mediaDir: mediaDir,
    );
    final visible = ValueNotifier<bool>(false);
    await tester.pumpWidget(
      MaterialApp(home: ReviewPage(session: session, hostVisible: visible)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(WebViewWidget), findsNothing);
    expect(find.text('当前平台暂不支持卡片预览'), findsNothing);
    expect(find.text('显示答案'), findsOneWidget);
    // Flipping the signal remounts the host: in the test env
    // (no native implementation) that surfaces as the fallback.
    visible.value = true;
    await tester.pumpAndSettle();
    expect(find.text('当前平台暂不支持卡片预览'), findsOneWidget);
  }, skip: !(Platform.isLinux || Platform.isWindows));

  testWidgets('音量图标 push 设置页时隐藏 host，pop 后恢复', (tester) async {
    // Production loader wiring (not a hand-wired callback): the
    // loader owns the push, so the toggle must live in it.
    // Mock path_provider the way the Task 12 loader tests do,
    // and build a file-backed app-schema store with one due card.
    final docsDir = Directory('/tmp/memo-t16-loader');
    if (docsDir.existsSync()) docsDir.deleteSync(recursive: true);
    docsDir.createSync(recursive: true);
    addTearDown(() {
      if (docsDir.existsSync()) docsDir.deleteSync(recursive: true);
    });
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return docsDir.path;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });
    final visible = ValueNotifier<bool>(true);
    final settingsStore = AudioSettingsStore();
    await tester.runAsync(() async {
      final storeDir = Directory('${docsDir.path}/memojourney')
        ..createSync(recursive: true);
      final db = AnkiDatabase.openFile('${storeDir.path}/collection.db');
      await DeckRepository(db).insert(Deck(id: 1, name: 'Test'));
      await NoteTypeRepository(db).insert(plainNoteType());
      await NoteRepository(db).insert(testNote());
      await CardRepository(db).insert(const Card(
        id: 1,
        nid: 1,
        did: 1,
        ord: 0,
        due: 0,
        ivl: 0,
        type: 0,
        queue: 0,
      ));
      await db.close();
      await tester.pumpWidget(
        MaterialApp(
          home: ReviewSessionLoader(
            settingsStore: settingsStore,
            showAppBar: true,
            hostVisible: visible,
          ),
        ),
      );
      for (var i = 0; i < 100; i++) {
        await tester.pump();
        if (find
            .text('当前平台暂不支持卡片预览')
            .evaluate()
            .isNotEmpty) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    expect(find.text('当前平台暂不支持卡片预览'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.volume_up));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.text('当前平台暂不支持卡片预览'), findsNothing);
    expect(visible.value, isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('当前平台暂不支持卡片预览'), findsOneWidget);
    expect(visible.value, isTrue);
  });

  group('Task R8: card slide', () {
    testWidgets('card slides on grade, next card after settle',
        (tester) async {
      await _pumpTwoCardsAnswerShown(tester, mediaDir);
      // Fix wave M3: pin the plan's verbatim slide magnitudes.
      final switcher =
          tester.widget<AnimatedSwitcher>(find.byType(AnimatedSwitcher));
      expect(switcher.duration, const Duration(milliseconds: 300));
      expect(switcher.switchInCurve, Curves.easeOut);
      expect(switcher.switchOutCurve, Curves.easeOut);
      await tester.tap(find.text('良好'));
      await tester.pump(const Duration(milliseconds: 150));
      // Mid-transition: incoming + outgoing switcher transitions
      // both present (route transitions excluded by the scoping).
      expect(_cardSlideTransitions(), findsNWidgets(2));
      await tester.pumpAndSettle();
      // The test host renders HTML as one Text: match by substring.
      expect(find.textContaining('card 2'), findsOneWidget);
    });

    testWidgets('reduce-motion swaps instantly', (tester) async {
      final session = await _buildTwoCardSession(mediaDir: mediaDir);
      // The brief's bare MediaQueryData sketch would zero the viewport
      // size; copy the ambient (view) data and flip only the flag.
      await tester.pumpWidget(
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(disableAnimations: true),
            child: MaterialApp(
              home: ReviewPage(session: session, pageHost: testHost),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('显示答案'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('良好'));
      await tester.pump();
      expect(find.textContaining('card 2'), findsOneWidget);
    });

    testWidgets('double-tap mid-slide grades exactly once',
        (tester) async {
      final session =
          await _pumpReviewPageWithAnswerShown(tester, mediaDir);
      await tester.tap(find.text('良好'));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tap(find.text('良好'));
      await tester.pumpAndSettle();
      expect(session.graded, hasLength(1));
    });

    testWidgets('first card appears without a slide', (tester) async {
      final session = await _buildTwoCardSession(mediaDir: mediaDir);
      await tester.pumpWidget(
        MaterialApp(
          home: ReviewPage(session: session, pageHost: testHost),
        ),
      );
      // No settle: the first frame already shows the card at rest —
      // AnimatedSwitcher starts its initial child at value 1.0, so
      // there is exactly one transition widget, at rest position.
      // (The brief's findsNothing sketch cannot pass with any
      // AnimatedSwitcher: the current child is always wrapped in
      // the transition widget; rest position + single widget is the
      // faithful check for "no entrance animation".)
      expect(_cardSlideTransitions(), findsNWidgets(1));
      final slide =
          tester.widget<SlideTransition>(_cardSlideTransitions());
      expect(slide.position.value, Offset.zero);
      // Reveal is the same card id, so it must not slide either:
      // still exactly one transition, still at rest.
      await tester.tap(find.text('显示答案'));
      await tester.pumpAndSettle();
      expect(_cardSlideTransitions(), findsNWidgets(1));
      expect(
        tester
            .widget<SlideTransition>(_cardSlideTransitions())
            .position
            .value,
        Offset.zero,
      );
    });
  });

  group('Card translation integration', () {
    testWidgets('injects via coordination layer when available, validates bridge whitelist, invalidates on reveal/grade, and has no native bottom translate button', (tester) async {
      final translator = _FakeReviewTranslator();
      final langId = _FakeReviewLangId();
      final translationService = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );
      await translationService.ensureAvailabilityChecked();

      final db = AnkiDatabase(InMemoryDatabaseBackend());
      final note = Note(id: 1, mid: 1, flds: 'Hello world.\x1f你好世界。');
      await NoteRepository(db).insert(note);
      await NoteTypeRepository(db).insert(plainNoteType());
      await CardRepository(db).insert(refCard());

      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'English Deck'),
        entries: [
          ReviewEntry(card: refCard(), note: note, noteType: plainNoteType()),
        ],
        mediaStore: MediaStore(directory: mediaDir),
        translationService: translationService,
      );
      addTearDown(() async {
        await session.close();
        await translationService.dispose();
      });

      final pushed = <String>[];
      final script = session.beginTranslationInjection(onPushScript: pushed.add);
      expect(script, isNotNull);
      final token = session.translationController!.activeToken!;
      expect(script, contains(token));

      // Rejects unregistered sid
      final badSid = await session.bridge.request({
        'type': 'translateRequest',
        'token': token,
        'sid': 's0',
        'text': 'Hello world.',
      });
      expect(badSid['status'], 'error');

      // Registers and translates whitelisted sentence
      await session.bridge.request({
        'type': 'translateRegister',
        'token': token,
        'items': [
          {'sid': 's0', 'text': 'Hello world.'},
        ],
      });
      final okReply = await session.bridge.request({
        'type': 'translateRequest',
        'token': token,
        'sid': 's0',
        'text': 'Hello world.',
      });
      expect(okReply['status'], 'ok');
      expect(pushed.last, contains('[zh] Hello world.'));

      await tester.pumpWidget(
        MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
      );
      await tester.pumpAndSettle();
      // No native bottom translate button
      expect(find.text('翻译'), findsNothing);

      // Reveal invalidates previous card-side token
      await tester.tap(find.text('显示答案'));
      await tester.pumpAndSettle();
      final staleAfterReveal = await session.bridge.request({
        'type': 'translateRequest',
        'token': token,
        'sid': 's0',
        'text': 'Hello world.',
      });
      expect(staleAfterReveal['status'], 'error');

      // Grading FSRS-6 + revlog still works normally
      await tester.tap(find.text('良好'));
      await tester.pumpAndSettle();
      final logs = await RevlogRepository(db).getByCard(1);
      expect(logs, hasLength(1));
      expect(logs.single.ease, Rating.good.value);
    });

    test('unavailable translation returns null injection script and does not block review', () async {
      final translator = _FakeReviewTranslator()..available = false;
      final langId = _FakeReviewLangId()..available = false;
      final translationService = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );
      await translationService.ensureAvailabilityChecked();

      final db = AnkiDatabase(InMemoryDatabaseBackend());
      await NoteRepository(db).insert(testNote());
      await NoteTypeRepository(db).insert(plainNoteType());
      await CardRepository(db).insert(refCard());
      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'Test'),
        entries: [
          ReviewEntry(
            card: refCard(),
            note: testNote(),
            noteType: plainNoteType(),
          ),
        ],
        mediaStore: MediaStore(directory: mediaDir),
        translationService: translationService,
      );
      addTearDown(() async {
        await session.close();
        await translationService.dispose();
      });

      expect(session.beginTranslationInjection(onPushScript: (_) {}), isNull);
      session.reveal();
      await session.grade(Rating.good);
      expect(session.isComplete, isTrue);
    });

    testWidgets('cellular network shows 30MB confirmation dialog before downloading and cancel does not block review', (tester) async {
      final translator = _FakeReviewTranslator()
        ..downloaded.remove(TranslateLanguage.english);
      final langId = _FakeReviewLangId();
      final network = _FakeReviewNetwork(NetworkConnectionType.cellular);
      final translationService = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
        networkStatusProvider: network,
      );
      await translationService.ensureAvailabilityChecked();

      final db = AnkiDatabase(InMemoryDatabaseBackend());
      final note = Note(id: 1, mid: 1, flds: 'Hello world.\x1f你好世界');
      await NoteRepository(db).insert(note);
      await NoteTypeRepository(db).insert(plainNoteType());
      await CardRepository(db).insert(refCard());

      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'English Deck'),
        entries: [
          ReviewEntry(card: refCard(), note: note, noteType: plainNoteType()),
        ],
        mediaStore: MediaStore(directory: mediaDir),
        translationService: translationService,
      );
      addTearDown(() async {
        await session.close();
        await translationService.dispose();
      });

      final pushed = <String>[];
      final script = session.beginTranslationInjection(onPushScript: pushed.add);
      expect(script, isNotNull);
      final token = session.translationController!.activeToken!;
      await session.bridge.request({
        'type': 'translateRegister',
        'token': token,
        'items': [
          {'sid': 's0', 'text': 'Hello world.'},
        ],
      });

      await tester.pumpWidget(
        MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
      );
      await tester.pumpAndSettle();

      // Trigger translation request while on cellular network.
      final cancelFuture = session.bridge.request({
        'type': 'translateRequest',
        'token': token,
        'sid': 's0',
        'text': 'Hello world.',
      });
      await tester.pumpAndSettle();

      expect(find.textContaining('30MB'), findsOneWidget);
      expect(find.textContaining('Wi-Fi'), findsOneWidget);
      expect(find.textContaining('不花流量'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('cellular-confirm-cancel')));
      await tester.pumpAndSettle();
      final cancelReply = await cancelFuture;
      expect(cancelReply['status'], 'ok');
      expect(translator.downloadCalls, isEmpty);
      expect(pushed.last, contains('"status":"cancelled"'));
      expect(pushed.last, isNot(contains('"status":"error"')));

      // Confirm on second tap -> downloads with isWifiRequired: false and translates.
      final okFuture = session.bridge.request({
        'type': 'translateRequest',
        'token': token,
        'sid': 's0',
        'text': 'Hello world.',
      });
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cellular-confirm-ok')));
      await tester.pumpAndSettle();
      final okReply = await okFuture;
      expect(okReply['status'], 'ok');
      expect(translator.downloadCalls, [(TranslateLanguage.english, false)]);
      expect(pushed.last, contains('[zh] Hello world.'));

      // Normal review flow remains unblocked.
      await tester.tap(find.text('显示答案'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('良好'));
      await tester.pumpAndSettle();
      expect(session.isComplete, isTrue);
    });

    test('deleting a language model hides translation button via capability detection without blocking review', () async {
      final translator = _FakeReviewTranslator()
        ..downloaded.add(TranslateLanguage.french);
      final langId = _FakeReviewLangId();
      final translationService = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: langId,
        cacheStore: InMemoryTranslationCache(),
      );
      await translationService.ensureAvailabilityChecked();

      final db = AnkiDatabase(InMemoryDatabaseBackend());
      final enNote = Note(
        id: 1,
        mid: 1,
        tags: 'lang:en',
        flds: 'Hello world.\x1f你好',
      );
      final frNote = Note(id: 2, mid: 1, flds: 'Bonjour le monde.\x1f你好');
      await NoteRepository(db).insert(enNote);
      await NoteRepository(db).insert(frNote);
      await NoteTypeRepository(db).insert(plainNoteType());
      const card1 = Card(
        id: 1,
        nid: 1,
        did: 1,
        ord: 0,
        due: 1,
        ivl: 1,
        type: 2,
        queue: 2,
        stability: 1.0,
        difficulty: 5.0,
      );
      const card2 = Card(
        id: 2,
        nid: 2,
        did: 1,
        ord: 0,
        due: 1,
        ivl: 1,
        type: 2,
        queue: 2,
        stability: 1.0,
        difficulty: 5.0,
      );
      await CardRepository(db).insert(card1);
      await CardRepository(db).insert(card2);

      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'Mixed Deck'),
        entries: [
          ReviewEntry(card: card1, note: enNote, noteType: plainNoteType()),
          ReviewEntry(card: card2, note: frNote, noteType: plainNoteType()),
        ],
        mediaStore: MediaStore(directory: mediaDir),
        translationService: translationService,
      );
      addTearDown(() async {
        await session.close();
        await translationService.dispose();
      });

      // Delete English model: English card capability becomes false and injection returns null.
      await translationService.deleteDownloadedModel(TranslateLanguage.english);
      expect(await session.canInjectTranslationForCurrentCard(), isFalse);
      expect(session.beginTranslationInjection(onPushScript: (_) {}), isNull);

      // Normal review advances to the French card, which is still injectable.
      session.reveal();
      await session.grade(Rating.good);

      langId.candidates = const [
        LanguageCandidate(languageTag: 'fr', confidence: 0.95),
      ];
      expect(await session.canInjectTranslationForCurrentCard(), isTrue);

      // Deleting French model hides it for the French card as well.
      await translationService.deleteDownloadedModel(TranslateLanguage.french);
      expect(await session.canInjectTranslationForCurrentCard(), isFalse);
    });
  });

  group('Review card container sizing & deck pill title', () {
    test('formatReviewDeckTitle shows readable leaf segment for nested decks',
        () {
      expect(
        formatReviewDeckTitle('4000 Essential English Words - Book 1::Unit 1'),
        'Unit 1',
      );
      expect(formatReviewDeckTitle('JLPT::N3::Lesson 12'), 'Lesson 12');
      expect(formatReviewDeckTitle('Test'), 'Test');
      expect(formatReviewDeckTitle('  Book 1 ::  Unit 2  '), 'Unit 2');
      expect(formatReviewDeckTitle('Book 1::'), 'Book 1');
    });

    testWidgets(
        'top bar deck-pill shows leaf segment and preserves count line on narrow screen',
        (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const fullDeckName = '4000 Essential English Words - Book 1::Unit 1';
      final db = AnkiDatabase(InMemoryDatabaseBackend());
      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: fullDeckName),
        entries: [
          ReviewEntry(
            card: refCard(),
            note: testNote(),
            noteType: plainNoteType(),
          ),
          ReviewEntry(
            card: const Card(
              id: 2,
              nid: 1,
              did: 1,
              ord: 0,
              due: 0,
              ivl: 0,
              type: 0,
              queue: 0,
            ),
            note: testNote(),
            noteType: plainNoteType(),
          ),
        ],
        mediaStore: MediaStore(directory: mediaDir),
      );
      addTearDown(() async => session.close());

      await tester.pumpWidget(
        MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
      );
      await tester.pumpAndSettle();

      final pillFinder = find.byKey(const ValueKey('deck-pill'));
      expect(pillFinder, findsOneWidget);
      expect(
        find.descendant(of: pillFinder, matching: find.text('Unit 1')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: pillFinder,
          matching: find.textContaining('::'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: pillFinder,
          matching: find.text('待复习 1 · 新卡 1'),
        ),
        findsOneWidget,
      );
      final tooltip = tester.widget<Tooltip>(
        find.ancestor(of: pillFinder, matching: find.byType(Tooltip)),
      );
      expect(tooltip.message, fullDeckName);
    });

    testWidgets(
        'card container fills available width and height across screen sizes and keeps bottom bar fixed',
        (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final size in const [
        Size(375, 667),
        Size(393, 852),
        Size(768, 1024),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        final session = await buildSession(
          card: refCard(),
          note: testNote(),
          noteType: plainNoteType(),
          mediaDir: mediaDir,
        );

        await tester.pumpWidget(
          MaterialApp(home: ReviewPage(session: session, pageHost: testHost)),
        );
        await tester.pumpAndSettle();

        final cardFinder = find.byKey(const ValueKey('review-card-container'));
        expect(cardFinder, findsOneWidget);
        final container = tester.widget<Container>(cardFinder);
        final decoration = container.decoration! as BoxDecoration;
        expect(decoration.color, AppTheme.card);
        expect(
          decoration.borderRadius,
          BorderRadius.circular(AppTheme.cardRadius),
        );
        expect(decoration.border, Border.all(color: AppTheme.hairline));
        expect(decoration.boxShadow, AppTheme.raisedLg);

        final cardRect = tester.getRect(cardFinder);
        final progressRect =
            tester.getRect(find.byKey(const ValueKey('review-progress-track')));
        final showAnswerRect =
            tester.getRect(find.byKey(const ValueKey('show-answer-button')));

        expect(cardRect.left, 16.0);
        expect(cardRect.right, size.width - 16.0);
        expect(cardRect.width, size.width - 32.0);
        expect(cardRect.top, greaterThanOrEqualTo(progressRect.bottom));
        expect(cardRect.top, lessThanOrEqualTo(progressRect.bottom + 16.0));
        expect(cardRect.bottom, lessThanOrEqualTo(showAnswerRect.top));
        expect(cardRect.bottom, greaterThanOrEqualTo(showAnswerRect.top - 20.0));
        expect(cardRect.height, greaterThan(300.0));

        // Tall content scrolls inside the card without shifting the bottom button.
        await tester.pumpWidget(
          MaterialApp(
            home: ReviewPage(
              session: session,
              pageHost: (context, html, bridge) => SingleChildScrollView(
                child: SizedBox(height: 2500, child: Text(html)),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.getRect(cardFinder), cardRect);
        expect(
          tester.getRect(find.byKey(const ValueKey('show-answer-button'))),
          showAnswerRect,
        );

        // Revealed state fills between progress bar and grading bar.
        await tester.tap(find.text('显示答案'));
        await tester.pumpAndSettle();

        final revealedCardRect = tester.getRect(cardFinder);
        final rateGoodRect =
            tester.getRect(find.byKey(const ValueKey('rate-good')));
        expect(revealedCardRect.width, size.width - 32.0);
        expect(revealedCardRect.top, greaterThanOrEqualTo(progressRect.bottom));
        expect(revealedCardRect.bottom, lessThanOrEqualTo(rateGoodRect.top));
        expect(
          revealedCardRect.bottom,
          greaterThanOrEqualTo(rateGoodRect.top - 16.0),
        );
        expect(rateGoodRect.bottom, lessThanOrEqualTo(size.height));
      }
    });

    testWidgets(
        'card container stays bounded and bottom action stays visible when keyboard opens',
        (tester) async {
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final session = await buildSession(
        card: refCard(),
        note: testNote(),
        noteType: typeNoteType(),
        mediaDir: mediaDir,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                viewInsets: const EdgeInsets.only(bottom: 300),
              ),
              child: ReviewPage(session: session, pageHost: testHost),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final cardRect =
          tester.getRect(find.byKey(const ValueKey('review-card-container')));
      final showAnswerRect =
          tester.getRect(find.byKey(const ValueKey('show-answer-button')));
      expect(cardRect.width, 375.0 - 32.0);
      expect(cardRect.height, greaterThan(100.0));
      expect(showAnswerRect.bottom, lessThanOrEqualTo(667.0 - 300.0));
    });
  });

  group('Media server recovery & foreground resume re-render', () {
    test(
        'long dwell followed by grading/reveal restarts unhealthy media server onto a working port without double grading',
        () async {
      await File('${mediaDir.path}/pic1.png').writeAsBytes([1, 2, 3]);
      await File('${mediaDir.path}/pic2.png').writeAsBytes([4, 5, 6]);
      final db = AnkiDatabase(InMemoryDatabaseBackend());
      final noteType = NoteType(
        id: 1000,
        name: 'Pic',
        qfmt: '<img src="{{Pic}}">',
        afmt: '{{FrontSide}}<hr><img src="{{BackPic}}">',
        css: '',
        fieldNames: const ['Pic', 'BackPic'],
      );
      final note1 = Note(id: 1, mid: 1, flds: 'pic1.png\x1fpic2.png');
      final note2 = Note(id: 2, mid: 1, flds: 'pic2.png\x1fpic1.png');
      const card1 = Card(
        id: 1,
        nid: 1,
        did: 1,
        ord: 0,
        due: 1,
        ivl: 1,
        type: 2,
        queue: 2,
        stability: 1.0,
        difficulty: 5.0,
      );
      const card2 = Card(
        id: 2,
        nid: 2,
        did: 1,
        ord: 0,
        due: 1,
        ivl: 1,
        type: 2,
        queue: 2,
        stability: 1.0,
        difficulty: 5.0,
      );
      await NoteTypeRepository(db).insert(noteType);
      await NoteRepository(db).insert(note1);
      await NoteRepository(db).insert(note2);
      await CardRepository(db).insert(card1);
      await CardRepository(db).insert(card2);

      final store = MediaStore(directory: mediaDir);
      var healthy = true;
      final server = LocalMediaServer(store, healthProbe: (_) async => healthy);
      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'Test'),
        entries: [
          ReviewEntry(card: card1, note: note1, noteType: noteType),
          ReviewEntry(card: card2, note: note2, noteType: noteType),
        ],
        mediaStore: store,
        mediaServer: server,
      );
      addTearDown(() async => session.close());

      await session.start();
      final port1 = session.mediaBaseUri!.port;

      // Simulate server socket dying while lingering on card 1 question side.
      healthy = false;
      var notifyCount = 0;
      session.addListener(() => notifyCount++);
      session.reveal();
      await flushMicrotasks();
      final port2 = session.mediaBaseUri!.port;
      expect(port2, isNot(port1));
      expect(session.revealed, isTrue);
      expect(notifyCount, greaterThanOrEqualTo(2));

      // Simulate server becoming unhealthy again before advancing to card 2.
      healthy = false;
      await session.grade(Rating.good);
      final port3 = session.mediaBaseUri!.port;
      expect(port3, isNot(port2));
      expect(session.current?.card.id, 2);
      expect(session.reviewedCount, 1);
      expect(session.grades, hasLength(1));
      expect(session.grades.single.cardId, 1);
      expect(session.grades.single.rating, Rating.good);

      // Verify card 2's image URI points to the recovered server port and
      // the server stays healthy on the new port. (TestWidgetsFlutterBinding
      // blocks real HttpClient sockets with status 400 in this file; full
      // loopback byte streaming is verified in test/media/media_store_test.dart.)
      expect(session.isServerRunning, isTrue);
      expect(session.mediaBaseUri!.resolve('pic2.png').port, port3);
      expect(
        session.renderQuestion(),
        contains('pic2.png'),
      );
    });

    testWidgets(
        'resuming from background recovers media server, preserves state and avoids duplicate autoplay',
        (tester) async {
      File('${mediaDir.path}/word.mp3').writeAsStringSync('');
      File('${mediaDir.path}/pic.png').writeAsBytesSync([9, 8, 7]);
      final player = FakePlayer();
      final store = MediaStore(directory: mediaDir);
      var healthy = true;
      final server = LocalMediaServer(store, healthProbe: (_) async => healthy);
      final db = AnkiDatabase(InMemoryDatabaseBackend());
      final card = refCard();
      final note = Note(
        id: 1,
        mid: 1,
        flds: 'afraid [sound:word.mp3]\x1f<img src="pic.png">',
      );
      final noteType = soundNoteType();
      await NoteTypeRepository(db).insert(noteType);
      await NoteRepository(db).insert(note);
      await CardRepository(db).insert(card);

      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'Test'),
        entries: [ReviewEntry(card: card, note: note, noteType: noteType)],
        mediaStore: store,
        mediaServer: server,
        audioService: AudioService(store: store, player: player),
      );
      addTearDown(() async => session.close());
      await tester.runAsync(() => session.start());
      final initialPort = session.mediaBaseUri!.port;

      var hostBuildCount = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ReviewPage(
            session: session,
            pageHost: (context, html, bridge) {
              hostBuildCount++;
              return SingleChildScrollView(child: Text(html));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(player.played, hasLength(1));

      // Flip to answer side with typed answer, then background the app while
      // the media server dies.
      session.reveal(typedAnswer: 'affraid');
      await tester.pumpAndSettle();
      final buildsBeforeBackground = hostBuildCount;

      healthy = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      await tester.runAsync(() async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();

      expect(session.mediaBaseUri!.port, isNot(initialPort));
      expect(hostBuildCount, greaterThan(buildsBeforeBackground));
      expect(session.current?.card.id, card.id);
      expect(session.revealed, isTrue);
      expect(session.typedAnswer, 'affraid');
      expect(session.reviewedCount, 0);
      expect(session.grades, isEmpty);
      expect(player.played, hasLength(1));
    });

    testWidgets(
        'backgrounding while tab is hidden defers resume recovery until tab becomes visible',
        (tester) async {
      final store = MediaStore(directory: mediaDir);
      var healthy = true;
      final server = LocalMediaServer(store, healthProbe: (_) async => healthy);
      final db = AnkiDatabase(InMemoryDatabaseBackend());
      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'Test'),
        entries: [
          ReviewEntry(
            card: refCard(),
            note: testNote(),
            noteType: plainNoteType(),
          ),
        ],
        mediaStore: store,
        mediaServer: server,
      );
      addTearDown(() async => session.close());
      await tester.runAsync(() => session.start());
      final initialPort = session.mediaBaseUri!.port;

      final visible = ValueNotifier<bool>(false);
      addTearDown(visible.dispose);
      // Note: session tearDown must close directly without tester.runAsync.
      var hostBuildCount = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ReviewPage(
            session: session,
            hostVisible: visible,
            pageHost: (context, html, bridge) {
              hostBuildCount++;
              return SingleChildScrollView(child: Text(html));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final buildsBefore = hostBuildCount;

      healthy = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      // Still hidden -> not yet recovered.
      expect(session.mediaBaseUri!.port, initialPort);
      expect(hostBuildCount, buildsBefore);

      // Switching back to the review tab triggers deferred recovery.
      await tester.runAsync(() async {
        visible.value = true;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(session.mediaBaseUri!.port, isNot(initialPort));
      expect(hostBuildCount, greaterThan(buildsBefore));
    });

    testWidgets(
        '_WebViewHost recovers from WebContent termination, image error, and preserves input draft across resume',
        (tester) async {
      final fakePlatform = _FakeWebViewPlatform();
      WebViewPlatform.instance = fakePlatform;
      addTearDown(() {
        fakePlatform.failCreation = true;
      });

      File('${mediaDir.path}/pic.png').writeAsBytesSync([1, 2, 3]);
      File('${mediaDir.path}/word.mp3').writeAsStringSync('');
      final player = FakePlayer();
      final store = MediaStore(directory: mediaDir);
      var healthy = true;
      final server = LocalMediaServer(store, healthProbe: (_) async => healthy);
      final db = AnkiDatabase(InMemoryDatabaseBackend());
      final noteType = NoteType(
        id: 1000,
        name: 'TypePic',
        qfmt: '{{type:Word}}<img src="pic.png">[sound:word.mp3]',
        afmt: '{{FrontSide}}<hr>{{Meaning}}',
        css: '',
        fieldNames: const ['Word', 'Meaning'],
      );
      final note = Note(id: 1, mid: 1, flds: 'afraid\x1f害怕');
      final card = refCard();
      await NoteTypeRepository(db).insert(noteType);
      await NoteRepository(db).insert(note);
      await CardRepository(db).insert(card);

      final translationService = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: _FakeReviewTranslator(),
        languageIdBackend: _FakeReviewLangId(),
        cacheStore: InMemoryTranslationCache(),
        networkStatusProvider: _FakeReviewNetwork(NetworkConnectionType.wifi),
      );
      await tester.runAsync(() => translationService.ensureAvailabilityChecked());
      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'Test'),
        entries: [ReviewEntry(card: card, note: note, noteType: noteType)],
        mediaStore: store,
        mediaServer: server,
        audioService: AudioService(store: store, player: player),
        translationService: translationService,
      );
      addTearDown(() async {
        await session.close();
        await translationService.dispose();
      });
      await tester.runAsync(() => session.start());
      final initialPort = session.mediaBaseUri!.port;

      await tester.pumpWidget(
        MaterialApp(home: ReviewPage(session: session)),
      );
      await tester.pumpAndSettle();

      final controller = fakePlatform.lastController!;
      expect(controller.loadedHtmls, hasLength(1));
      expect(controller.loadedBaseUrls.single, session.mediaBaseUri.toString());

      // Finish initial load -> runtime & translation injection scripts run.
      controller.delegate!.triggerPageFinished('http://127.0.0.1:$initialPort/');
      await tester.pump();
      await tester.pump();
      expect(
        controller.executedJs.any((js) => js.contains('window.__mjHostRuntime')),
        isTrue,
      );
      expect(
        controller.executedJs.any((js) => js.contains('window.__mjTranslate')),
        isTrue,
      );

      // Verify audio bridge channel works.
      controller.emitChannelMessage(
        'MemoBridgeChannel',
        jsonEncode({'type': 'playAudio', 'src': 'word.mp3'}),
      );
      await tester.pump();
      expect(player.played.length, greaterThanOrEqualTo(2));

      // Record user's unsubmitted draft input via MemoHostChannel.
      controller.emitChannelMessage(
        'MemoHostChannel',
        jsonEncode({'type': 'draftInput', 'value': 'affr'}),
      );
      expect(session.typedAnswer, isNull);

      // 1. Simulate WebContent process termination -> schedules recovery reload.
      healthy = false;
      final loadsBeforeTermination = controller.loadedHtmls.length;
      controller.delegate!.triggerWebResourceError(
        const WebResourceError(
          errorCode: 2,
          description: 'WebContent process terminated',
          errorType: WebResourceErrorType.webContentProcessTerminated,
          isForMainFrame: true,
        ),
      );
      await tester.pump(const Duration(milliseconds: 60));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      final portAfterTermination = session.mediaBaseUri!.port;
      expect(portAfterTermination, isNot(initialPort));
      expect(controller.loadedHtmls.length, greaterThan(loadsBeforeTermination));
      expect(
        controller.loadedBaseUrls.last,
        session.mediaBaseUri.toString(),
      );

      // Re-finishing load restores the draft input and re-injects translation.
      controller.executedJs.clear();
      controller.delegate!
          .triggerPageFinished('http://127.0.0.1:$portAfterTermination/');
      await tester.pump();
      await tester.pump();
      expect(
        controller.executedJs.any((js) => js.contains('"affr"')),
        isTrue,
      );
      expect(
        controller.executedJs.any((js) => js.contains('window.__mjTranslate')),
        isTrue,
      );
      expect(session.revealed, isFalse);

      // 2. Simulate missing/external image errors -> must NOT restart server.
      final loadsBeforeIgnore = controller.loadedHtmls.length;
      controller.emitChannelMessage(
        'MemoHostChannel',
        jsonEncode({'type': 'mediaError', 'src': 'nonexistent.png'}),
      );
      controller.emitChannelMessage(
        'MemoHostChannel',
        jsonEncode({'type': 'mediaError', 'src': 'https://example.com/a.png'}),
      );
      await tester.pump();
      await tester.pump();
      expect(session.mediaBaseUri!.port, portAfterTermination);
      expect(controller.loadedHtmls.length, loadsBeforeIgnore);

      // 3. Simulate local existing image error -> force restarts server & reloads,
      // and caps retries so repeated errors cannot loop indefinitely.
      healthy = true;
      controller.emitChannelMessage(
        'MemoHostChannel',
        jsonEncode({
          'type': 'mediaError',
          'src': 'http://127.0.0.1:$portAfterTermination/pic.png',
        }),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      final portAfterMediaError1 = session.mediaBaseUri!.port;
      expect(portAfterMediaError1, isNot(portAfterTermination));
      expect(controller.loadedHtmls.length, greaterThan(loadsBeforeIgnore));
      expect(controller.loadedBaseUrls.last, session.mediaBaseUri.toString());

      controller.emitChannelMessage(
        'MemoHostChannel',
        jsonEncode({
          'type': 'mediaError',
          'src': 'http://127.0.0.1:$portAfterMediaError1/pic.png',
        }),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
      final portAfterMediaError2 = session.mediaBaseUri!.port;
      expect(portAfterMediaError2, isNot(portAfterMediaError1));
      final loadsAfterMediaRetry2 = controller.loadedHtmls.length;

      // Third media error on the same card/render is capped (no loop).
      controller.emitChannelMessage(
        'MemoHostChannel',
        jsonEncode({
          'type': 'mediaError',
          'src': 'http://127.0.0.1:$portAfterMediaError2/pic.png',
        }),
      );
      await tester.pump();
      await tester.pump();
      expect(session.mediaBaseUri!.port, portAfterMediaError2);
      expect(controller.loadedHtmls.length, loadsAfterMediaRetry2);

      // 4. Simulate background -> foreground resume -> reloads and keeps draft.
      final loadsBeforeResume = controller.loadedHtmls.length;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pumpAndSettle();
      expect(controller.loadedHtmls.length, greaterThan(loadsBeforeResume));
      controller.executedJs.clear();
      controller.delegate!
          .triggerPageFinished('http://127.0.0.1:$portAfterMediaError2/');
      await tester.pump();
      await tester.pump();
      expect(controller.executedJs.any((js) => js.contains('"affr"')), isTrue);
      expect(session.reviewedCount, 0);
      expect(session.grades, isEmpty);
    });
  });

  group('BUG-01: openFirstDeck skips empty/completed decks', () {
    test('skips 0-card Default and completed decks, opens first due deck',
        () async {
      final base = await Directory.systemTemp.createTemp('memo-open-first-');
      addTearDown(() async {
        if (await base.exists()) await base.delete(recursive: true);
      });
      final mediaDirectory = Directory('${base.path}/media');
      final dbPath = '${base.path}/collection.db';
      final db = AnkiDatabase.openFile(dbPath);
      final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      await db.setMeta('crt', nowSeconds - 10 * 86400);
      await DeckRepository(db).insert(Deck(id: 1, name: 'Default'));
      await DeckRepository(db).insert(Deck(id: 2, name: 'DoneDeck'));
      await DeckRepository(db).insert(Deck(id: 3, name: 'DueDeck'));
      await NoteTypeRepository(db).insert(plainNoteType());
      await NoteRepository(db).insert(testNote());
      // DoneDeck has a review card due in the future (day 99)
      await CardRepository(db).insert(
        const Card(id: 10, nid: 1, did: 2, ord: 0, type: 2, queue: 2, due: 99),
      );
      // DueDeck has a due new card
      await CardRepository(db).insert(
        const Card(id: 11, nid: 1, did: 3, ord: 0, type: 0, queue: 0, due: 0),
      );
      await db.close();

      final session = await ReviewSession.openFirstDeck(
        dbPath: dbPath,
        mediaDirectory: mediaDirectory,
      );
      expect(session, isNotNull);
      addTearDown(() async => session!.close());
      expect(session!.deck.id, 3);
      expect(session.entries.map((e) => e.card.id), [11]);

      // Direct open on empty Default still opens Default as before
      final direct = await ReviewSession.open(
        dbPath: dbPath,
        mediaDirectory: mediaDirectory,
        deckId: 1,
      );
      addTearDown(direct.close);
      expect(direct.deck.id, 1);
      expect(direct.entries, isEmpty);
    });

    test('returns completion-ready session when all decks have 0 due cards and null when no decks exist',
        () async {
      final base = await Directory.systemTemp.createTemp('memo-all-done-');
      addTearDown(() async {
        if (await base.exists()) await base.delete(recursive: true);
      });
      final mediaDirectory = Directory('${base.path}/media');
      final dbPath = '${base.path}/collection.db';
      final db = AnkiDatabase.openFile(dbPath);
      await db.close();

      expect(
        await ReviewSession.openFirstDeck(
          dbPath: dbPath,
          mediaDirectory: mediaDirectory,
        ),
        isNull,
      );

      final db2 = AnkiDatabase.openFile(dbPath);
      final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      await db2.setMeta('crt', nowSeconds - 10 * 86400);
      await DeckRepository(db2).insert(Deck(id: 1, name: 'Default'));
      await DeckRepository(db2).insert(Deck(id: 2, name: 'DoneDeck'));
      await NoteTypeRepository(db2).insert(plainNoteType());
      await NoteRepository(db2).insert(testNote());
      await CardRepository(db2).insert(
        const Card(id: 10, nid: 1, did: 2, ord: 0, type: 2, queue: 2, due: 99),
      );
      await db2.close();

      final session = await ReviewSession.openFirstDeck(
        dbPath: dbPath,
        mediaDirectory: mediaDirectory,
      );
      expect(session, isNotNull);
      addTearDown(() async => session!.close());
      expect(session!.deck.id, 2);
      expect(session.isComplete, isTrue);
    });
  });

  group('BUG-05: WebView translation keeps active token across model download', () {
    testWidgets('first click triggering model download translates without cleanup or token reset, retries after failure, and cleans up on delete',
        (tester) async {
      final prevPlatform = WebViewPlatform.instance;
      final fakePlatform = _FakeWebViewPlatform();
      WebViewPlatform.instance = fakePlatform;
      addTearDown(() {
        WebViewPlatform.instance = prevPlatform;
      });

      final base = Directory.systemTemp.createTempSync('memo-bug05-wv-');
      addTearDown(() {
        if (base.existsSync()) base.deleteSync(recursive: true);
      });
      final mediaDir = Directory('${base.path}/media')..createSync();
      final db = AnkiDatabase(InMemoryDatabaseBackend());
      await DeckRepository(db).insert(Deck(id: 1, name: 'English'));
      await NoteTypeRepository(db).insert(plainNoteType());
      await NoteRepository(db).insert(
        Note(id: 1, guid: 'g1', mid: 1, flds: 'Hello world.\x1f你好世界'),
      );
      await CardRepository(db).insert(
        const Card(id: 1, nid: 1, did: 1, ord: 0, type: 0, queue: 0),
      );

      final translator = _FakeReviewTranslator()
        ..downloaded.remove(TranslateLanguage.chinese);
      final translationService = TranslationService(
        settingsStore: TranslationSettingsStore(deviceLocaleTag: 'zh-CN'),
        translatorBackend: translator,
        languageIdBackend: _FakeReviewLangId(),
        cacheStore: InMemoryTranslationCache(),
        networkStatusProvider: _FakeReviewNetwork(NetworkConnectionType.wifi),
      );
      await tester.runAsync(() => translationService.ensureAvailabilityChecked());

      final session = ReviewSession(
        db: db,
        deck: Deck(id: 1, name: 'English'),
        entries: [
          ReviewEntry(
            card: const Card(id: 1, nid: 1, did: 1, ord: 0, type: 0, queue: 0),
            note: Note(id: 1, guid: 'g1', mid: 1, flds: 'Hello world.\x1f你好世界'),
            noteType: plainNoteType(),
          ),
        ],
        mediaStore: MediaStore(directory: mediaDir),
        audioService: AudioService(
          store: MediaStore(directory: mediaDir),
          player: FakePlayer(),
        ),
        translationService: translationService,
      );
      addTearDown(() async {
        await session.close();
        await translationService.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(home: ReviewPage(session: session)),
      );
      await tester.pumpAndSettle();

      final controller = fakePlatform.lastController!;
      controller.delegate!.triggerPageFinished('about:blank');
      await tester.pump();
      await tester.pump();

      final token = session.translationController!.activeToken!;
      controller.executedJs.clear();

      // Register sentence
      controller.emitChannelMessage(
        'MemoBridgeChannel',
        jsonEncode({
          'type': 'translateRegister',
          'token': token,
          'items': [
            {'sid': 's0', 'text': 'Hello world.'},
          ],
        }),
      );
      await tester.pump();

      // 1. Failing download -> returns explicit error, token stays intact
      translator.failNextDownload = true;
      controller.emitChannelMessage(
        'MemoBridgeChannel',
        jsonEncode({
          'type': 'translateRequest',
          'token': token,
          'sid': 's0',
          'text': 'Hello world.',
        }),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      expect(session.translationController!.activeToken, token);
      expect(
        controller.executedJs.any((js) => js.contains('cleanup')),
        isFalse,
      );
      expect(
        controller.executedJs.any((js) => js.contains('"status":"error"')),
        isTrue,
      );

      // 2. Retry download succeeds -> notifyListeners fires inside download,
      // yet _WebViewHost must NOT re-inject or cleanup, so translated result lands!
      controller.executedJs.clear();
      translator.failNextDownload = false;
      controller.emitChannelMessage(
        'MemoBridgeChannel',
        jsonEncode({
          'type': 'translateRequest',
          'token': token,
          'sid': 's0',
          'text': 'Hello world.',
        }),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      expect(session.translationController!.activeToken, token);
      expect(
        controller.executedJs.any((js) => js.contains('cleanup')),
        isFalse,
      );
      expect(
        controller.executedJs.any(
          (js) =>
              js.contains('"status":"translated"') &&
              js.contains('[zh] Hello world.'),
        ),
        isTrue,
      );

      // 3. Deleting target model still triggers cleanup, and selecting a new
      // target language re-injects with a new token.
      controller.executedJs.clear();
      await tester.runAsync(
        () => translationService.deleteDownloadedModel(TranslateLanguage.chinese),
      );
      await tester.pump();
      expect(
        controller.executedJs.any((js) => js.contains('cleanup')),
        isTrue,
      );

      controller.executedJs.clear();
      await tester.runAsync(
        () => translationService.settingsStore
            .selectTargetLanguage(TranslateLanguage.japanese),
      );
      await tester.pump();
      await tester.pump();
      expect(session.translationController!.activeToken, isNotNull);
      expect(session.translationController!.activeToken, isNot(token));
      expect(
        controller.executedJs.any((js) => js.contains('window.__mjTranslate')),
        isTrue,
      );
    });
  });
}

class _FakeWebViewPlatform extends WebViewPlatform {
  bool failCreation = false;
  _FakePlatformWebViewController? lastController;

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) {
    if (failCreation) {
      throw UnimplementedError('WebView unavailable');
    }
    final controller = _FakePlatformWebViewController(params);
    lastController = controller;
    return controller;
  }

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) {
    return _FakePlatformNavigationDelegate(params);
  }

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) {
    return _FakePlatformWebViewWidget(params);
  }
}

class _FakePlatformWebViewWidget extends PlatformWebViewWidget {
  _FakePlatformWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

class _FakePlatformNavigationDelegate extends PlatformNavigationDelegate {
  _FakePlatformNavigationDelegate(super.params) : super.implementation();

  PageEventCallback? _onPageFinished;
  WebResourceErrorCallback? _onWebResourceError;

  @override
  Future<void> setOnNavigationRequest(
    NavigationRequestCallback onNavigationRequest,
  ) async {}

  @override
  Future<void> setOnPageStarted(PageEventCallback onPageStarted) async {}

  @override
  Future<void> setOnPageFinished(PageEventCallback onPageFinished) async {
    _onPageFinished = onPageFinished;
  }

  @override
  Future<void> setOnHttpError(HttpResponseErrorCallback onHttpError) async {}

  @override
  Future<void> setOnProgress(ProgressCallback onProgress) async {}

  @override
  Future<void> setOnWebResourceError(
    WebResourceErrorCallback onWebResourceError,
  ) async {
    _onWebResourceError = onWebResourceError;
  }

  @override
  Future<void> setOnUrlChange(UrlChangeCallback onUrlChange) async {}

  @override
  Future<void> setOnHttpAuthRequest(
    HttpAuthRequestCallback onHttpAuthRequest,
  ) async {}

  @override
  Future<void> setOnSSlAuthError(SslAuthErrorCallback onSslAuthError) async {}

  void triggerPageFinished(String url) {
    _onPageFinished?.call(url);
  }

  void triggerWebResourceError(WebResourceError error) {
    _onWebResourceError?.call(error);
  }
}

class _FakePlatformWebViewController extends PlatformWebViewController {
  _FakePlatformWebViewController(super.params) : super.implementation();

  _FakePlatformNavigationDelegate? delegate;
  final Map<String, void Function(JavaScriptMessage)> channels = {};
  final List<String> loadedHtmls = [];
  final List<String?> loadedBaseUrls = [];
  final List<String> executedJs = [];

  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}

  @override
  Future<void> setBackgroundColor(Color color) async {}

  @override
  Future<void> setPlatformNavigationDelegate(
    PlatformNavigationDelegate handler,
  ) async {
    delegate = handler as _FakePlatformNavigationDelegate;
  }

  @override
  Future<void> addJavaScriptChannel(
    JavaScriptChannelParams javaScriptChannelParams,
  ) async {
    channels[javaScriptChannelParams.name] =
        javaScriptChannelParams.onMessageReceived;
  }

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async {
    loadedHtmls.add(html);
    loadedBaseUrls.add(baseUrl);
  }

  @override
  Future<void> runJavaScript(String javaScript) async {
    executedJs.add(javaScript);
  }

  void emitChannelMessage(String channelName, String message) {
    channels[channelName]?.call(JavaScriptMessage(message: message));
  }
}

class _FakeReviewNetwork implements NetworkStatusProvider {
  _FakeReviewNetwork(this.type);
  NetworkConnectionType type;

  @override
  Future<NetworkConnectionType> currentConnectionType() async => type;
}

class _FakeReviewTranslator implements TranslationEngineBackend {
  bool available = true;
  bool failNextDownload = false;
  final List<(TranslateLanguage, bool)> downloadCalls =
      <(TranslateLanguage, bool)>[];
  final Set<TranslateLanguage> downloaded = {
    TranslateLanguage.english,
    TranslateLanguage.chinese,
  };

  @override
  Future<bool> checkAvailability() async => available;

  @override
  Future<bool> isModelDownloaded(TranslateLanguage language) async =>
      downloaded.contains(language);

  @override
  Future<bool> downloadModel(
    TranslateLanguage language, {
    bool isWifiRequired = true,
  }) async {
    downloadCalls.add((language, isWifiRequired));
    if (failNextDownload) return false;
    downloaded.add(language);
    return true;
  }

  @override
  Future<bool> deleteModel(TranslateLanguage language) async {
    downloaded.remove(language);
    return true;
  }

  @override
  Future<String> translate({
    required String text,
    required TranslateLanguage source,
    required TranslateLanguage target,
  }) async =>
      '[${target.bcpCode}] $text';

  @override
  Future<void> dispose() async {}
}

class _FakeReviewLangId implements LanguageIdBackend {
  bool available = true;
  List<LanguageCandidate> candidates = const [
    LanguageCandidate(languageTag: 'en', confidence: 0.95),
  ];

  @override
  Future<bool> checkAvailability() async => available;

  @override
  Future<List<LanguageCandidate>> identifyPossibleLanguages(String text) async =>
      candidates;

  @override
  Future<void> dispose() async {}
}

/// Builds a minimal .apkg in [dir]: one Basic model (one
/// template), the given decks, one note per card nid, and the
/// given collection crt. Follows the dconf test's in-test build
/// pattern (deck_home_test.dart).
Future<String> buildPackage({
  required Directory dir,
  required String filename,
  required int crt,
  required Map<int, String> decks,
  required List<({int id, int nid, int did, int type, int due})> cards,
}) async {
  final collectionPath = '${dir.path}/$filename.sqlite';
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
      'name': 'Basic',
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
  final decksJson = jsonEncode({
    for (final entry in decks.entries)
      '${entry.key}': {'id': entry.key, 'name': entry.value},
  });
  src.execute(
    'INSERT INTO col (models, decks, dconf, crt) VALUES (?, ?, ?, ?)',
    [models, decksJson, null, crt],
  );
  for (final nid in cards.map((c) => c.nid).toSet()) {
    src.execute(
      'INSERT INTO notes (id, guid, mid, mod, usn, tags, flds) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [nid, 'g$nid', 1, 0, 0, '', 'front\x1fback'],
    );
  }
  for (final card in cards) {
    src.execute(
      'INSERT INTO cards (id, nid, did, ord, mod, usn, type, queue, due, ivl, factor, reps, lapses) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        card.id,
        card.nid,
        card.did,
        0,
        0,
        0,
        card.type,
        card.type == 2 ? 2 : 1,
        card.due,
        5,
        0,
        0,
        0,
      ],
    );
  }
  src.close();
  final collectionBytes = await File(collectionPath).readAsBytes();
  final archive = Archive()
    ..addFile(ArchiveFile(
      'collection.anki2',
      collectionBytes.length,
      collectionBytes,
    ))
    ..addFile(ArchiveFile('media', 2, utf8.encode('{}')));
  final packagePath = '${dir.path}/$filename';
  await File(packagePath).writeAsBytes(ZipEncoder().encode(archive));
  return packagePath;
}
