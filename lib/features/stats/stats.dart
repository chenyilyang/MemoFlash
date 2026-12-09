import '../../data/models.dart';

/// Review statistics computed from revlog rows only, so they are
/// usable from the store, a session's grades, or a test fixture
/// without a database handle.
///
/// Definitions (phase 1, documented because the brief pins only
/// the shape, not the semantics):
/// - [dayStreak]: consecutive local calendar days with at least one
///   review, counted back from the latest review day. It is 0 when
///   the latest review day is before yesterday: a streak that ended
///   two or more days ago is no longer current. (A latest day of
///   yesterday still counts: the user simply has not reviewed yet
///   today.)
/// - [mastered]: distinct cards whose LATEST revlog has `ivl >= 21`
///   days — Anki's mature threshold. A card that later lapsed below
///   21 stops counting; a card that graduated later starts.
/// - [points]: one point per review (revlog row).
/// - [reviewedToday]: revlogs whose local day is today.
/// - [totalReviews]: revlog row count.
///
/// Revlog ids are Anki epoch milliseconds, so the local day of a
/// review is the local day of its id, and "latest" means max id.
class Stats {
  const Stats({
    required this.dayStreak,
    required this.mastered,
    required this.points,
    required this.reviewedToday,
    required this.totalReviews,
  });

  factory Stats.from(List<Revlog> revlogs, {DateTime? now}) {
    final today = _dayOf(now ?? DateTime.now());
    final yesterday = today.subtract(const Duration(days: 1));

    final days = <DateTime>{};
    final latestIvlByCard = <int, ({int id, int ivl})>{};
    var reviewedToday = 0;
    for (final entry in revlogs) {
      final day = _dayOf(
        DateTime.fromMillisecondsSinceEpoch(entry.id ?? 0),
      );
      days.add(day);
      if (day == today) reviewedToday++;
      final previous = latestIvlByCard[entry.cid];
      if (previous == null || (entry.id ?? 0) > previous.id) {
        latestIvlByCard[entry.cid] =
            (id: entry.id ?? 0, ivl: entry.ivl);
      }
    }

    var streak = 0;
    if (days.isNotEmpty) {
      final latest = days.reduce((a, b) => a.isAfter(b) ? a : b);
      if (latest == today || latest == yesterday) {
        var cursor = latest;
        while (days.contains(cursor)) {
          streak++;
          cursor = cursor.subtract(const Duration(days: 1));
        }
      }
    }

    const matureDays = 21;
    final mastered =
        latestIvlByCard.values.where((s) => s.ivl >= matureDays).length;

    return Stats(
      dayStreak: streak,
      mastered: mastered,
      points: revlogs.length,
      reviewedToday: reviewedToday,
      totalReviews: revlogs.length,
    );
  }

  final int dayStreak;
  final int mastered;
  final int points;
  final int reviewedToday;
  final int totalReviews;

  static DateTime _dayOf(DateTime moment) =>
      DateTime(moment.year, moment.month, moment.day);
}
