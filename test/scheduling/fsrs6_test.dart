import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/models.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/scheduling/fsrs6.dart';
import 'package:memojourney/scheduling/migration.dart';

void main() {
  // Reference-vector fixture, documented: a review card reviewed
  // exactly on time (elapsed == ivl == 1 day, so R == 0.9), with
  // stability 1.0 and difficulty 5.0. FSRS-6 Good on this state
  // yields S' = 4.2326, i.e. a 4-day interval. Cross-checked against
  // the py-fsrs 6.2.0 reference implementation (same inputs give
  // S = 4.2326, D = 4.9902, 4 days before fuzzing).
  final reviewCard = Card(
    id: 1,
    nid: 1,
    did: 1,
    ord: 0,
    type: 2,
    queue: 2,
    due: 100,
    ivl: 1,
    reps: 3,
    stability: 1.0,
    difficulty: 5.0,
  );
  final sm2Card = Card(
    id: 2,
    nid: 2,
    did: 1,
    ord: 0,
    type: 2,
    queue: 2,
    due: 110,
    ivl: 10,
    factor: 2500,
    reps: 12,
    lapses: 1,
  );
  // Three review-log entries, one day apart, then three days apart
  // (ids are millisecond timestamps).
  final revlogs = [
    Revlog(id: 1700000000000, cid: 2, ease: 3, ivl: 1, lastIvl: 0, type: 1),
    Revlog(id: 1700086400000, cid: 2, ease: 3, ivl: 3, lastIvl: 1, type: 1),
    Revlog(id: 1700345600000, cid: 2, ease: 4, ivl: 10, lastIvl: 3, type: 1),
  ];

  test('FSRS-6 next interval matches reference vector', () {
    final result = Fsrs6.next(reviewCard, Rating.good);
    expect(result.nextInterval.inDays, 4);
  });
  test('legacy card keeps interval and derives state from revlog', () {
    final migrated = Migration.migrate(sm2Card, revlogs);
    expect(migrated.ivl, sm2Card.ivl);
    expect(migrated.stability, greaterThan(0));
    // Pinned oracle values (final-review fix) for the documented
    // 3-entry Good/Good/Easy replay: S = 30.7606, D = 1.0.
    expect(migrated.stability, closeTo(30.7606, 0.01));
    expect(migrated.difficulty, closeTo(1.0, 0.01));
  });
  test('legacy card without revlog uses defaults', () {
    final migrated = Migration.migrate(sm2Card, []);
    expect(migrated.ivl, sm2Card.ivl);
    expect(migrated.stability, Fsrs6.defaultStability);
  });

  test('first review initializes stability and difficulty', () {
    final result = Fsrs6.next(const Card(type: 0), Rating.good);
    expect(result.stability, Fsrs6.defaultStability);
    expect(result.difficulty, closeTo(2.1181, 0.001));
    expect(result.nextInterval.inDays, 2);
  });

  test('Again drops stability and raises difficulty', () {
    final result = Fsrs6.next(reviewCard, Rating.again);
    expect(result.stability, closeTo(0.3168, 0.001));
    expect(result.difficulty, closeTo(8.3418, 0.001));
    expect(result.nextInterval.inDays, 1);
  });

  test('same-day Good keeps stability at the short-term floor', () {
    final card = reviewCard.copyWith(
      stability: 4.2326,
      difficulty: 4.9902,
      ivl: 4,
    );
    final result = Fsrs6.next(card, Rating.good, elapsedDays: 0);
    expect(result.stability, closeTo(4.2326, 0.001));
    expect(result.nextInterval.inDays, 4);
  });

  test('difficulty clamps at the floor', () {
    final card = reviewCard.copyWith(stability: 5.0, difficulty: 1.0, ivl: 5);
    final result = Fsrs6.next(card, Rating.easy);
    expect(result.difficulty, 1.0);
  });

  test('DeckConfig carries Anki defaults and round-trips', () {
    const config = DeckConfig();
    expect(config.learningSteps,
        [const Duration(minutes: 1), const Duration(minutes: 10)]);
    expect(config.graduatingInterval, const Duration(days: 1));
    expect(config.lapseRelearningSteps, [const Duration(minutes: 10)]);
    final restored = DeckConfig.fromMap(config.toMap());
    expect(restored.learningSteps, config.learningSteps);
    expect(restored.graduatingInterval, config.graduatingInterval);
    expect(restored.lapseRelearningSteps, config.lapseRelearningSteps);
    expect(Deck.fromMap(Deck(id: 3, configId: 7).toMap()).configId, 7);
  });

  test('DeckConfig persists through the file-backed store', () async {
    final dir = await Directory.systemTemp.createTemp('memojourney-fsrs-');
    final db = AnkiDatabase.openFile('${dir.path}/test.db');
    try {
      final repo = DeckConfigRepository(db);
      await repo.insert(const DeckConfig(id: 1, name: 'Default'));
      final read = await repo.getById(1);
      expect(read, isNotNull);
      expect(read!.graduatingInterval, const Duration(days: 1));
    } finally {
      await db.close();
      await dir.delete(recursive: true);
    }
  });
}
