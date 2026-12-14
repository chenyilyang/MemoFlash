// Import-page tests (Task 11).
//
// NOTE on large files: importing a ~195MB deck (e.g. 4000 Essential
// English Words) stages a second copy of its media before the
// database commit, so transient disk use is roughly twice the
// package size (Task 10 conclusion, documented limitation — this
// task does not redesign staging). On a machine with a small /tmp
// (the sandbox's 512MB tmpfs failed Essential staging with "No
// space left on device"), redirect TMPDIR to workspace scratch
// before running any import that stages large media:
//   TMPDIR=~/workspace/.tmp flutter test
//
// The tests below use the small checked-in fixtures only; no
// large-file import runs here.
//
// NOTE on test zones: importing reads real files, and the app
// loaders call path_provider plus real directory creation —
// none of that completes in testWidgets' FakeAsync zone. Tests
// that trigger a real import (or pump the full app) therefore
// run their interaction inside tester.runAsync, where real I/O
// completes; the tab test additionally mocks the path_provider
// channel so the loaders resolve to a scratch directory.

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/features/import/import_page.dart';
import 'package:memojourney/main.dart';
import 'package:memojourney/theme/app_theme.dart';

Future<String?> _pickMini() async => 'test/fixtures/mini.apkg';
Future<String?> _pickCorrupt() async => 'test/fixtures/corrupt.apkg';
Future<String?> _pickMissingMedia() async => 'test/fixtures/missing-media.apkg';
Future<String?> _pickNothing() async => null;

Widget _page({
  required Future<String?> Function() pickFile,
  required AnkiDatabase db,
  required Directory mediaDir,
  VoidCallback? onImported,
  Key? key,
}) {
  return MaterialApp(
    home: ImportPage(
      key: key,
      pickFile: pickFile,
      database: db,
      mediaDirectory: mediaDir,
      onImported: onImported,
    ),
  );
}


