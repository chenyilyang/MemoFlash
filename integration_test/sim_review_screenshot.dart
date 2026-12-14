// ignore_for_file: avoid_print, deprecated_member_use

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart' hide Card;
import 'package:memojourney/features/decks/deck_home.dart';
import 'package:memojourney/features/review/review_page.dart';
import 'package:memojourney/main.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  runApp(const MemoJourneyApp());
  unawaited(_driveReviewScreenshot());
}

T? _findWidget<T extends Widget>(Element? root) {
  if (root == null) return null;
  T? found;
  void visit(Element element) {
    if (found != null) return;
    final widget = element.widget;
    if (widget is T) {
      found = widget;
      return;
    }
    element.visitChildren(visit);
  }

  visit(root);
  return found;
}

Future<void> _driveReviewScreenshot() async {
  DeckHome? deckHome;
  DeckProgress? target;

  for (var i = 0; i < 120; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final root = WidgetsBinding.instance.rootElement;
    final candidate = _findWidget<DeckHome>(root);
    if (candidate != null) {
      final eligible = candidate.decks
          .where((d) =>
              d.total > 0 && d.deck.id != null && d.deck.name != 'Default')
          .toList();
      if (eligible.isNotEmpty) {
        deckHome = candidate;
        final dueList = eligible.where((d) => d.due > 0).toList();
        target = dueList.isNotEmpty ? dueList.first : eligible.first;
        break;
      }
    }
  }

  if (deckHome == null || target == null) {
    print('[SIM_REVIEW] ERROR DeckHome with non-empty deck not found');
    return;
  }

  print(
    '[SIM_REVIEW] Opening deck ${target.deck.name} '
    '(id=${target.deck.id}, due=${target.due}, total=${target.total})',
  );
  deckHome.onOpenDeck?.call(target.deck);

  ReviewPage? reviewPage;
  for (var i = 0; i < 60; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final root = WidgetsBinding.instance.rootElement;
    reviewPage = _findWidget<ReviewPage>(root);
    if (reviewPage != null) break;
  }

  if (reviewPage == null) {
    print('[SIM_REVIEW] ERROR ReviewPage did not appear');
    return;
  }

  // Wait for WKWebView HTML/CSS/media load.
  await Future<void>.delayed(const Duration(seconds: 6));

  final docs = await getApplicationDocumentsDirectory();
  final readyFile = File('${docs.path}/review_ready.txt');
  await readyFile.writeAsString(
    'ready: ${target.deck.name} (id=${target.deck.id})',
  );
  print('[SIM_REVIEW] READY ${target.deck.name}');
}
