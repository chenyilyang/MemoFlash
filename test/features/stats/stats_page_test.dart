import 'dart:io';

import 'package:flutter/material.dart' hide Card;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/models.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/features/stats/stats.dart';
import 'package:memojourney/features/stats/stats_page.dart';
import 'package:memojourney/theme/app_theme.dart';

void main() {
  testWidgets('renders streak, real 2x2 metrics and ring progress without duplicates',
      (tester) async {
    const stats = Stats(
      dayStreak: 5,
      mastered: 120,
      points: 42,
      reviewedToday: 8,
      totalReviews: 42,
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: StatsPage(
          stats: stats,
          reviewDue: 8,
          newCount: 4,
          totalCards: 200,
        ),
      ),
    );
    expect(find.text('连续天数'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);
    expect(find.text('已掌握'), findsOneWidget);
    expect(find.text('120'), findsOneWidget);
    expect(find.text('待复习'), findsOneWidget);
    expect(find.text('8'), findsOneWidget);
    expect(find.text('新卡'), findsOneWidget);
    expect(find.text('4'), findsOneWidget);
    expect(find.text('总卡片'), findsOneWidget);
    expect(find.text('200'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
    expect(find.text('今日进度'), findsOneWidget);

    expect(find.text('积分'), findsNothing);
    expect(find.text('今日已复习'), findsNothing);
    expect(find.textContaining('今日已复习 8 张'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('empty day shows zero progress', (tester) async {
    const stats = Stats(
      dayStreak: 0,
      mastered: 0,
      points: 0,
      reviewedToday: 0,
      totalReviews: 0,
    );
    await tester.pumpWidget(
      const MaterialApp(home: StatsPage(stats: stats)),
    );
    expect(find.text('0%'), findsOneWidget);
    expect(find.text('今日进度'), findsOneWidget);
    expect(find.text('0'), findsNWidgets(4));
  });

  group('Task R4: bare figures, honest zeros/dashes', () {
    // RUL-6: the plan sketch names this helper but does not define
    // it; defined locally here. All-zero stats: a fresh account
    // with no review history at all.
    Widget statsPageWithZeroWeek() {
      const stats = Stats(
        dayStreak: 0,
        mastered: 0,
        points: 0,
        reviewedToday: 0,
        totalReviews: 0,
      );
      return const MaterialApp(home: StatsPage(stats: stats));
    }

    testWidgets('figures are regular-weight tabular, zero prints zero',
        (tester) async {
      await tester.pumpWidget(statsPageWithZeroWeek());
      final zero = tester.widget<Text>(find.text('0').first);
      expect(zero.style?.fontWeight, FontWeight.w400);
      expect(zero.style?.fontFeatures,
          contains(const FontFeature.tabularFigures()));
    });

    testWidgets('missing data renders as a grey dash, not zero',
        (tester) async {
      await tester.pumpWidget(statsPageWithZeroWeek());
      expect(find.text('—'), findsWidgets);
    });
  });

  group('Task 12: first launch + error card (loader)', () {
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

    testWidgets('first launch with a fresh docs dir shows zero stats',
        (tester) async {
      final docsDir = await freshDocsDir('stats-fresh');
      mockDocsDir(docsDir.path);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          const MaterialApp(home: StatsPageLoader()),
        );
        await pumpUntil(tester, find.text('总卡片'));
      });
      expect(find.text('待复习'), findsOneWidget);
      expect(find.text('新卡'), findsOneWidget);
      expect(find.text('已掌握'), findsOneWidget);
      expect(find.text('总卡片'), findsOneWidget);
      expect(find.text('0'), findsNWidgets(4));
      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('code 14'), findsNothing);
    });

    testWidgets('forced load failure shows a card error with retry',
        (tester) async {
      final docsDir = await freshDocsDir('stats-err');
      mockDocsDir(docsDir.path);
      final blocked =
          Directory('${docsDir.path}/memojourney/collection.db');
      blocked.createSync(recursive: true);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          const MaterialApp(home: StatsPageLoader()),
        );
        await pumpUntil(tester, find.text('重试'));
      });
      expect(find.text('加载失败，请重试'), findsOneWidget);
      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('code 14'), findsNothing);
      blocked.deleteSync();
      await tester.runAsync(() async {
        await tester.tap(find.text('重试'));
        await pumpUntil(tester, find.text('总卡片'));
      });
      expect(find.text('总卡片'), findsOneWidget);
    });

    testWidgets('refreshSignal reloads stats and separates reviewDue from newCount',
        (tester) async {
      final docsDir = await freshDocsDir('stats-refresh');
      mockDocsDir(docsDir.path);
      final signal = ValueNotifier<int>(0);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(home: StatsPageLoader(refreshSignal: signal)),
        );
        await pumpUntil(tester, find.text('总卡片'));
        final storeDir = Directory('${docsDir.path}/memojourney')
          ..createSync(recursive: true);
        final db = AnkiDatabase.openFile('${storeDir.path}/collection.db');
        await DeckRepository(db).insert(Deck(id: 1, name: 'GRE'));
        await CardRepository(db).insert(const Card(
          id: 1, nid: 1, did: 1, ord: 0, due: 0, ivl: 0, type: 0, queue: 0,
        ));
        await CardRepository(db).insert(const Card(
          id: 2, nid: 2, did: 1, ord: 0, due: 0, ivl: 1, type: 2, queue: 2,
        ));
        await db.close();
        signal.value++;
        await pumpUntil(tester, find.text('2'));
      });
      // reviewDue = 1, newCount = 1, mastered = 0, totalCards = 2
      String tileValue(String label) {
        final tile = find.ancestor(
          of: find.text(label),
          matching: find.byType(Container),
        ).first;
        final texts = tester.widgetList<Text>(
          find.descendant(of: tile, matching: find.byType(Text)),
        );
        return texts.first.data!;
      }

      expect(tileValue('待复习'), '1');
      expect(tileValue('新卡'), '1');
      expect(tileValue('已掌握'), '0');
      expect(tileValue('总卡片'), '2');
    });
  });

  group('Draft E reskin', () {
    const sampleStats = Stats(
      dayStreak: 5,
      mastered: 120,
      points: 42,
      reviewedToday: 8,
      totalReviews: 42,
    );
    const zeroStats = Stats(
      dayStreak: 0,
      mastered: 0,
      points: 0,
      reviewedToday: 0,
      totalReviews: 0,
    );

    testWidgets('streak renders 46px w900 tabular in hairline hero card',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: StatsPage(
            stats: sampleStats,
            reviewDue: 8,
            newCount: 4,
            totalCards: 200,
          ),
        ),
      );
      final streak = tester.widget<Text>(find.text('5'));
      expect(streak.style?.fontSize, 46);
      expect(streak.style?.fontWeight, FontWeight.w900);
      expect(
        streak.style?.fontFeatures,
        contains(const FontFeature.tabularFigures()),
      );

      final heroCard = tester.widget<Container>(
        find.ancestor(
          of: find.text('连续天数'),
          matching: find.byType(Container),
        ).first,
      );
      final heroDec = heroCard.decoration! as BoxDecoration;
      expect(heroDec.color, AppTheme.card);
      expect(heroDec.borderRadius, BorderRadius.circular(AppTheme.cardRadius));
      expect(heroDec.border, Border.all(color: AppTheme.hairline));
      expect(heroDec.boxShadow, AppTheme.raisedLg);
    });

    testWidgets('ring shows progress with hairline border and raisedSm shadow',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: StatsPage(
            stats: sampleStats,
            reviewDue: 7,
            newCount: 5,
            totalCards: 200,
          ),
        ),
      );
      final rings = tester
          .widgetList<CircularProgressIndicator>(
            find.byType(CircularProgressIndicator),
          )
          .toList();
      expect(rings, hasLength(2));
      final fillRings = rings.where(
        (r) =>
            r.value != null &&
            (r.value! - 0.4).abs() < 1e-9 &&
            r.valueColor?.value == AppTheme.ink900,
      );
      expect(fillRings, hasLength(1));
      expect(find.text('40%'), findsOneWidget);

      final ringContainer = tester.widget<Container>(
        find.ancestor(
          of: find.text('40%'),
          matching: find.byType(Container),
        ).first,
      );
      final ringDec = ringContainer.decoration! as BoxDecoration;
      expect(ringDec.shape, BoxShape.circle);
      expect(ringDec.border, Border.all(color: AppTheme.hairline));
      expect(ringDec.boxShadow, AppTheme.raisedSm);
    });

    testWidgets('2x2 data boxes match DeckHome compact left-aligned hairline tiles',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: StatsPage(
            stats: sampleStats,
            reviewDue: 7,
            newCount: 5,
            totalCards: 200,
          ),
        ),
      );
      expect(find.text('待复习'), findsOneWidget);
      expect(find.text('新卡'), findsOneWidget);
      expect(find.text('已掌握'), findsOneWidget);
      expect(find.text('总卡片'), findsOneWidget);

      for (final label in const ['待复习', '新卡', '已掌握', '总卡片']) {
        final tileFinder = find.ancestor(
          of: find.text(label),
          matching: find.byType(Container),
        ).first;
        final tileContainer = tester.widget<Container>(tileFinder);
        final decoration = tileContainer.decoration! as BoxDecoration;
        expect(decoration.color, AppTheme.card);
        expect(
          decoration.borderRadius,
          BorderRadius.circular(AppTheme.panelRadius),
        );
        expect(decoration.border, Border.all(color: AppTheme.hairline));
        expect(decoration.boxShadow, AppTheme.raisedSm);

        final col = tester.widget<Column>(
          find.descendant(of: tileFinder, matching: find.byType(Column)),
        );
        expect(col.crossAxisAlignment, CrossAxisAlignment.start);
        final firstText = col.children.first as Text;
        expect(firstText.data, isNot(label));
        expect(firstText.style?.fontWeight, FontWeight.w400);
      }
    });

    testWidgets('dash case', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: StatsPage(stats: zeroStats),
        ),
      );
      final dash = tester.widget<Text>(find.text('—'));
      expect(dash.style?.color, AppTheme.ink500);
      expect(dash.style?.fontSize, 46);
      expect(dash.style?.fontWeight, FontWeight.w900);
      expect(find.text('0%'), findsOneWidget);
    });

    testWidgets('grid values stay regular-weight tabular', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: StatsPage(stats: zeroStats),
        ),
      );
      final zero = tester.widget<Text>(find.text('0').first);
      expect(zero.style?.fontWeight, FontWeight.w400);
      expect(
        zero.style?.fontFeatures,
        contains(const FontFeature.tabularFigures()),
      );
    });
  });
}
