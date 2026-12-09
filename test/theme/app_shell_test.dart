import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/theme/app_shell.dart';
import 'package:memojourney/theme/app_theme.dart';

void main() {
  testWidgets('tapping a tab switches the app bar title', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AppShell(
          tabs: <Widget>[
            Center(child: Text('牌组首页页')),
            Center(child: Text('复习页')),
            Center(child: Text('统计页')),
            Center(child: Text('导入页')),
            Center(child: Text('我的页')),
          ],
        ),
      ),
    );
    // Before the tap the app bar title and the nav-bar label both
    // read 牌组首页; 统计 matches only its nav-bar label.
    expect(find.text('牌组首页'), findsNWidgets(2));
    expect(find.text('统计'), findsOneWidget);
    await tester.tap(find.text('统计'));
    await tester.pumpAndSettle();
    // After the tap the app bar title joins the nav-bar label for
    // 统计, while 牌组首页 drops back to its label alone.
    expect(find.text('统计'), findsNWidgets(2));
    expect(find.text('牌组首页'), findsOneWidget);
  });

  testWidgets('tab selection flips the review visibility signal',
      (tester) async {
    // Task 16 (W1): the shell owns the tab index, so it must be
    // the event source for the review host's visibility signal.
    final reviewVisible = ValueNotifier<bool>(false);
    await tester.pumpWidget(
      MaterialApp(
        home: AppShell(
          tabs: const <Widget>[
            Center(child: Text('牌组首页页')),
            Center(child: Text('复习页')),
            Center(child: Text('统计页')),
            Center(child: Text('导入页')),
            Center(child: Text('我的页')),
          ],
          reviewHostVisible: reviewVisible,
        ),
      ),
    );
    expect(reviewVisible.value, isFalse);
    await tester.tap(find.text('复习'));
    await tester.pumpAndSettle();
    expect(reviewVisible.value, isTrue);
    await tester.tap(find.text('统计'));
    await tester.pumpAndSettle();
    expect(reviewVisible.value, isFalse);
  });

  testWidgets('top bar carries elevation (top-bar exception)', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AppShell(
          tabs: <Widget>[
            Center(child: Text('牌组首页页')),
            Center(child: Text('复习页')),
            Center(child: Text('统计页')),
            Center(child: Text('导入页')),
            Center(child: Text('我的页')),
          ],
        ),
      ),
    );
    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.backgroundColor, AppTheme.tonalPanel);
    expect(appBar.elevation, 4.0);
  });

  testWidgets('no gradient survives in the shell', (tester) async {
    // R1: the shell's top bar is a flat tint, not a gradient.
    // Positive evidence first: the AppBar carries the flat tonal
    // tint. Gradient is not a Widget, so scan Containers and
    // DecoratedBoxes and assert none carries a BoxDecoration with
    // a non-null gradient (the scan may legitimately find none at
    // all once the shell is flat, so no isNotEmpty guard).
    await tester.pumpWidget(
      const MaterialApp(
        home: AppShell(
          tabs: <Widget>[
            Center(child: Text('牌组首页页')),
            Center(child: Text('复习页')),
            Center(child: Text('统计页')),
            Center(child: Text('导入页')),
            Center(child: Text('我的页')),
          ],
        ),
      ),
    );
    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.backgroundColor, AppTheme.tonalPanel);
    for (final container in tester.widgetList<Container>(find.byType(Container))) {
      final decoration = container.decoration;
      if (decoration is BoxDecoration) {
        expect(decoration.gradient, isNull);
      }
    }
    for (final box in tester.widgetList<DecoratedBox>(find.byType(DecoratedBox))) {
      final decoration = box.decoration;
      if (decoration is BoxDecoration) {
        expect(decoration.gradient, isNull);
      }
    }
  });
}
