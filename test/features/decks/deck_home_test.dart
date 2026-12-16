import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart' hide Card;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/models.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/features/decks/deck_home.dart';
import 'package:memojourney/features/stats/stats.dart';
import 'package:memojourney/import/apkg_importer.dart';
import 'package:memojourney/theme/app_theme.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

/// Start of the local calendar day [daysAgo] days before [now].
DateTime _day(DateTime now, int daysAgo) {
  final today = DateTime(now.year, now.month, now.day);
  return today.subtract(Duration(days: daysAgo));
}

/// A revlog on [day] for card [cid] with interval [ivl] days.
/// Anki revlog ids are epoch milliseconds, so later days sort later.
Revlog _rev(int cid, DateTime day, {int ivl = 1, int ease = 3}) {
  return Revlog(
    id: day.millisecondsSinceEpoch + cid,
    cid: cid,
    ease: ease,
    ivl: ivl,
    type: 1,
  );
}

void main() {
  late AnkiDatabase db;

  setUp(() {
    db = AnkiDatabase(InMemoryDatabaseBackend());
  });

  tearDown(() async {
    await db.close();
  });

  group('scope boundaries (ruling R5)', () {
    test('create fills existing note type only', () {
      final repo = NoteRepository(db);
      expect(
        () => repo.createInNewType(),
        throwsA(isA<UnsupportedError>()),
      );
    });

    test('edit changes fields only', () {
      final repo = NoteRepository(db);
      expect(
        () => repo.editTemplate(),
        throwsA(isA<UnsupportedError>()),
      );
    });
  });

  group('create / edit within existing types', () {
    test('createInExistingType inserts when the type exists', () async {
      await NoteTypeRepository(db).insert(
        NoteType(id: 1000, name: 'Basic', fieldNames: const ['F', 'B']),
      );
      final id = await NoteRepository(db).createInExistingType(
        Note(mid: 1, flds: 'hello\x1f你好'),
      );
      final stored = await NoteRepository(db).getById(id);
      expect(stored, isNotNull);
      expect(stored!.fields, ['hello', '你好']);
    });

    test('createInExistingType rejects an unknown model id', () async {
      await expectLater(
        NoteRepository(db).createInExistingType(
          Note(mid: 99, flds: 'x'),
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('updateFields changes flds only', () async {
      final id = await NoteRepository(db).insert(
        Note(mid: 1, guid: 'g1', tags: 'tag', flds: 'old\x1f旧'),
      );
      await NoteRepository(db).updateFields(id, 'new\x1f新');
      final stored = await NoteRepository(db).getById(id);
      expect(stored, isNotNull);
      expect(stored!.flds, 'new\x1f新');
      expect(stored.mid, 1);
      expect(stored.guid, 'g1');
      expect(stored.tags, 'tag');
    });

    test('updateFields on a missing note fails', () async {
      await expectLater(
        NoteRepository(db).updateFields(404, 'x'),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('Stats.from', () {
    test('stats count streak and mastered', () {
      final now = DateTime.now();
      final logs = <Revlog>[
        _rev(1, _day(now, 0)),
        _rev(2, _day(now, 1)),
        _rev(3, _day(now, 2)),
        for (var cid = 10; cid < 130; cid++) _rev(cid, _day(now, 0), ivl: 30),
        _rev(200, _day(now, 0), ivl: 5),
      ];
      final stats = Stats.from(logs, now: now);
      expect(stats.dayStreak, 3);
      expect(stats.mastered, 120);
    });

    test('streak breaks on a gap and goes stale', () {
      final now = DateTime.now();
      expect(
        Stats.from([_rev(1, _day(now, 0)), _rev(2, _day(now, 3))], now: now)
            .dayStreak,
        1,
      );
      expect(
        Stats.from([_rev(1, _day(now, 5))], now: now).dayStreak,
        0,
      );
    });

    test('mastered uses the latest revlog per card', () {
      final now = DateTime.now();
      final logs = <Revlog>[
        _rev(1, _day(now, 2), ivl: 2),
        _rev(1, _day(now, 0), ivl: 30),
        _rev(2, _day(now, 2), ivl: 30),
        _rev(2, _day(now, 0), ivl: 5),
      ];
      expect(Stats.from(logs, now: now).mastered, 1);
    });

    test('points count reviews, reviewedToday counts today', () {
      final now = DateTime.now();
      final logs = <Revlog>[
        _rev(1, _day(now, 0)),
        _rev(2, _day(now, 0)),
        _rev(3, _day(now, 1)),
      ];
      final stats = Stats.from(logs, now: now);
      expect(stats.totalReviews, 3);
      expect(stats.points, 3);
      expect(stats.reviewedToday, 2);
    });
  });

  group('DeckProgress', () {
    const todayAnkiDay = 100;
    const nowSeconds = 1700000000;

    test('due counting is type-aware (Task 7 anchor)', () {
      final deck = Deck(id: 1, name: 'D');
      final cards = <Card>[
        const Card(id: 1, did: 1, type: 0, due: 0),
        const Card(id: 2, did: 1, type: 2, due: 99),
        const Card(id: 3, did: 1, type: 2, due: 101),
        const Card(id: 4, did: 1, type: 3, due: nowSeconds - 60),
        const Card(id: 5, did: 1, type: 3, due: nowSeconds + 3600),
        const Card(id: 6, did: 1, type: 1, due: nowSeconds - 1),
        const Card(id: 7, did: 1, type: 9, due: 99999),
      ];
      final progress = DeckProgress.summarize(
        deck,
        cards,
        todayAnkiDay,
        nowSeconds,
      );
      expect(progress.total, 7);
      expect(progress.due, 5);
      expect(progress.newCount, 1);
      expect(progress.reviewDue, 4);
      expect(progress.progress, closeTo(2 / 7, 0.001));
    });

    test('empty deck has zero progress', () {
      final progress = DeckProgress.summarize(
        Deck(id: 1, name: 'D'),
        const [],
        todayAnkiDay,
        nowSeconds,
      );
      expect(progress.total, 0);
      expect(progress.due, 0);
      expect(progress.progress, 0.0);
    });
  });

  group('deck tree', () {
    test('subdecks group under their parent', () {
      final summaries = <DeckProgress>[
        DeckProgress(deck: Deck(id: 1, name: 'A'), total: 10, due: 2),
        DeckProgress(deck: Deck(id: 2, name: 'A::B'), total: 4, due: 1),
        DeckProgress(deck: Deck(id: 3, name: 'A::C'), total: 6, due: 1),
        DeckProgress(deck: Deck(id: 4, name: 'D'), total: 3, due: 3),
      ];
      final tree = buildDeckTree(summaries);
      expect(tree.map((n) => n.name), ['A', 'D']);
      expect(tree[0].children.map((n) => n.name), ['B', 'C']);
      expect(tree[0].summary, isNotNull);
      expect(tree[1].children, isEmpty);
    });
  });

  group('parent aggregate counts', () {
    DeckProgress summary(int id, String name, int total, int due) {
      return DeckProgress(
        deck: Deck(id: id, name: name),
        total: total,
        due: due,
      );
    }

    test('three levels aggregate recursively', () {
      final tree = buildDeckTree([
        summary(1, 'A', 10, 2),
        summary(2, 'A::B', 20, 3),
        summary(3, 'A::B::C', 30, 4),
      ]);
      final a = tree.single;
      expect(a.aggregateDue, 9);
      expect(a.aggregateTotal, 60);
      expect(a.aggregateProgress, closeTo(51 / 60, 0.001));
      final b = a.children.single;
      expect(b.aggregateDue, 7);
      expect(b.aggregateTotal, 50);
    });

    testWidgets('synthetic parent shows aggregate counts', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: [
              summary(2, 'A::B', 20, 3),
              summary(3, 'A::C', 30, 4),
            ],
          ),
        ),
      );
      // No own deck for A, yet its collapsed row shows the sum.
      expect(find.text('A'), findsOneWidget);
      expect(find.text('待复习 7 · 共 50 张'), findsOneWidget);
      expect(find.text('B'), findsNothing);
    });

    testWidgets('three-level parent row shows aggregate', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: [
              summary(1, 'A', 10, 2),
              summary(2, 'A::B', 20, 3),
              summary(3, 'A::B::C', 30, 4),
            ],
          ),
        ),
      );
      expect(find.text('待复习 9 · 共 60 张'), findsOneWidget);
      await tester.tap(find.text('A'));
      await tester.pumpAndSettle();
      expect(find.text('待复习 7 · 共 50 张'), findsOneWidget);
    });
  });

  group('DeckHome widget', () {
    DeckProgress summary(int id, String name, int total, int due) {
      return DeckProgress(
        deck: Deck(id: id, name: name),
        total: total,
        due: due,
      );
    }

    testWidgets('renders decks, due counts and create capsule',
        (tester) async {
      var created = false;
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: [
              summary(1, 'GRE', 100, 20),
              summary(2, 'GRE::红宝书', 50, 5),
            ],
            onCreateDeck: () => created = true,
          ),
        ),
      );
      expect(find.text('GRE'), findsOneWidget);
      // Parent row aggregates its subdecks: GRE 100/20 + 红宝书
      // 50/5 => 待复习 25 · 共 150 张 (not the parent's own 20/100).
      expect(find.text('待复习 25 · 共 150 张'), findsOneWidget);
      // Task 12: parents collapse by default — expand first.
      expect(find.text('红宝书'), findsNothing);
      await tester.tap(find.text('GRE'));
      await tester.pumpAndSettle();
      expect(find.text('红宝书'), findsOneWidget);
      expect(find.text('待复习 5 · 共 50 张'), findsOneWidget);
      expect(find.text('新建牌组'), findsOneWidget);
      await tester.tap(find.text('新建牌组'));
      expect(created, isTrue);
    });

    testWidgets('empty state shows create-deck entry in Draft E style and fires callback',
        (tester) async {
      var created = false;
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: const [],
            onCreateDeck: () => created = true,
          ),
        ),
      );
      expect(find.text('暂无牌组，请先导入'), findsOneWidget);
      expect(find.text('新建牌组'), findsOneWidget);

      final createText = tester.widget<Text>(find.text('新建牌组'));
      expect(createText.style?.color, AppTheme.ink900);
      final createContainer = tester.widget<Container>(
        find.ancestor(
          of: find.text('新建牌组'),
          matching: find.byType(Container),
        ).first,
      );
      final createDec = createContainer.decoration! as BoxDecoration;
      expect(createDec.color, Colors.transparent);
      expect(
        createDec.border,
        Border.all(color: AppTheme.outlineButtonBorder, width: 1.25),
      );
      expect(
        createDec.borderRadius,
        BorderRadius.circular(AppTheme.controlRadius),
      );

      await tester.tap(find.text('新建牌组'));
      expect(created, isTrue);
    });
  });

  group('Task R2: greeting + queue track', () {
    DeckProgress summary(int id, String name, int total, int due,
        [int newCount = 0]) {
      return DeckProgress(
        deck: Deck(id: id, name: name),
        total: total,
        due: due,
        newCount: newCount,
      );
    }

    // Greeting due = sum of deck dues.
    Widget deckHomeWithDue(int due) {
      return MaterialApp(
        home: DeckHome(
          decks: [summary(1, 'GRE', due + 10, due)],
          now: DateTime(2026, 12, 12, 8, 30),
        ),
      );
    }

    // Queue params are decoupled from the decks (RUL-4): the
    // greeting due count (15) stays distinct from the queue
    // remaining (42), so find.text('42') is unique to the queue
    // track. Tiles (12 / 3 / 1 / 0) never equal 26 or 42 either.
    Widget deckHomeWithQueue({required int reviewed, required int total}) {
      return MaterialApp(
        home: DeckHome(
          decks: [summary(1, 'GRE', 30, 15, 3)],
          queueReviewed: reviewed,
          queueTotal: total,
          now: DateTime(2026, 12, 12, 8, 30),
        ),
      );
    }

    testWidgets('greeting names today\'s due count', (tester) async {
      await tester.pumpWidget(deckHomeWithDue(42));
      expect(find.textContaining('42'), findsWidgets);
      expect(find.text('早上好'), findsOneWidget);
    });

    testWidgets('queue track shows reviewed and remaining', (tester) async {
      await tester.pumpWidget(deckHomeWithQueue(reviewed: 26, total: 68));
      expect(find.text('26'), findsOneWidget);
      expect(find.text('42'), findsOneWidget);
    });
  });

  group('local-time greeting', () {
    test('greetingForTime maps all five time bands and boundaries', () {
      expect(greetingForTime(DateTime(2026, 12, 12, 0, 0)), '夜深了');
      expect(greetingForTime(DateTime(2026, 12, 12, 4, 59)), '夜深了');
      expect(greetingForTime(DateTime(2026, 12, 12, 5, 0)), '早上好');
      expect(greetingForTime(DateTime(2026, 12, 12, 10, 59)), '早上好');
      expect(greetingForTime(DateTime(2026, 12, 12, 11, 0)), '中午好');
      expect(greetingForTime(DateTime(2026, 12, 12, 12, 59)), '中午好');
      expect(greetingForTime(DateTime(2026, 12, 12, 13, 0)), '下午好');
      expect(greetingForTime(DateTime(2026, 12, 12, 17, 59)), '下午好');
      expect(greetingForTime(DateTime(2026, 12, 12, 18, 0)), '晚上好');
      expect(greetingForTime(DateTime(2026, 12, 12, 22, 59)), '晚上好');
      expect(greetingForTime(DateTime(2026, 12, 12, 23, 0)), '夜深了');
      expect(greetingForTime(DateTime(2026, 12, 12, 23, 59)), '夜深了');
    });

    testWidgets('DeckHome displays greeting for the provided local time',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: [
              DeckProgress(
                deck: Deck(id: 1, name: 'GRE'),
                total: 20,
                due: 5,
              ),
            ],
            now: DateTime(2026, 12, 12, 23, 30),
          ),
        ),
      );
      expect(find.text('夜深了'), findsOneWidget);
      expect(find.text('早上好'), findsNothing);
    });
  });

  group('Draft E (E2): hero card, count tiles, start review button', () {
    testWidgets(
        'hero title shows due count with heroTitle style and keeps greeting eyebrow',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: [
              DeckProgress(
                deck: Deck(id: 1, name: 'GRE'),
                total: 52,
                due: 42,
              ),
            ],
            now: DateTime(2026, 12, 12, 8, 30),
          ),
        ),
      );
      expect(find.text('早上好'), findsOneWidget);
      final titleFinder = find.text('今天有 42 张待复习');
      expect(titleFinder, findsOneWidget);
      final titleText = tester.widget<Text>(titleFinder);
      expect(titleText.style, AppTheme.heroTitle);
    });

    testWidgets(
        'four count tiles show due/new/top-level-decks/reviewedToday and raised card styling',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: [
              DeckProgress(
                deck: Deck(id: 1, name: 'D1'),
                total: 10,
                due: 6,
                newCount: 2,
              ),
              DeckProgress(
                deck: Deck(id: 2, name: 'D1::Sub1'),
                total: 12,
                due: 5,
                newCount: 1,
              ),
              DeckProgress(
                deck: Deck(id: 3, name: 'D2'),
                total: 15,
                due: 7,
                newCount: 4,
              ),
              DeckProgress(
                deck: Deck(id: 4, name: 'D3::SubA'),
                total: 20,
                due: 6,
                newCount: 1,
              ),
            ],
            reviewedToday: 33,
            queueReviewed: 50,
            queueTotal: 110,
            now: DateTime(2026, 12, 12, 14, 0),
          ),
        ),
      );
      expect(find.text('待复习'), findsOneWidget);
      expect(find.text('新卡'), findsOneWidget);
      expect(find.text('牌组'), findsOneWidget);
      expect(find.text('已完成'), findsOneWidget);

      // reviewDue = (6-2) + (5-1) + (7-4) + (6-1) = 4 + 4 + 3 + 5 = 16
      // newCount = 2 + 1 + 4 + 1 = 8
      // top-level decks = 3 (D1, D2, D3; D1::Sub1 is not a top-level deck)
      // done = reviewedToday = 33
      // hero title = 16 + 8 = 24
      expect(find.text('16'), findsOneWidget);
      expect(find.text('8'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.text('33'), findsOneWidget);
      expect(find.text('今天有 24 张待复习'), findsOneWidget);

      final tileContainer = tester.widget<Container>(
        find.ancestor(
          of: find.text('待复习'),
          matching: find.byType(Container),
        ).first,
      );
      final decoration = tileContainer.decoration as BoxDecoration?;
      expect(decoration, isNotNull);
      expect(decoration!.color, AppTheme.card);
      expect(
        decoration.borderRadius,
        BorderRadius.circular(AppTheme.panelRadius),
      );
      expect(decoration.border, Border.all(color: AppTheme.hairline));
      expect(decoration.boxShadow, AppTheme.raisedSm);
    });

    testWidgets(
        'create deck button is outline secondary pill while start review stays dark primary pill',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: [
              DeckProgress(
                deck: Deck(id: 1, name: 'GRE'),
                total: 20,
                due: 5,
              ),
            ],
            now: DateTime(2026, 12, 12, 9, 0),
          ),
        ),
      );

      final createText = tester.widget<Text>(find.text('新建牌组'));
      expect(createText.style?.color, AppTheme.ink900);
      final createContainer = tester.widget<Container>(
        find.ancestor(
          of: find.text('新建牌组'),
          matching: find.byType(Container),
        ).first,
      );
      final createDec = createContainer.decoration! as BoxDecoration;
      expect(createDec.color, Colors.transparent);
      expect(createDec.gradient, isNull);
      expect(
        createDec.border,
        Border.all(color: AppTheme.outlineButtonBorder, width: 1.25),
      );
      expect(createDec.borderRadius, BorderRadius.circular(AppTheme.controlRadius));

      final reviewText = tester.widget<Text>(find.text('开始复习'));
      expect(reviewText.style?.color, AppTheme.primaryButtonText);
      final reviewContainer = tester.widget<Container>(
        find.ancestor(
          of: find.text('开始复习'),
          matching: find.byType(Container),
        ).first,
      );
      final reviewDec = reviewContainer.decoration! as BoxDecoration;
      expect(reviewDec.gradient, AppTheme.primaryButtonGradient);
    });

    testWidgets('DeckProgressBar enforces min width for tiny positive ratios',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DeckProgressBar(key: Key('zero'), value: 0.0),
                    DeckProgressBar(key: Key('tiny'), value: 3 / 600),
                    DeckProgressBar(key: Key('half'), value: 0.5),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      final zeroBar = find.byKey(const Key('zero'));
      expect(
        find.descendant(of: zeroBar, matching: find.byType(Container)),
        findsOneWidget,
      );

      final tinyBar = find.byKey(const Key('tiny'));
      final tinyContainers = find.descendant(
        of: tinyBar,
        matching: find.byType(Container),
      );
      expect(tinyContainers, findsNWidgets(2));
      final tinyFillRect = tester.getRect(tinyContainers.last);
      expect(tinyFillRect.width, greaterThanOrEqualTo(8.0));
      final tinyFillWidget = tester.widget<Container>(tinyContainers.last);
      final tinyFillDec = tinyFillWidget.decoration! as BoxDecoration;
      expect(
        tinyFillDec.borderRadius,
        BorderRadius.circular(AppTheme.controlRadius),
      );

      final halfBar = find.byKey(const Key('half'));
      final halfContainers = find.descendant(
        of: halfBar,
        matching: find.byType(Container),
      );
      expect(tester.getRect(halfContainers.last).width, closeTo(150.0, 0.1));
    });

    testWidgets('start review button opens first deck with due > 0 when due > 0',
        (tester) async {
      Deck? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: [
              DeckProgress(
                deck: Deck(id: 1, name: 'Done'),
                total: 10,
                due: 0,
              ),
              DeckProgress(
                deck: Deck(id: 2, name: 'FirstDue'),
                total: 10,
                due: 5,
              ),
              DeckProgress(
                deck: Deck(id: 3, name: 'SecondDue'),
                total: 10,
                due: 3,
              ),
            ],
            onOpenDeck: (d) => opened = d,
          ),
        ),
      );
      final buttonFinder = find.text('开始复习');
      expect(buttonFinder, findsOneWidget);
      await tester.tap(buttonFinder);
      await tester.pump();
      expect(opened?.name, 'FirstDue');
      expect(opened?.id, 2);
    });

    testWidgets('start review button is hidden when due == 0', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: [
              DeckProgress(
                deck: Deck(id: 1, name: 'Done'),
                total: 10,
                due: 0,
              ),
            ],
          ),
        ),
      );
      expect(find.text('开始复习'), findsNothing);
    });
  });

  group('imported deck options (col conf mapping)', () {
    test('deck conf links to its parsed deck config', () async {
      final tmp =
          await Directory.systemTemp.createTemp('memojourney-dconf-');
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
      final decks = jsonEncode({
        '1': {'id': 1, 'name': 'Default', 'conf': 7},
        '2': {'id': 2, 'name': 'Other'},
      });
      final dconf = jsonEncode({
        '7': {
          'id': 7,
          'name': 'Default',
          'new': {
            'delays': [1, 10],
            'ints': [1, 4, 7],
          },
          'lapse': {
            'delays': [10, 20],
          },
        },
      });
      src.execute(
        'INSERT INTO col (models, decks, dconf, crt) VALUES (?, ?, ?, ?)',
        [models, decks, dconf, 1700000000],
      );
      src.close();

      final collectionBytes = await File(collectionPath).readAsBytes();
      final archive = Archive()
        ..addFile(ArchiveFile(
          'collection.anki2',
          collectionBytes.length,
          collectionBytes,
        ))
        ..addFile(ArchiveFile('media', 2, utf8.encode('{}')));
      final packagePath = '${tmp.path}/dconf.apkg';
      await File(packagePath)
          .writeAsBytes(ZipEncoder().encode(archive));

      final mediaDir = Directory('${tmp.path}/media');
      await ApkgImporter(db: db, mediaDirectory: mediaDir)
          .import(packagePath);

      final deck = await DeckRepository(db).getById(1);
      expect(deck, isNotNull);
      expect(deck!.configId, 7);
      final config = await DeckConfigRepository(db).getById(7);
      expect(config, isNotNull);
      expect(config!.name, 'Default');
      expect(config.learningSteps,
          [const Duration(minutes: 1), const Duration(minutes: 10)]);
      expect(config.graduatingInterval, const Duration(days: 1));
      expect(config.lapseRelearningSteps,
          [const Duration(minutes: 10), const Duration(minutes: 20)]);
      final other = await DeckRepository(db).getById(2);
      expect(other, isNotNull);
      expect(other!.configId, isNull);
    });
  });

  group('Task 12: first launch, error card, Default filter, collapse', () {
    // Mock path_provider the way the Task 11 tab test does: the
    // loaders resolve getApplicationDocumentsDirectory to a fresh
    // scratch dir; real directory creation + sqlite I/O run inside
    // tester.runAsync (FakeAsync never completes them).
    void mockDocsDir(String docsDir) {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == 'getApplicationDocumentsDirectory') {
          return docsDir;
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
      });
    }

    Future<Directory> freshDocsDir(String tag) async {
      // Sync filesystem ops only: this helper runs in FakeAsync
      // zone, where awaited real I/O never completes. Fixed path
      // per test (same approach as the Task 11 tab test).
      final dir = Directory('/tmp/memo-t12-$tag');
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      dir.createSync(recursive: true);
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      return dir;
    }

    Future<void> pumpUntil(
      WidgetTester tester,
      Finder finder, {
      int maxRounds = 100,
    }) async {
      for (var i = 0; i < maxRounds; i++) {
        await tester.pump();
        if (finder.evaluate().isNotEmpty) return;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    DeckProgress summary(int id, String name, int total, [int due = 0]) {
      return DeckProgress(
        deck: Deck(id: id, name: name),
        total: total,
        due: due,
      );
    }

    testWidgets('first launch with a fresh docs dir shows no error',
        (tester) async {
      final docsDir = await freshDocsDir('fresh');
      mockDocsDir(docsDir.path);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          const MaterialApp(home: DeckHomeLoader()),
        );
        await pumpUntil(tester, find.text('暂无牌组，请先导入'));
      });
      expect(find.text('暂无牌组，请先导入'), findsOneWidget);
      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('code 14'), findsNothing);
    });

    testWidgets('forced load failure shows a card error with retry',
        (tester) async {
      final docsDir = await freshDocsDir('err');
      mockDocsDir(docsDir.path);
      // Block the database path with a directory: sqlite open on
      // it fails (root ignores chmod, so this is the blocker that
      // works here).
      final blocked =
          Directory('${docsDir.path}/memojourney/collection.db');
      blocked.createSync(recursive: true);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          const MaterialApp(home: DeckHomeLoader()),
        );
        await pumpUntil(tester, find.text('重试'));
      });
      expect(find.text('加载失败，请重试'), findsOneWidget);
      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('code 14'), findsNothing);
      // Retry really re-runs _load: unblock, tap retry, empty state.
      blocked.deleteSync();
      await tester.runAsync(() async {
        await tester.tap(find.text('重试'));
        await pumpUntil(tester, find.text('暂无牌组，请先导入'));
      });
      expect(find.text('暂无牌组，请先导入'), findsOneWidget);
    });

    testWidgets('empty Default is hidden, Default with cards stays',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(decks: [
            summary(1, 'Default', 0),
            summary(2, 'GRE', 10),
          ]),
        ),
      );
      expect(find.text('Default'), findsNothing);
      expect(find.text('GRE'), findsOneWidget);
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(decks: [summary(1, 'Default', 3)]),
        ),
      );
      expect(find.text('Default'), findsOneWidget);
    });

    testWidgets('parent decks collapse by default and expand on tap',
        (tester) async {
      Deck? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: [
              summary(1, 'Book 1', 0),
              summary(2, 'Book 1::Unit 01', 20),
            ],
            onOpenDeck: (deck) => opened = deck,
          ),
        ),
      );
      expect(find.text('Book 1'), findsOneWidget);
      expect(find.text('Unit 01'), findsNothing);
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);
      expect(find.byType(AnimatedSize), findsWidgets);
      // Fix wave M3: pin the plan's verbatim expand magnitudes.
      for (final element in find.byType(AnimatedSize).evaluate()) {
        final size = element.widget as AnimatedSize;
        expect(size.duration, const Duration(milliseconds: 200));
        expect(size.curve, Curves.easeOut);
      }
      // A parent with 0 own cards shows no review entry.
      expect(find.text('复习'), findsNothing);
      await tester.tap(find.text('Book 1'));
      await tester.pumpAndSettle();
      expect(find.text('Unit 01'), findsOneWidget);
      final rotation =
          tester.widget<AnimatedRotation>(find.byType(AnimatedRotation));
      expect(rotation.turns, 0.25);
      // Fix wave M3: pin the plan's verbatim chevron magnitudes.
      expect(rotation.duration, const Duration(milliseconds: 200));
      expect(rotation.curve, Curves.easeOut);
      // Leaf tap still opens review through the existing entry.
      await tester.tap(find.text('Unit 01'));
      expect(opened?.name, 'Book 1::Unit 01');
      await tester.tap(find.text('Book 1'));
      await tester.pumpAndSettle();
      expect(find.text('Unit 01'), findsNothing);
    });

    testWidgets('parent with own cards keeps a review entry',
        (tester) async {
      Deck? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: DeckHome(
            decks: [
              summary(1, 'Book 1', 5),
              summary(2, 'Book 1::Unit 01', 20),
            ],
            onOpenDeck: (deck) => opened = deck,
          ),
        ),
      );
      await tester.tap(find.text('复习'));
      await tester.pumpAndSettle();
      expect(opened?.name, 'Book 1');
    });

    testWidgets('refreshSignal reloads the home list after a store change',
        (tester) async {
      final docsDir = await freshDocsDir('home-refresh');
      mockDocsDir(docsDir.path);
      final signal = ValueNotifier<int>(0);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(home: DeckHomeLoader(refreshSignal: signal)),
        );
        await pumpUntil(tester, find.text('暂无牌组，请先导入'));
        final storeDir = Directory('${docsDir.path}/memojourney')
          ..createSync(recursive: true);
        final db = AnkiDatabase.openFile('${storeDir.path}/collection.db');
        await DeckRepository(db).insert(Deck(id: 1, name: 'GRE'));
        await CardRepository(db).insert(const Card(
          id: 1, nid: 1, did: 1, ord: 0, due: 0, ivl: 0, type: 0, queue: 0,
        ));
        await db.close();
        signal.value++;
        await pumpUntil(tester, find.text('GRE'));
      });
      expect(find.text('GRE'), findsOneWidget);
    });

    testWidgets('review pop calls onReviewClosed exactly once',
        (tester) async {
      final docsDir = await freshDocsDir('home-closed');
      mockDocsDir(docsDir.path);
      var closed = 0;
      await tester.runAsync(() async {
        final storeDir = Directory('${docsDir.path}/memojourney')
          ..createSync(recursive: true);
        final db = AnkiDatabase.openFile('${storeDir.path}/collection.db');
        await DeckRepository(db).insert(Deck(id: 1, name: 'Test'));
        await NoteTypeRepository(db).insert(NoteType(
          id: 1000,
          name: 'Basic',
          fieldNames: const ['Front', 'Back'],
          qfmt: '{{Front}}',
          afmt: '{{Back}}',
          css: '',
        ));
        final noteId = await NoteRepository(db).insert(
          Note(mid: 1, flds: 'hello\x1f你好'),
        );
        await CardRepository(db).insert(Card(
          id: 1, nid: noteId, did: 1, ord: 0, due: 0, ivl: 0, type: 0,
          queue: 0,
        ));
        await db.close();
        await tester.pumpWidget(
          MaterialApp(
            home: DeckHomeLoader(
              onReviewClosed: () => closed++,
            ),
          ),
        );
        await pumpUntil(tester, find.text('Test'));
        await tester.tap(find.text('Test'));
        await pumpUntil(tester, find.text('当前平台暂不支持卡片预览'));
      });
      expect(find.text('当前平台暂不支持卡片预览'), findsOneWidget);
      // The push future's async continuation needs real-async
      // flushing: run the pop inside runAsync like the loader
      // tests do for file I/O.
      await tester.runAsync(() async {
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
      });
      expect(closed, 1);
      expect(find.text('Test'), findsOneWidget);
    });

    testWidgets('DeckHomeLoader counts today revlogs in 已完成 tile',
        (tester) async {
      final docsDir = await freshDocsDir('home-revlogs');
      mockDocsDir(docsDir.path);
      final now = DateTime.now();
      final todayStart = DateTime(now.year, now.month, now.day);
      final yesterdayStart = todayStart.subtract(const Duration(days: 1));
      await tester.runAsync(() async {
        final storeDir = Directory('${docsDir.path}/memojourney')
          ..createSync(recursive: true);
        final db = AnkiDatabase.openFile('${storeDir.path}/collection.db');
        await DeckRepository(db).insert(Deck(id: 1, name: 'Test'));
        await CardRepository(db).insert(const Card(
          id: 1, nid: 1, did: 1, ord: 0, due: 0, ivl: 0, type: 0, queue: 0,
        ));
        await CardRepository(db).insert(const Card(
          id: 2, nid: 2, did: 1, ord: 0, due: 100, ivl: 10, type: 2, queue: 2,
        ));
        await RevlogRepository(db).insert(
          Revlog(id: todayStart.millisecondsSinceEpoch + 1000, cid: 1, ease: 3, ivl: 1),
        );
        await RevlogRepository(db).insert(
          Revlog(id: todayStart.millisecondsSinceEpoch + 2000, cid: 2, ease: 3, ivl: 10),
        );
        await RevlogRepository(db).insert(
          Revlog(id: yesterdayStart.millisecondsSinceEpoch + 3000, cid: 2, ease: 3, ivl: 5),
        );
        await db.close();
        await tester.pumpWidget(const MaterialApp(home: DeckHomeLoader()));
        await pumpUntil(tester, find.text('Test'));
      });
      final doneTile = find.ancestor(
        of: find.text('已完成'),
        matching: find.byType(Container),
      ).first;
      expect(find.descendant(of: doneTile, matching: find.text('2')), findsOneWidget);
    });
  });

  group('BUG-02: DeckHome delete UI entry & confirmation dialog', () {
    DeckProgress summary(int id, String name, int total, int due) {
      return DeckProgress(
        deck: Deck(id: id, name: name),
        total: total,
        due: due,
      );
    }

    testWidgets('more button opens action sheet & confirmation dialog without triggering onOpenDeck',
        (tester) async {
      Deck? opened;
      DeckNode? deletedNode;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeckHome(
              decks: [summary(42, 'Mini', 12, 5)],
              onOpenDeck: (d) => opened = d,
              onDeleteDeck: (node) => deletedNode = node,
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('deck-more-42')));
      await tester.pumpAndSettle();
      expect(opened, isNull);
      expect(find.byKey(const ValueKey('deck-action-delete')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('deck-action-delete')));
      await tester.pumpAndSettle();
      expect(find.text('删除牌组'), findsOneWidget);
      expect(find.textContaining('12 张卡片'), findsOneWidget);

      // Cancel keeps deck intact
      await tester.tap(find.byKey(const ValueKey('delete-deck-cancel')));
      await tester.pumpAndSettle();
      expect(deletedNode, isNull);

      // Long press also opens menu and confirm triggers callback
      await tester.longPress(find.text('Mini'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('deck-action-delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('delete-deck-confirm')));
      await tester.pumpAndSettle();
      expect(deletedNode?.summary?.deck.id, 42);
      expect(opened, isNull);
    });

    testWidgets('parent deck confirmation discloses subdeck and total card counts',
        (tester) async {
      DeckNode? deletedNode;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeckHome(
              decks: [
                summary(1, 'Book 1', 5, 2),
                summary(2, 'Book 1::Unit 1', 10, 3),
                summary(3, 'Book 1::Unit 2', 15, 4),
              ],
              onDeleteDeck: (node) => deletedNode = node,
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('deck-more-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('deck-action-delete')));
      await tester.pumpAndSettle();

      expect(find.textContaining('2 个子牌组'), findsOneWidget);
      expect(find.textContaining('30 张卡片'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('delete-deck-confirm')));
      await tester.pumpAndSettle();
      expect(deletedNode?.name, 'Book 1');
      expect(deletedNode?.descendantDeckCount, 2);
    });

    testWidgets('DeckHomeLoader deletes deck from store and notifies onDeckDeleted',
        (tester) async {
      final docsDir = Directory('/tmp/memo-t12-delete-e2e');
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

      final signal = ValueNotifier<int>(0);
      await tester.runAsync(() async {
        final storeDir = Directory('${docsDir.path}/memojourney')
          ..createSync(recursive: true);
        final db = AnkiDatabase.openFile('${storeDir.path}/collection.db');
        await DeckRepository(db).insert(Deck(id: 10, name: 'KeepDeck'));
        await DeckRepository(db).insert(Deck(id: 20, name: 'DoomDeck'));
        await NoteRepository(db).insert(Note(id: 1, guid: 'g1', mid: 1, flds: 'a'));
        await NoteRepository(db).insert(Note(id: 2, guid: 'g2', mid: 1, flds: 'b'));
        await CardRepository(db).insert(const Card(id: 1, nid: 1, did: 10, ord: 0));
        await CardRepository(db).insert(const Card(id: 2, nid: 2, did: 20, ord: 0));
        await db.close();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DeckHomeLoader(
                refreshSignal: signal,
                onDeckDeleted: () => signal.value++,
              ),
            ),
          ),
        );
        for (var i = 0; i < 80; i++) {
          await tester.pump();
          if (find.text('DoomDeck').evaluate().isNotEmpty) break;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });

      expect(find.text('DoomDeck'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('deck-more-20')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('deck-action-delete')));
      await tester.pumpAndSettle();

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('delete-deck-confirm')));
        for (var i = 0; i < 80; i++) {
          await tester.pump();
          if (find.text('KeepDeck').evaluate().isNotEmpty &&
              find.text('DoomDeck').evaluate().isEmpty) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });

      expect(find.text('DoomDeck'), findsNothing);
      expect(find.text('KeepDeck'), findsOneWidget);
      expect(signal.value, 1);
    });
  });

  group('create deck fixes (empty state, duplicate guard, empty-name feedback, legacy duplicates)', () {
    void mockDocsDir(String docsDir) {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == 'getApplicationDocumentsDirectory') {
          return docsDir;
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
      });
    }

    Directory freshDocsDir(String tag) {
      final dir = Directory('/tmp/memo-create-fix-$tag');
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      dir.createSync(recursive: true);
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      return dir;
    }

    Future<void> pumpUntil(
      WidgetTester tester,
      Finder finder, {
      int maxRounds = 80,
    }) async {
      for (var i = 0; i < maxRounds; i++) {
        await tester.pump();
        if (finder.evaluate().isNotEmpty) return;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    Future<void> pumpUntilGone(
      WidgetTester tester,
      Finder finder, {
      int maxRounds = 80,
    }) async {
      for (var i = 0; i < maxRounds; i++) {
        await tester.pump();
        if (finder.evaluate().isEmpty) return;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    testWidgets('creates first deck directly from empty state and updates list',
        (tester) async {
      final docsDir = freshDocsDir('empty-create');
      mockDocsDir(docsDir.path);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: DeckHomeLoader())),
        );
        await pumpUntil(tester, find.text('暂无牌组，请先导入'));
      });
      expect(find.text('新建牌组'), findsOneWidget);

      await tester.tap(find.text('新建牌组'));
      await tester.pumpAndSettle();

      final createButtonFinder = find.widgetWithText(TextButton, '创建');
      expect(tester.widget<TextButton>(createButtonFinder).onPressed, isNull);

      await tester.enterText(find.byType(TextField), '首个牌组');
      await tester.pump();
      expect(tester.widget<TextButton>(createButtonFinder).onPressed, isNotNull);

      await tester.runAsync(() async {
        await tester.tap(createButtonFinder);
        await pumpUntilGone(tester, find.byType(AlertDialog));
        await pumpUntil(tester, find.text('首个牌组'));
      });
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('暂无牌组，请先导入'), findsNothing);
      expect(find.text('首个牌组'), findsOneWidget);

      final db = AnkiDatabase.openFile('${docsDir.path}/memojourney/collection.db');
      try {
        final decks = await DeckRepository(db).getAll();
        expect(decks.map((d) => d.name), ['首个牌组']);
      } finally {
        await db.close();
      }
    });

    testWidgets('empty or whitespace name disables create button and shows feedback on submit',
        (tester) async {
      final docsDir = freshDocsDir('empty-name');
      mockDocsDir(docsDir.path);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: DeckHomeLoader())),
        );
        await pumpUntil(tester, find.text('暂无牌组，请先导入'));
      });

      await tester.tap(find.text('新建牌组'));
      await tester.pumpAndSettle();

      final createBtn = find.widgetWithText(TextButton, '创建');
      expect(tester.widget<TextButton>(createBtn).onPressed, isNull);

      // Keyboard submit while empty shows validation feedback and keeps dialog open.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('请输入牌组名称'), findsOneWidget);

      // Whitespace-only clears error on change, keeps button disabled, and rejects submit.
      await tester.enterText(find.byType(TextField), '   ');
      await tester.pump();
      expect(tester.widget<TextButton>(createBtn).onPressed, isNull);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('请输入牌组名称'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);

      final db = AnkiDatabase.openFile('${docsDir.path}/memojourney/collection.db');
      try {
        expect(await DeckRepository(db).getAll(), isEmpty);
      } finally {
        await db.close();
      }
    });

    testWidgets('duplicate deck name is blocked with clear message and no extra DB row',
        (tester) async {
      final docsDir = freshDocsDir('dup-guard');
      mockDocsDir(docsDir.path);
      await tester.runAsync(() async {
        final storeDir = Directory('${docsDir.path}/memojourney')
          ..createSync(recursive: true);
        final db = AnkiDatabase.openFile('${storeDir.path}/collection.db');
        await DeckRepository(db).insert(Deck(id: 1, name: '测试牌组A'));
        await db.close();

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: DeckHomeLoader())),
        );
        await pumpUntil(tester, find.text('测试牌组A'));
      });

      await tester.tap(find.text('新建牌组'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '  测试牌组A  ');
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(TextButton, '创建'));
        await pumpUntil(tester, find.text('牌组「测试牌组A」已存在，请换一个名称'));
      });

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('牌组「测试牌组A」已存在，请换一个名称'), findsOneWidget);

      // Editing to a unique name clears the error and succeeds.
      await tester.enterText(find.byType(TextField), '测试牌组B');
      await tester.pump();
      expect(find.text('牌组「测试牌组A」已存在，请换一个名称'), findsNothing);

      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(TextButton, '创建'));
        await pumpUntilGone(tester, find.byType(AlertDialog));
        await pumpUntil(tester, find.text('测试牌组B'));
      });
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('测试牌组B'), findsOneWidget);

      final db = AnkiDatabase.openFile('${docsDir.path}/memojourney/collection.db');
      try {
        final decks = await DeckRepository(db).getAll();
        expect(decks.map((d) => d.name), ['测试牌组A', '测试牌组B']);
      } finally {
        await db.close();
      }
    });

    testWidgets('legacy duplicate deck rows aggregate safely and delete cleanly',
        (tester) async {
      final docsDir = freshDocsDir('legacy-dup');
      mockDocsDir(docsDir.path);
      await tester.runAsync(() async {
        final storeDir = Directory('${docsDir.path}/memojourney')
          ..createSync(recursive: true);
        final db = AnkiDatabase.openFile('${storeDir.path}/collection.db');
        await DeckRepository(db).insert(Deck(id: 10, name: 'LegacyDup'));
        await DeckRepository(db).insert(Deck(id: 11, name: 'LegacyDup'));
        await CardRepository(db).insert(const Card(id: 1, nid: 1, did: 10, ord: 0));
        await CardRepository(db).insert(const Card(id: 2, nid: 2, did: 11, ord: 0));
        await db.close();

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: DeckHomeLoader())),
        );
        await pumpUntil(tester, find.text('LegacyDup'));
      });

      expect(find.text('LegacyDup'), findsOneWidget);
      expect(find.text('待复习 2 · 共 2 张'), findsOneWidget);

      // Deleting the node removes both legacy duplicate rows.
      await tester.tap(find.byKey(const ValueKey('deck-more-10')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('deck-action-delete')));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('delete-deck-confirm')));
        await pumpUntil(tester, find.text('暂无牌组，请先导入'));
      });

      final db = AnkiDatabase.openFile('${docsDir.path}/memojourney/collection.db');
      try {
        expect(await DeckRepository(db).getAll(), isEmpty);
        expect(await CardRepository(db).getAll(), isEmpty);
      } finally {
        await db.close();
      }
    });
  });
}
