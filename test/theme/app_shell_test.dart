import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/theme/app_shell.dart';
import 'package:memojourney/theme/app_theme.dart';

const List<Widget> _testTabs = <Widget>[
  Center(child: Text('牌组首页页')),
  Center(child: Text('复习页')),
  Center(child: Text('统计页')),
  Center(child: Text('导入页')),
  Center(child: Text('我的页')),
];

void main() {
  testWidgets('tapping a tab switches the app bar title', (tester) async {
    expect(
      AppShell.tabLabels,
      const <String>['牌组首页', '复习', '统计', '导入', '我的'],
    );
    expect(
      AppShell.tabIcons,
      const <IconData>[
        Icons.layers,
        Icons.school,
        Icons.bar_chart,
        Icons.download,
        Icons.person,
      ],
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: AppShell(tabs: _testTabs),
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
          tabs: _testTabs,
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

  testWidgets('top bar is flat with surface background and compact height',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AppShell(tabs: _testTabs),
      ),
    );
    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.elevation, 0.0);
    expect(appBar.backgroundColor, AppTheme.surface);
    expect(appBar.scrolledUnderElevation, 0.0);
    expect(appBar.toolbarHeight, 42.0);
  });

  testWidgets(
      'active capsule stays inside bottom bar and aligns across all five tabs with safe area',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const MediaQuery(
        data: MediaQueryData(
          size: Size(390, 844),
          padding: EdgeInsets.only(top: 59, bottom: 34),
        ),
        child: MaterialApp(
          home: AppShell(tabs: _testTabs),
        ),
      ),
    );

    final navBarFinder = find.byType(NavigationBar);
    final outerBarFinder = find
        .ancestor(of: navBarFinder, matching: find.byType(Container))
        .first;
    final capsuleTops = <double>[];

    for (var i = 0; i < AppShell.tabLabels.length; i++) {
      await tester.tap(find.text(AppShell.tabLabels[i]).last);
      await tester.pumpAndSettle();

      final barRect = tester.getRect(outerBarFinder);
      final activeIconFinder = find.descendant(
        of: navBarFinder,
        matching: find.byIcon(AppShell.tabIcons[i]),
      );
      Container? activeCapsule;
      tester.element(activeIconFinder).visitAncestorElements((element) {
        final widget = element.widget;
        if (widget is NavigationBar) return false;
        if (widget is Container && widget.decoration is BoxDecoration) {
          activeCapsule = widget;
          return false;
        }
        return true;
      });
      expect(activeCapsule, isNotNull);
      final capsuleRect = tester.getRect(find.byWidget(activeCapsule!));
      expect(capsuleRect.width, closeTo(56.0, 0.01));
      expect(capsuleRect.height, closeTo(32.0, 0.01));
      expect(capsuleRect.top, greaterThanOrEqualTo(barRect.top + 8.0 - 0.01));
      expect(capsuleRect.bottom, lessThanOrEqualTo(barRect.bottom + 0.01));
      expect(capsuleRect.left, greaterThanOrEqualTo(8.0 - 0.01));
      expect(capsuleRect.right, lessThanOrEqualTo(390.0 - 8.0 + 0.01));
      capsuleTops.add(capsuleRect.top);
    }

    for (final top in capsuleTops) {
      expect(top, closeTo(capsuleTops.first, 0.01));
    }
  });

  testWidgets(
      'bottom navigation bar uses Draft E gradient shell and raised active icon base',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AppShell(tabs: _testTabs),
      ),
    );

    final navBarFinder = find.byType(NavigationBar);
    expect(navBarFinder, findsOneWidget);

    final navBar = tester.widget<NavigationBar>(navBarFinder);
    expect(navBar.height, 76.0);
    expect(navBar.backgroundColor, Colors.transparent);

    final containerAncestors = tester.widgetList<Container>(
      find.ancestor(of: navBarFinder, matching: find.byType(Container)),
    );
    final hasGradientShell = containerAncestors.any((container) {
      final decoration = container.decoration;
      if (decoration is! BoxDecoration) return false;
      final gradient = decoration.gradient;
      if (gradient is! LinearGradient || gradient.colors.length < 2) {
        return false;
      }
      if (gradient.colors.first != const Color(0xFFE9EDF3) ||
          gradient.colors.last != const Color(0xFFE2E7EE)) {
        return false;
      }
      final border = decoration.border;
      if (border is! Border) return false;
      final top = border.top;
      final isWhiteRgb = (top.color.toARGB32() & 0x00FFFFFF) == 0x00FFFFFF;
      return top != BorderSide.none &&
          top.width > 0 &&
          isWhiteRgb &&
          top.color.a > 0;
    });
    expect(hasGradientShell, isTrue);

    final activeIconFinder = find.descendant(
      of: navBarFinder,
      matching: find.byIcon(AppShell.tabIcons[0]),
    );
    expect(activeIconFinder, findsOneWidget);

    var foundRaisedIconBase = false;
    BorderRadiusGeometry? activeIconBorderRadius;
    BoxConstraints? activeIconConstraints;
    tester.element(activeIconFinder).visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is NavigationBar) {
        return false;
      }
      if (widget is Container && widget.decoration is BoxDecoration) {
        foundRaisedIconBase = true;
        activeIconBorderRadius =
            (widget.decoration as BoxDecoration).borderRadius;
        activeIconConstraints = widget.constraints;
        return false;
      }
      return true;
    });
    expect(foundRaisedIconBase, isTrue);
    // The raised base is a capsule (stadium): 56x32 with fully
    // rounded ends, matching the capsule silhouette its shadow draws.
    expect(activeIconBorderRadius, BorderRadius.circular(16.0));
    expect(activeIconConstraints?.maxWidth, 56.0);
    expect(activeIconConstraints?.maxHeight, 32.0);
  });

  testWidgets('no deep-teal residue in the shell widget tree', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AppShell(tabs: _testTabs),
      ),
    );

    const deepTeal = Color.fromARGB(0xFF, 0x1B, 0x6E, 0x66);
    final foundColors = <Color>[];

    void collectBoxDecoration(Decoration? decoration) {
      if (decoration is BoxDecoration) {
        if (decoration.color != null) foundColors.add(decoration.color!);
        final gradient = decoration.gradient;
        if (gradient != null) {
          foundColors.addAll(gradient.colors);
        }
        final border = decoration.border;
        if (border is Border) {
          foundColors.addAll([
            border.top.color,
            border.right.color,
            border.bottom.color,
            border.left.color,
          ]);
        }
        final shadows = decoration.boxShadow;
        if (shadows != null) {
          for (final shadow in shadows) {
            foundColors.add(shadow.color);
          }
        }
      }
    }

    for (final widget in tester.allWidgets) {
      if (widget is Scaffold && widget.backgroundColor != null) {
        foundColors.add(widget.backgroundColor!);
      } else if (widget is AppBar) {
        if (widget.backgroundColor != null) {
          foundColors.add(widget.backgroundColor!);
        }
        if (widget.foregroundColor != null) {
          foundColors.add(widget.foregroundColor!);
        }
        if (widget.shadowColor != null) {
          foundColors.add(widget.shadowColor!);
        }
        if (widget.surfaceTintColor != null) {
          foundColors.add(widget.surfaceTintColor!);
        }
      } else if (widget is NavigationBar) {
        if (widget.backgroundColor != null) {
          foundColors.add(widget.backgroundColor!);
        }
        if (widget.indicatorColor != null) {
          foundColors.add(widget.indicatorColor!);
        }
        if (widget.shadowColor != null) {
          foundColors.add(widget.shadowColor!);
        }
        if (widget.surfaceTintColor != null) {
          foundColors.add(widget.surfaceTintColor!);
        }
      } else if (widget is Container) {
        if (widget.color != null) foundColors.add(widget.color!);
        collectBoxDecoration(widget.decoration);
      } else if (widget is DecoratedBox) {
        collectBoxDecoration(widget.decoration);
      } else if (widget is ColoredBox) {
        foundColors.add(widget.color);
      } else if (widget is Material) {
        if (widget.color != null) foundColors.add(widget.color!);
        if (widget.shadowColor != null) foundColors.add(widget.shadowColor!);
        if (widget.surfaceTintColor != null) {
          foundColors.add(widget.surfaceTintColor!);
        }
      } else if (widget is Icon && widget.color != null) {
        foundColors.add(widget.color!);
      } else if (widget is IconTheme && widget.data.color != null) {
        foundColors.add(widget.data.color!);
      } else if (widget is Text && widget.style?.color != null) {
        foundColors.add(widget.style!.color!);
      } else if (widget is DefaultTextStyle && widget.style.color != null) {
        foundColors.add(widget.style.color!);
      } else if (widget is Divider && widget.color != null) {
        foundColors.add(widget.color!);
      }
    }

    expect(foundColors.where((c) => c == deepTeal), isEmpty);
  });
}
