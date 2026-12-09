/// Legacy-deck migration to FSRS-6 state.
///
/// Matches desktop Anki's FSRS-enable behavior as specified by the
/// design doc: keep the original interval, derive initial FSRS state
/// (stability/difficulty) from the review log when present, defaults
/// otherwise.
///
/// Method: replay the card's revlog through the FSRS-6 update rules
/// in timestamp order (the same idea as py-fsrs `reschedule_card`,
/// which replays logs through `review_card`). The first usable entry
/// initializes S0/D0 from its grade; each later entry updates state
/// with the elapsed days since the previous entry. One deliberate
/// deviation from py-fsrs reschedule: the migrated card KEEPS its
/// original `ivl` (and every other field) — only stability and
/// difficulty are replaced — because the brief pins interval
/// preservation and no-harm means not rewriting the interval the
/// user already has.
///
/// Elapsed days between entries come from revlog millisecond
/// timestamps when both are positive; otherwise the entry's
/// `lastIvl` (days), else 1 day. Entries with an ease code outside
/// 1-4 are skipped for state purposes but still advance the
/// timestamp clock. A card with no usable entries gets the defaults.
library;

import 'dart:math' as math;

import '../data/models.dart';
import 'fsrs6.dart';

class Migration {
  static Card migrate(Card card, List<Revlog> revlogs) {
    final sorted = [...revlogs]
      ..sort((a, b) => (a.id ?? 0).compareTo(b.id ?? 0));
    double? stability;
    double? difficulty;
    int? prevIdMs;
    for (final log in sorted) {
      final rating = Rating.fromEase(log.ease);
      if (rating != null) {
        if (stability == null || difficulty == null) {
          stability = Fsrs6.initialStability(rating);
          difficulty = Fsrs6.initialDifficulty(rating);
        } else {
          double elapsed;
          if (log.id != null &&
              prevIdMs != null &&
              log.id! > 0 &&
              prevIdMs > 0) {
            elapsed = (log.id! - prevIdMs) / 86400000;
          } else if (log.lastIvl > 0) {
            elapsed = log.lastIvl.toDouble();
          } else {
            elapsed = 1.0;
          }
          if (elapsed < 0) elapsed = 0;
          if (elapsed < 1) {
            stability = Fsrs6.shortTermStability(stability, rating);
          } else {
            final r = Fsrs6.retrievability(
                elapsedDays: elapsed, stability: stability);
            stability = rating == Rating.again
                ? Fsrs6.forgetStability(
                    difficulty: difficulty,
                    stability: stability,
                    retrievability: r)
                : Fsrs6.recallStability(
                    difficulty: difficulty,
                    stability: stability,
                    retrievability: r,
                    rating: rating);
          }
          stability = math.max(stability, Fsrs6.stabilityMin);
          difficulty = Fsrs6.nextDifficulty(difficulty, rating);
        }
      }
      prevIdMs = log.id;
    }
    return card.copyWith(
      stability: stability ?? Fsrs6.defaultStability,
      difficulty: difficulty ?? Fsrs6.defaultDifficulty,
    );
  }
}
