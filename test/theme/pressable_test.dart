import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/theme/app_theme.dart';
import 'package:memojourney/theme/pressable.dart';

void main() {
  testWidgets('Pressable reports pressed on tap down and releases on tap up',
      (tester) async {
    var lastPressed = false;
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Pressable(
          onTap: () => tapped = true,
          builder: (context, pressed) {
            lastPressed = pressed;
            return Container(
              key: const ValueKey('press-target'),
              width: 100,
              height: 40,
              decoration: BoxDecoration(
                boxShadow: pressed ? AppTheme.insetSm : AppTheme.raisedSm,
              ),
            );
          },
        ),
      ),
    );
    expect(lastPressed, isFalse);

    final gesture =
        await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('press-target'))));
    await tester.pump();
    expect(lastPressed, isTrue);
    final pressedContainer =
        tester.widget<Container>(find.byKey(const ValueKey('press-target')));
    expect(
      (pressedContainer.decoration! as BoxDecoration).boxShadow,
      AppTheme.insetSm,
    );

    await gesture.up();
    await tester.pump();
    expect(lastPressed, isFalse);
    expect(tapped, isTrue);
    final releasedContainer =
        tester.widget<Container>(find.byKey(const ValueKey('press-target')));
    expect(
      (releasedContainer.decoration! as BoxDecoration).boxShadow,
      AppTheme.raisedSm,
    );
  });

  testWidgets('Pressable with null onTap never reports pressed',
      (tester) async {
    var lastPressed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Pressable(
          onTap: null,
          builder: (context, pressed) {
            lastPressed = pressed;
            return const SizedBox(
              key: ValueKey('press-target'),
              width: 100,
              height: 40,
            );
          },
        ),
      ),
    );
    final gesture =
        await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('press-target'))));
    await tester.pump();
    expect(lastPressed, isFalse);
    await gesture.up();
    await tester.pump();
    expect(lastPressed, isFalse);
  });

  testWidgets('Pressable releases when the gesture is cancelled',
      (tester) async {
    var lastPressed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Pressable(
          onTap: () {},
          builder: (context, pressed) {
            lastPressed = pressed;
            return const SizedBox(
              key: ValueKey('press-target'),
              width: 100,
              height: 40,
            );
          },
        ),
      ),
    );
    final gesture =
        await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('press-target'))));
    await tester.pump();
    expect(lastPressed, isTrue);
    await gesture.cancel();
    await tester.pump();
    expect(lastPressed, isFalse);
  });
}
