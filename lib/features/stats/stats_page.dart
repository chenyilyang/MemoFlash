import 'dart:io';

import 'package:flutter/material.dart' hide Card;
import 'package:path_provider/path_provider.dart';

import '../../data/anki_database.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';
import '../../theme/app_theme.dart';
import '../decks/deck_home.dart';
import 'stats.dart';

/// Statistics page (统计 tab body): bare regular-weight tabular
/// figures (Day Streak / Points / Words Mastered) plus today's
/// progress. True zeros print as `0`; a figure with no data behind
/// it prints as a grey dash. RUL-10: Day Streak is the dash case —
/// with no review history (`totalReviews == 0`) there is no streak
/// to report, so it prints a muted `—`; otherwise it prints the
/// number, including a lapsed streak of 0.
///
/// [dueToday] is the number of cards still due today across all
/// decks; today's progress is reviewed / (reviewed + due). With
/// nothing reviewed and nothing due, progress is 0.
class StatsPage extends StatelessWidget {
  const StatsPage({super.key, required this.stats, this.dueToday = 0});

  final Stats stats;
  final int dueToday;

  double get progress {
    final total = stats.reviewedToday + dueToday;
    return total == 0 ? 0.0 : stats.reviewedToday / total;
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            // RUL-10: no review history means no streak exists to
            // report, so the figure is undefined (muted dash), not
            // a zero. A lapsed streak (reviews exist, chain broke)
            // is a measured zero and still renders as a number.
            _StatCell(
              label: '连续天数',
              value:
                  stats.totalReviews == 0 ? '—' : '${stats.dayStreak}',
              valueColor:
                  stats.totalReviews == 0 ? AppTheme.muted : null,
            ),
            const SizedBox(width: 12),
            _StatCell(label: '积分', value: '${stats.points}'),
            const SizedBox(width: 12),
            _StatCell(label: '已掌握', value: '${stats.mastered}'),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppTheme.tonalPanel,
            borderRadius: BorderRadius.circular(AppTheme.cardRadius),
            border: Border.all(color: AppTheme.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('今日已复习 ${stats.reviewedToday} 张 · 待复习 $dueToday 张'),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: progress,
                backgroundColor: AppTheme.border,
                valueColor:
                    const AlwaysStoppedAnimation<Color>(AppTheme.accent),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StatCell extends StatelessWidget {
  const _StatCell({required this.label, required this.value, this.valueColor});

  final String label;
  final String value;

  /// Optional value color override (e.g. muted for the RUL-10 dash);
  /// null keeps the default inherited ink.
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        decoration: BoxDecoration(
          color: AppTheme.tonalPanel,
          borderRadius: BorderRadius.circular(AppTheme.cardRadius),
          border: Border.all(color: AppTheme.border),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: AppTheme.tabularFigure(fontSize: 20)
                  .copyWith(color: valueColor),
            ),
            const SizedBox(height: 4),
            Text(label),
          ],
        ),
      ),
    );
  }
}

/// Loads [StatsPage] from the app store (same paths as
/// [ReviewSessionLoader]): all revlogs for [Stats], all cards for
/// today's due count, and the `crt` meta for the Anki due anchor.
class StatsPageLoader extends StatefulWidget {
  const StatsPageLoader({super.key, this.refreshSignal});

  /// Same shared signal as the deck-home loader (2026-11-03
  /// fix): import and review-pop bumps reload stats too, so its
  /// 待复习 count cannot stay pre-review.
  final Listenable? refreshSignal;

  @override
  State<StatsPageLoader> createState() => _StatsPageLoaderState();
}

class _StatsPageLoaderState extends State<StatsPageLoader> {
  late Future<({Stats stats, int dueToday})> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
    widget.refreshSignal?.addListener(_refresh);
  }

  @override
  void dispose() {
    widget.refreshSignal?.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {
      _future = _load();
    });
  }

  Future<({Stats stats, int dueToday})> _load() async {
    final dir = await getApplicationDocumentsDirectory();
    final base = Directory('${dir.path}/memojourney');
    // First-launch guarantee (Task 12, same as ReviewSession.open
    // and DeckHomeLoader): sqlite CANTOPENs (14) when the parent
    // directory is missing.
    await base.create(recursive: true);
    await Directory('${base.path}/media').create(recursive: true);
    final db = AnkiDatabase.openFile('${base.path}/collection.db');
    try {
      final revlogs = await RevlogRepository(db).getAll();
      final decks = await DeckRepository(db).getAll();
      final cards = await CardRepository(db).getAll();
      // Per-deck anchors (final-review fix): each deck's due
      // count uses ITS OWN collection creation (`crt_<deckId>`,
      // global `crt` fallback), never another deck's anchor.
      final globalCrt = await db.meta('crt');
      final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final byDeck = <int, List<Card>>{};
      for (final card in cards) {
        (byDeck[card.did] ??= []).add(card);
      }
      var dueToday = 0;
      for (final deck in decks) {
        final crt = (deck.id != null
                ? await db.meta('crt_${deck.id}')
                : null) ??
            globalCrt;
        final todayAnkiDay = crt == null ? 0 : _ankiDay(crt, nowSeconds);
        dueToday += DeckProgress.summarize(
          deck,
          byDeck[deck.id] ?? const [],
          todayAnkiDay,
          nowSeconds,
        ).due;
      }
      return (stats: Stats.from(revlogs), dueToday: dueToday);
    } finally {
      await db.close();
    }
  }

  static int _ankiDay(int crt, int nowSeconds) {
    final day = (nowSeconds - crt) ~/ 86400;
    return day < 0 ? 0 : day;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<({Stats stats, int dueToday})>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return LoadErrorCard(
            onRetry: () {
              if (!mounted) return;
              setState(() {
                _future = _load();
              });
            },
          );
        }
        final data = snapshot.data!;
        return StatsPage(stats: data.stats, dueToday: data.dueToday);
      },
    );
  }
}
