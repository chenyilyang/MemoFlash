/// FSRS-6 scheduler (pure scheduling math, no state machine).
///
/// Implemented from the published FSRS-6 algorithm as embodied by the
/// reference implementations:
/// - open-spaced-repetition/py-fsrs 6.2.0 (`Scheduler` in
///   `scheduler.py`), which tracks open-spaced-repetition/fsrs-rs and
///   desktop Anki's FSRS-6 (Anki 25.07+).
/// - Default parameters are the FSRS-6 defaults shipped by both.
///
/// Cross-checked numerically against py-fsrs 6.2.0: the reference
/// vector in the test (review card S = 1.0, D = 5.0, reviewed on
/// time after 1 day, Good) gives S' = 4.2326, D' = 4.9902, 4 days
/// in both implementations (py-fsrs fuzzing disabled for the
/// comparison; this module never fuzzes, so Task 7 previews are
/// deterministic).
///
/// Scope notes:
/// - No parameter optimization (design decision: no-harm mutual
///   recognition only).
/// - No interval fuzzing: intervals are deterministic whole days.
/// - Learning-step presentation (new / learning / relearning cards,
///   Again previews) is NOT handled here: [next] returns pure FSRS
///   intervals (clamped to >= 1 day). The caller (Task 7) presents
///   Again via the deck's lapse relearning steps and new cards via
///   the deck's learning steps.
/// - `elapsedDays` defaults to the card's `ivl` (reviewed when due).
///   Callers that know the true days since last review (e.g. overdue
///   cards) pass it explicitly.
library;

import 'dart:math' as math;

import '../data/models.dart';

/// Anki ease codes: 1 Again, 2 Hard, 3 Good, 4 Easy.
enum Rating {
  again(1),
  hard(2),
  good(3),
  easy(4);

  const Rating(this.value);
  final int value;

  /// Maps an Anki revlog `ease` code to a rating, or null when the
  /// code is outside 1-4 (defensive; real revlogs never do this).
  static Rating? fromEase(int ease) {
    for (final rating in Rating.values) {
      if (rating.value == ease) return rating;
    }
    return null;
  }
}

/// The outcome of one [Fsrs6.next] call.
class SchedulingResult {
  const SchedulingResult({
    required this.nextInterval,
    required this.stability,
    required this.difficulty,
  });

  /// Whole-day interval to the next review (clamped to
  /// [Fsrs6.maximumIntervalDays], never below 1 day).
  final Duration nextInterval;
  final double stability;
  final double difficulty;
}

class Fsrs6 {
  /// FSRS-6 default weights (w[0..20]), as shipped by py-fsrs 6.2.0
  /// and fsrs-rs / desktop Anki.
  static const List<double> weights = [
    0.212, // w0: initial stability, Again
    1.2931, // w1: initial stability, Hard
    2.3065, // w2: initial stability, Good
    8.2956, // w3: initial stability, Easy
    6.4133, // w4: initial difficulty base
    0.8334, // w5: initial difficulty decay
    3.0194, // w6: difficulty change rate
    0.001, // w7: difficulty mean-reversion weight
    1.8722, // w8: recall stability, exp factor
    0.1666, // w9: recall stability, stability exponent
    0.796, // w10: recall stability, retrievability factor
    1.4835, // w11: forget stability factor
    0.0614, // w12: forget stability, difficulty exponent
    0.2629, // w13: forget stability, stability exponent
    1.6483, // w14: forget stability, retrievability factor
    0.6014, // w15: hard penalty
    1.8729, // w16: easy bonus
    0.5425, // w17: short-term stability factor
    0.0912, // w18: short-term stability offset
    0.0658, // w19: short-term stability, stability exponent
    0.1542, // w20: forgetting-curve decay magnitude
  ];

  /// Desired retention for interval computation (Anki default).
  static const double defaultRetention = 0.9;

  /// Maximum interval in days (Anki default, ~100 years).
  static const int maximumIntervalDays = 36500;

  /// Stability floor (reference: STABILITY_MIN).
  static const double stabilityMin = 0.001;

  /// Difficulty range (reference: MIN/MAX_DIFFICULTY).
  static const double difficultyMin = 1.0;
  static const double difficultyMax = 10.0;

  /// Forgetting-curve decay: -w[20].
  static double get decay => -weights[20];

  /// Forgetting-curve factor, derived from retention 0.9:
  /// 0.9^(1/decay) - 1. Constant by construction, independent of
  /// the retention requested for any single interval.
  static double get factor => math.pow(0.9, 1 / decay) - 1;

  /// Default memory state for a card with no review history: the
  /// neutral new-card Good state.
  static double get defaultStability => weights[2];
  static double get defaultDifficulty => initialDifficulty(Rating.good);

  /// Initial stability for a first review with [rating].
  static double initialStability(Rating rating) =>
      math.max(weights[rating.value - 1], stabilityMin);