/// Pumps until the import reaches a terminal state (done/error).
/// pumpAndSettle cannot be used here: it only tracks FakeAsync
/// state, so with real I/O in flight it either settles early
/// (nothing scheduled yet) or spins forever on the indeterminate
/// progress animation. Real delays inside runAsync are what let
/// the import's file I/O actually complete.
Future<void> _waitForImportEnd(WidgetTester tester) async {
  for (var i = 0; i < 200; i++) {
    await tester.pump();
    if (find.textContaining('导入完成').evaluate().isNotEmpty ||
        find.textContaining('导入失败').evaluate().isNotEmpty) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  fail('import did not reach a terminal state');
}

void main() {
  late Directory mediaDir;

  setUp(() async {
    mediaDir = await Directory.systemTemp.createTemp('memo-import-');
  });

  tearDown(() async {
    if (await mediaDir.exists()) {
      await mediaDir.delete(recursive: true);
    }
  });

  testWidgets('import fixture shows completion report', (tester) async {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    addTearDown(() => db.close());
    await tester.pumpWidget(
      _page(pickFile: _pickMini, db: db, mediaDir: mediaDir),
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('选择 .apkg 文件'));
      await _waitForImportEnd(tester);
    });
    expect(find.textContaining('导入完成'), findsOneWidget);
    expect(find.text('新增笔记 2 条'), findsOneWidget);
    expect(find.text('新增卡片 2 张'), findsOneWidget);
    expect(find.text('更新笔记 0 条'), findsOneWidget);
    expect(find.text('跳过 0 条'), findsOneWidget);
    expect(find.text('音频 1 个'), findsOneWidget);
    expect(find.text('图片 1 张'), findsOneWidget);
    expect(find.text('子牌组 0 个'), findsOneWidget);
    expect(find.text('缺失媒体 0 个'), findsOneWidget);
    // The import really landed in the injected store.
    expect(await DeckRepository(db).getAll(), isNotEmpty);
  });

  testWidgets('re-importing same fixture shows zero added and skipped count',
      (tester) async {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    addTearDown(() => db.close());
    await tester.pumpWidget(
      _page(pickFile: _pickMini, db: db, mediaDir: mediaDir),
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('选择 .apkg 文件'));
      await _waitForImportEnd(tester);
    });
    await tester.tap(find.text('再导入一个'));
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      await tester.tap(find.text('选择 .apkg 文件'));
      await _waitForImportEnd(tester);
    });
    expect(find.text('新增笔记 0 条'), findsOneWidget);
    expect(find.text('新增卡片 0 张'), findsOneWidget);
    expect(find.text('更新笔记 0 条'), findsOneWidget);
    expect(find.text('跳过 2 条'), findsOneWidget);
  });

  testWidgets('import failure shows reason and leaves no partial state',
      (tester) async {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    addTearDown(() => db.close());
    await tester.pumpWidget(
      _page(pickFile: _pickCorrupt, db: db, mediaDir: mediaDir),
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('选择 .apkg 文件'));
      await _waitForImportEnd(tester);
    });
    expect(find.textContaining('导入失败'), findsOneWidget);
    expect(await DeckRepository(db).getAll(), isEmpty);
    expect(await NoteRepository(db).getAll(), isEmpty);
  });

  testWidgets('cancelled pick is a no-op', (tester) async {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    addTearDown(() => db.close());
    await tester.pumpWidget(
      _page(pickFile: _pickNothing, db: db, mediaDir: mediaDir),
    );
    await tester.tap(find.text('选择 .apkg 文件'));
    await tester.pumpAndSettle();
    // Still idle: the pick button is there, no progress, no report.
    expect(find.text('选择 .apkg 文件'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('导入完成'), findsNothing);
    expect(await DeckRepository(db).getAll(), isEmpty);
  });

  testWidgets('importing shows indeterminate progress', (tester) async {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    addTearDown(() => db.close());
    await tester.pumpWidget(
      _page(pickFile: _pickMini, db: db, mediaDir: mediaDir),
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('选择 .apkg 文件'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.textContaining('正在导入'), findsOneWidget);
      await _waitForImportEnd(tester);
    });
    expect(find.textContaining('导入完成'), findsOneWidget);
  });

  testWidgets('onImported fires on success', (tester) async {
    final db = AnkiDatabase(InMemoryDatabaseBackend());
    addTearDown(() => db.close());
    var fired = false;
    await tester.pumpWidget(
      _page(
        pickFile: _pickMini,
        db: db,
        mediaDir: mediaDir,
        onImported: () => fired = true,
      ),
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('选择 .apkg 文件'));
      await _waitForImportEnd(tester);
    });
    expect(fired, isTrue);
  });

  testWidgets('import tab hosts the import page', (tester) async {
    const docsDir = '/tmp/memo-import-tab-test';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return docsDir;
      }
      return null;
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      try {
        Directory(docsDir).deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.runAsync(() async {
      await tester.pumpWidget(MemoJourneyApp());
      // Let the loaders' real I/O (directory creation, store open)
      // finish: fixed polling is enough for local work.
      for (var i = 0; i < 40; i++) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await tester.tap(find.byIcon(Icons.download));
      await tester.pump();
    });
    expect(find.text('选择 .apkg 文件'), findsOneWidget);
  });

  group('Task R5: label-above-field, one control height', () {
    // Locally-defined helper (RUL-6): the RenderBox of the file-pick
    // control, i.e. the primary-gradient Container behind '选择 .apkg 文件'.
    RenderBox pickControlBox(WidgetTester tester) {
      final finder = find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is ShapeDecoration &&
            (w.decoration as ShapeDecoration).gradient ==
                AppTheme.primaryButtonGradient,
      );
      expect(finder, findsOneWidget);
      return tester.renderObject<RenderBox>(finder);
    }

    // Height of a TextButton found by its label text.
    double buttonHeight(WidgetTester tester, String label) {
      final finder = find.ancestor(
        of: find.text(label),
        matching: find.byType(TextButton),
      );
      expect(finder, findsOneWidget);
      return tester.getSize(finder).height;
    }

    testWidgets('description sits above pick control without redundant label',
        (tester) async {
      final db = AnkiDatabase(InMemoryDatabaseBackend());
      addTearDown(() => db.close());
      await tester.pumpWidget(
        _page(pickFile: _pickNothing, db: db, mediaDir: mediaDir),
      );
      await tester.pumpAndSettle();
      expect(find.text('牌组文件'), findsNothing);
      final descFinder = find.text('支持 .apkg（anki2 / anki21 / anki21b），导入内容、媒体与学习进度。');
      expect(descFinder, findsOneWidget);
      final descBottom = tester.getBottomLeft(descFinder).dy;
      final controlTop = tester.getTopLeft(
        find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is ShapeDecoration &&
              (w.decoration as ShapeDecoration).gradient ==
                  AppTheme.primaryButtonGradient,
        ),
      ).dy;
      expect(controlTop, greaterThan(descBottom));
    });

    testWidgets('all controls share one 40px height', (tester) async {
      final heights = <double>[];
      // Idle: pick control.
      var db = AnkiDatabase(InMemoryDatabaseBackend());
      addTearDown(() => db.close());
      await tester.pumpWidget(
        _page(
          pickFile: _pickNothing,
          db: db,
          mediaDir: mediaDir,
          key: const ValueKey('r5-idle'),
        ),
      );
      await tester.pumpAndSettle();
      heights.add(pickControlBox(tester).size.height);
      // Done: '再导入一个'.
      db = AnkiDatabase(InMemoryDatabaseBackend());
      addTearDown(() => db.close());
      await tester.pumpWidget(
        _page(
          pickFile: _pickMini,
          db: db,
          mediaDir: mediaDir,
          key: const ValueKey('r5-done'),
        ),
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('选择 .apkg 文件'));
        await _waitForImportEnd(tester);
      });
      heights.add(buttonHeight(tester, '再导入一个'));
      // Error: '重新选择'.
      db = AnkiDatabase(InMemoryDatabaseBackend());
      addTearDown(() => db.close());
      await tester.pumpWidget(
        _page(
          pickFile: _pickCorrupt,
          db: db,
          mediaDir: mediaDir,
          key: const ValueKey('r5-error'),
        ),
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('选择 .apkg 文件'));
        await _waitForImportEnd(tester);
      });
      heights.add(buttonHeight(tester, '重新选择'));
      // One shared height, 40px (within 1px for sub-pixel rounding).
      final maxH = heights.reduce(math.max);
      final minH = heights.reduce(math.min);
      expect(maxH - minH, lessThanOrEqualTo(1.0));
      for (final h in heights) {
        expect((h - 40.0).abs(), lessThanOrEqualTo(1.0));
      }
    });
  });

  group('Draft E import E5', () {
    Finder pickGradientContainerFinder() {
      return find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is ShapeDecoration &&
            (w.decoration as ShapeDecoration).gradient ==
                AppTheme.primaryButtonGradient,
      );
    }

    bool hasNoticeLeftBorder(BoxDecoration d) {
      final border = d.border;
      if (border is! Border) return false;
      return border.left.color == AppTheme.ink800 &&
          border.left.width == 3.0 &&
          border.left.style == BorderStyle.solid;
    }

    testWidgets(
      'idle card uses card surface with hairline border and raisedLg shadow',
      (tester) async {
        final db = AnkiDatabase(InMemoryDatabaseBackend());
        addTearDown(() => db.close());
        await tester.pumpWidget(
          _page(pickFile: _pickNothing, db: db, mediaDir: mediaDir),
        );
        await tester.pumpAndSettle();

        final dropCardFinder = find.byWidgetPredicate((w) {
          if (w is! Container) return false;
          final d = w.decoration;
          return d is BoxDecoration &&
              d.borderRadius == BorderRadius.circular(AppTheme.cardRadius) &&
              d.border == Border.all(color: AppTheme.hairline) &&
              d.boxShadow == AppTheme.raisedLg &&
              d.color == AppTheme.card;
        });
        expect(dropCardFinder, findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('选择 .apkg 文件'),
            matching: dropCardFinder,
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'pick button is 40px dark gradient stadium pill with border, primaryButtonShadow and light text',
      (tester) async {
        final db = AnkiDatabase(InMemoryDatabaseBackend());
        addTearDown(() => db.close());
        await tester.pumpWidget(
          _page(pickFile: _pickNothing, db: db, mediaDir: mediaDir),
        );
        await tester.pumpAndSettle();

        final buttonFinder = pickGradientContainerFinder();
        expect(buttonFinder, findsOneWidget);

        final container = tester.widget<Container>(buttonFinder);
        final decoration = container.decoration! as ShapeDecoration;
        expect(
          decoration.shape,
          const StadiumBorder(
            side: BorderSide(color: AppTheme.primaryButtonBorder),
          ),
        );
        expect(decoration.shadows, AppTheme.primaryButtonShadow);
        expect(tester.getSize(buttonFinder).height, 40.0);

        final textFinder = find.descendant(
          of: buttonFinder,
          matching: find.text('选择 .apkg 文件'),
        );
        expect(textFinder, findsOneWidget);
        expect(
          tester.widget<Text>(textFinder).style?.color,
          AppTheme.primaryButtonText,
        );
      },
    );

    testWidgets(
      'progress panel wraps spinner in raisedMd card container with hairline border',
      (tester) async {
        final db = AnkiDatabase(InMemoryDatabaseBackend());
        addTearDown(() => db.close());
        await tester.pumpWidget(
          _page(pickFile: _pickMini, db: db, mediaDir: mediaDir),
        );

        var hasProgressPanel = false;
        await tester.runAsync(() async {
          await tester.tap(find.text('选择 .apkg 文件'));
          await tester.pump();
          final indicatorFinder = find.byType(CircularProgressIndicator);
          expect(indicatorFinder, findsOneWidget);

          final ancestors = tester.widgetList<Container>(
            find.ancestor(
              of: indicatorFinder,
              matching: find.byType(Container),
            ),
          );
          hasProgressPanel = ancestors.any((c) {
            final d = c.decoration;
            return d is BoxDecoration &&
                d.color == AppTheme.card &&
                d.border == Border.all(color: AppTheme.hairline) &&
                d.boxShadow == AppTheme.raisedMd &&
                d.borderRadius == BorderRadius.circular(AppTheme.cardRadius);
          });

          await _waitForImportEnd(tester);
        });

        expect(hasProgressPanel, isTrue);
      },
    );

    testWidgets(
      'success status capsule uses ink900 StadiumBorder pill with primaryButtonText',
      (tester) async {
        final db = AnkiDatabase(InMemoryDatabaseBackend());
        addTearDown(() => db.close());
        await tester.pumpWidget(
          _page(pickFile: _pickMini, db: db, mediaDir: mediaDir),
        );
        await tester.runAsync(() async {
          await tester.tap(find.text('选择 .apkg 文件'));
          await _waitForImportEnd(tester);
        });

        final statusFinder = find.text('导入完成');
        expect(statusFinder, findsOneWidget);

        final ancestors = tester.widgetList<Container>(
          find.ancestor(of: statusFinder, matching: find.byType(Container)),
        );
        final hasStatusPill = ancestors.any((c) {
          final d = c.decoration;
          return d is ShapeDecoration &&
              d.color == AppTheme.ink900 &&
              d.shape == const StadiumBorder();
        });
        expect(hasStatusPill, isTrue);
        expect(
          tester.widget<Text>(statusFinder).style?.color,
          AppTheme.primaryButtonText,
        );
      },
    );

    testWidgets(
      'report metric cells wrap all eight metrics in raisedSm hairline card containers',
      (tester) async {
        final db = AnkiDatabase(InMemoryDatabaseBackend());
        addTearDown(() => db.close());
        await tester.pumpWidget(
          _page(pickFile: _pickMini, db: db, mediaDir: mediaDir),
        );
        await tester.runAsync(() async {
          await tester.tap(find.text('选择 .apkg 文件'));
          await _waitForImportEnd(tester);
        });

        const metrics = <String>[
          '新增笔记 2 条',
          '新增卡片 2 张',
          '更新笔记 0 条',
          '跳过 0 条',
          '音频 1 个',
          '图片 1 张',
          '子牌组 0 个',
          '缺失媒体 0 个',
        ];
        for (final label in metrics) {
          final textFinder = find.text(label);
          expect(textFinder, findsOneWidget);
          final ancestors = tester.widgetList<Container>(
            find.ancestor(of: textFinder, matching: find.byType(Container)),
          );
          final hasCardCell = ancestors.any((c) {
            final d = c.decoration;
            return d is BoxDecoration &&
                d.color == AppTheme.card &&
                d.border == Border.all(color: AppTheme.hairline) &&
                d.boxShadow == AppTheme.raisedSm;
          });
          expect(hasCardCell, isTrue, reason: 'Expected raisedSm card cell for $label');
        }
      },
    );

    testWidgets(
      'missing-media notice bar appears only when missingMedia > 0',
      (tester) async {
        final db1 = AnkiDatabase(InMemoryDatabaseBackend());
        addTearDown(() => db1.close());
        await tester.pumpWidget(
          _page(
            pickFile: _pickMissingMedia,
            db: db1,
            mediaDir: mediaDir,
            key: const ValueKey('e5-missing-media'),
          ),
        );
        await tester.runAsync(() async {
          await tester.tap(find.text('选择 .apkg 文件'));
          await _waitForImportEnd(tester);
        });

        final missingOneFinder = find.text('缺失媒体 1 个');
        expect(missingOneFinder, findsOneWidget);
        final missingOneDecorated = tester.widgetList<DecoratedBox>(
          find.ancestor(
            of: missingOneFinder,
            matching: find.byType(DecoratedBox),
          ),
        );
        expect(
          missingOneDecorated.any((box) {
            final d = box.decoration;
            return d is BoxDecoration && hasNoticeLeftBorder(d);
          }),
          isTrue,
        );

        final db2 = AnkiDatabase(InMemoryDatabaseBackend());
        addTearDown(() => db2.close());
        await tester.pumpWidget(
          _page(
            pickFile: _pickMini,
            db: db2,
            mediaDir: mediaDir,
            key: const ValueKey('e5-no-missing-media'),
          ),
        );
        await tester.runAsync(() async {
          await tester.tap(find.text('选择 .apkg 文件'));
          await _waitForImportEnd(tester);
        });

        final missingZeroFinder = find.text('缺失媒体 0 个');
        expect(missingZeroFinder, findsOneWidget);
        final missingZeroDecorated = tester.widgetList<DecoratedBox>(
          find.ancestor(
            of: missingZeroFinder,
            matching: find.byType(DecoratedBox),
          ),
        );
        expect(
          missingZeroDecorated.any((box) {
            final d = box.decoration;
            return d is BoxDecoration && hasNoticeLeftBorder(d);
          }),
          isFalse,
        );
      },
    );

    testWidgets(
      'error notice card shows left ink800 border, hairline border, raisedMd shadow, reason, and safety line',
      (tester) async {
        final db = AnkiDatabase(InMemoryDatabaseBackend());
        addTearDown(() => db.close());
        await tester.pumpWidget(
          _page(pickFile: _pickCorrupt, db: db, mediaDir: mediaDir),
        );
        await tester.runAsync(() async {
          await tester.tap(find.text('选择 .apkg 文件'));
          await _waitForImportEnd(tester);
        });

        final errorFinder = find.text('导入失败');
        expect(errorFinder, findsOneWidget);

        final ancestors = tester.widgetList<Container>(
          find.ancestor(of: errorFinder, matching: find.byType(Container)),
        );
        final hasCardShell = ancestors.any((c) {
          final d = c.decoration;
          return d is BoxDecoration &&
              d.color == AppTheme.card &&
              d.border == Border.all(color: AppTheme.hairline) &&
              d.boxShadow == AppTheme.raisedMd;
        });
        expect(hasCardShell, isTrue);

        final decoratedAncestors = tester.widgetList<DecoratedBox>(
          find.ancestor(of: errorFinder, matching: find.byType(DecoratedBox)),
        );
        final hasLeftBar = decoratedAncestors.any((box) {
          final d = box.decoration;
          return d is BoxDecoration && hasNoticeLeftBorder(d);
        });
        expect(hasLeftBar, isTrue);

        expect(find.text('未导入任何内容，原有牌组不受影响。'), findsOneWidget);

        final texts = tester.widgetList<Text>(
          find.descendant(
            of: find.byType(ImportPage),
            matching: find.byType(Text),
          ),
        );
        final hasReasonText = texts.any((t) {
          final value = (t.data ?? '').trim();
          return value.isNotEmpty &&
              value != '导入失败' &&
              value != '未导入任何内容，原有牌组不受影响。' &&
              value != '重新选择' &&
              value != '未知原因';
        });
        expect(hasReasonText, isTrue);
      },
    );

    testWidgets('description uses ink500 13.5px and omits redundant 牌组文件 label',
        (tester) async {
      final db = AnkiDatabase(InMemoryDatabaseBackend());
      addTearDown(() => db.close());
      await tester.pumpWidget(
        _page(pickFile: _pickNothing, db: db, mediaDir: mediaDir),
      );
      await tester.pumpAndSettle();

      expect(find.text('牌组文件'), findsNothing);
      final descFinder = find.text('支持 .apkg（anki2 / anki21 / anki21b），导入内容、媒体与学习进度。');
      expect(descFinder, findsOneWidget);
      final desc = tester.widget<Text>(descFinder);
      expect(desc.style?.color, AppTheme.ink500);
      expect(desc.style?.fontSize, 13.5);
    });
  });
}