  /// Initial difficulty for a first review with [rating].
  static double initialDifficulty(Rating rating) {
    final value = weights[4] - math.exp(weights[5] * (rating.value - 1)) + 1;
    return value.clamp(difficultyMin, difficultyMax);
  }

  /// Unclamped initial difficulty for Easy: the mean-reversion
  /// target of the difficulty update (reference uses clamp=False).
  static double _initialDifficultyEasyUnclamped() =>
      weights[4] - math.exp(weights[5] * 3) + 1;

  /// Retrievability after [elapsedDays] at [stability]:
  /// R = (1 + factor * t / S) ^ decay.
  static double retrievability({
    required double elapsedDays,
    required double stability,
  }) =>
      math.pow(1 + factor * elapsedDays / stability, decay).toDouble();

  /// Whole-day interval for [stability] at [desiredRetention],
  /// rounded to full days and clamped to [1, maximumIntervalDays].
  static int intervalFor(
    double stability, {
    double desiredRetention = defaultRetention,
  }) {
    final interval = (stability / factor) *
        (math.pow(desiredRetention, 1 / decay) - 1);
    return interval.round().clamp(1, maximumIntervalDays);
  }

  /// Next difficulty after [rating] on a card at [difficulty].
  static double nextDifficulty(double difficulty, Rating rating) {
    final deltaDifficulty = -(weights[6] * (rating.value - 3));
    final damped = (10.0 - difficulty) * deltaDifficulty / 9.0;
    final arg2 = difficulty + damped;
    final value = weights[7] * _initialDifficultyEasyUnclamped() +
        (1 - weights[7]) * arg2;
    return value.clamp(difficultyMin, difficultyMax);
  }

  /// Stability after a successful recall (Hard/Good/Easy).
  static double recallStability({
    required double difficulty,
    required double stability,
    required double retrievability,
    required Rating rating,
  }) {
    final hardPenalty = rating == Rating.hard ? weights[15] : 1.0;
    final easyBonus = rating == Rating.easy ? weights[16] : 1.0;
    return stability *
        (1 +
            math.exp(weights[8]) *
                (11 - difficulty) *
                math.pow(stability, -weights[9]) *
                (math.exp((1 - retrievability) * weights[10]) - 1) *
                hardPenalty *
                easyBonus);
  }

  /// Stability after a failure (Again): the smaller of the
  /// long-term and short-term forget terms.
  static double forgetStability({
    required double difficulty,
    required double stability,
    required double retrievability,
  }) {
    final longTerm = weights[11] *
        math.pow(difficulty, -weights[12]) *
        (math.pow(stability + 1, weights[13]) - 1) *
        math.exp((1 - retrievability) * weights[14]);
    final shortTerm = stability / math.exp(weights[17] * weights[18]);
    return math.min(longTerm, shortTerm);
  }

  /// Stability after a same-day review (elapsed < 1 day). For
  /// Good/Easy the increase is floored at 1.0, so stability never
  /// decreases on a same-day success.
  static double shortTermStability(double stability, Rating rating) {
    var increase = math.exp(weights[17] * (rating.value - 3 + weights[18])) *
        math.pow(stability, -weights[19]);
    if (rating == Rating.good || rating == Rating.easy) {
      increase = math.max(increase, 1.0);
    }
    return math.max(stability * increase, stabilityMin);
  }

  /// Schedules [card] after [rating].
  ///
  /// Cards without FSRS state (null stability/difficulty) are
  /// initialized: S = S0(rating), D = D0(rating). Cards with state
  /// use the elapsed time since last review ([elapsedDays], or the
  /// card's `ivl` when omitted): same-day reviews use the
  /// short-term formula, otherwise recall/forget by rating.
  static SchedulingResult next(
    Card card,
    Rating rating, {
    double desiredRetention = defaultRetention,
    double? elapsedDays,
  }) {
    final hasState = card.stability != null && card.difficulty != null;
    if (!hasState) {
      final stability = initialStability(rating);
      final difficulty = initialDifficulty(rating);
      return SchedulingResult(
        nextInterval: Duration(
            days: intervalFor(stability, desiredRetention: desiredRetention)),
        stability: stability,
        difficulty: difficulty,
      );
    }
    final stability = card.stability!;
    final difficulty = card.difficulty!;
    final elapsed = math.max(0.0, elapsedDays ?? card.ivl.toDouble());
    double newStability;
    if (elapsed < 1) {
      newStability = shortTermStability(stability, rating);
    } else {
      final r = retrievability(elapsedDays: elapsed, stability: stability);
      newStability = rating == Rating.again
          ? forgetStability(
              difficulty: difficulty, stability: stability, retrievability: r)
          : recallStability(
              difficulty: difficulty,
              stability: stability,
              retrievability: r,
              rating: rating);
    }
    newStability = math.max(newStability, stabilityMin);
    final newDifficulty = nextDifficulty(difficulty, rating);
    return SchedulingResult(
      nextInterval: Duration(
          days:
              intervalFor(newStability, desiredRetention: desiredRetention)),
      stability: newStability,
      difficulty: newDifficulty,
    );
  }
}
