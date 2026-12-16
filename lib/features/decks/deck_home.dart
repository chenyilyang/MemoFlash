import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart' hide Card;
import 'package:path_provider/path_provider.dart';

import '../../audio/audio_service.dart';
import '../../data/anki_database.dart';
import '../../data/models.dart';
import '../../data/repositories.dart';
import '../../theme/app_progress_bar.dart';
import '../../theme/app_theme.dart';
import '../../theme/pressable.dart';
import '../../translation/translation_service.dart';
import '../../translation/translation_settings.dart';
import '../review/review_page.dart';
import '../settings/settings_page.dart';
import '../stats/stats.dart';

/// Local-time greeting for the deck home eyebrow.
String greetingForTime(DateTime now) {
  final hour = now.hour;
  if (hour >= 5 && hour <= 10) return '早上好';
  if (hour >= 11 && hour <= 12) return '中午好';
  if (hour >= 13 && hour <= 17) return '下午好';
  if (hour >= 18 && hour <= 22) return '晚上好';
  return '夜深了';
}

/// Per-deck review progress, computed from the deck's cards.
///
/// Due counting uses the shared [isCardDue] rule (same as the
/// review session's queue filtering) and the same anchor: review
/// cards carry Anki day numbers (days since their own collection's
/// creation, from the store's per-deck `crt_<deckId>` meta),
/// learning and relearning cards carry epoch seconds, new cards
/// are always due. [todayAnkiDay] is days since THIS deck's
/// collection creation; [nowSeconds] is epoch seconds. Do NOT
/// pass epoch-day numbers as [todayAnkiDay] — that was the Task 7
/// review finding — and do NOT pass another deck's day number.
class DeckProgress {
  const DeckProgress({
    required this.deck,
    required this.total,
    required this.due,
    this.newCount = 0,
    int? reviewDue,
  }) : reviewDue = reviewDue ?? (due > newCount ? due - newCount : 0);

  factory DeckProgress.summarize(
    Deck deck,
    List<Card> cards,
    int todayAnkiDay,
    int nowSeconds,
  ) {
    var due = 0;
    var newCount = 0;
    var reviewDue = 0;
    for (final card in cards) {
      final isDue = isCardDue(card, todayAnkiDay, nowSeconds);
      if (card.type == 0) {
        newCount++;
      } else if (isDue) {
        reviewDue++;
      }
      if (isDue) due++;
    }
    return DeckProgress(
      deck: deck,
      total: cards.length,
      due: due,
      newCount: newCount,
      reviewDue: reviewDue,
    );
  }

  final Deck deck;
  final int total;
  final int due;
  final int newCount;

  /// Due cards excluding new cards (type != 0).
  final int reviewDue;

  /// Fraction of the deck already done: 0 for an empty deck.
  double get progress => total == 0 ? 0.0 : (total - due) / total;
}

/// One node of the deck tree. Anki nests decks with `::` in the
/// name; [buildDeckTree] splits on it. [summary] is null for a
/// synthetic intermediate node (a parent segment with no deck of
/// its own in the store).
///
/// Displayed counts are always aggregated (2026-11-03 fix): a
/// node's row shows its own counts plus every descendant's, so a
/// parent deck with 0 cards of its own no longer reads 0/0. The
/// home header/tiles/queue still sum [DeckHome.decks] directly
/// and must never sum these node aggregates again.
class DeckNode {
  DeckNode({
    required this.name,
    this.summary,
    List<DeckProgress>? duplicateSummaries,
    List<DeckNode>? children,
  })  : duplicateSummaries = duplicateSummaries ?? [],
        children = children ?? [];

  final String name;

  /// Null for a synthetic intermediate node until a deck of its own
  /// is attached (see [buildDeckTree]).
  DeckProgress? summary;

  /// Legacy duplicate deck rows sharing the same path, kept so totals
  /// and cascade delete still cover pre-existing duplicate data safely.
  final List<DeckProgress> duplicateSummaries;
  final List<DeckNode> children;

  /// Own due + all descendants' due, recursively.
  int get aggregateDue =>
      (summary?.due ?? 0) +
      duplicateSummaries.fold<int>(0, (sum, s) => sum + s.due) +
      children.fold<int>(0, (sum, child) => sum + child.aggregateDue);

  /// Own total + all descendants' total, recursively.
  int get aggregateTotal =>
      (summary?.total ?? 0) +
      duplicateSummaries.fold<int>(0, (sum, s) => sum + s.total) +
      children.fold<int>(0, (sum, child) => sum + child.aggregateTotal);

  /// Progress on the aggregated counts: 0 for an empty subtree.
  double get aggregateProgress => aggregateTotal == 0
      ? 0.0
      : (aggregateTotal - aggregateDue) / aggregateTotal;

  /// All concrete deck summaries in this subtree (self + descendants).
  List<DeckProgress> get subtreeSummaries => [
        ?summary,
        ...duplicateSummaries,
        for (final child in children) ...child.subtreeSummaries,
      ];

  /// Count of concrete descendant decks beneath this node.
  int get descendantDeckCount =>
      children.fold(0, (sum, child) => sum + child.subtreeSummaries.length);
}

/// Groups [summaries] into a forest by `::` segments, preserving
/// first-seen order at every level.
List<DeckNode> buildDeckTree(List<DeckProgress> summaries) {
  final roots = <DeckNode>[];
  for (final summary in summaries) {
    final segments = summary.deck.name
        .split('::')
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.isEmpty) continue;
    var level = roots;
    var node = DeckNode(name: '');
    for (final segment in segments) {
      final existing = level.where((n) => n.name == segment);
      if (existing.isEmpty) {
        node = DeckNode(name: segment);
        level.add(node);
      } else {
        node = existing.first;
      }
      level = node.children;
    }
    // The leaf node takes the primary summary; legacy duplicate rows at
    // the same path are retained so counts and deletion stay accurate.
    if (node.summary == null) {
      node.summary = summary;
    } else {
      node.duplicateSummaries.add(summary);
    }
  }
  return roots;
}

/// Deck home (牌组首页 tab body): greeting header, count tiles,
/// due-queue track, flat accent create-deck entry, and the deck
/// tree with progress bars.
///
/// Native chrome only: tapping a deck calls [onOpenDeck]; creating
/// a deck calls [onCreateDeck]; the page itself never renders card
/// bodies and never touches templates.
///
/// The queue track shows today's review queue: [queueReviewed] of
/// [queueTotal]. When both are null it is derived from the decks
/// (reviewed = total − due), so the loader needs no changes.
class DeckHome extends StatelessWidget {
  const DeckHome({
    super.key,
    required this.decks,
    this.onOpenDeck,
    this.onCreateDeck,
    this.onDeleteDeck,
    this.queueReviewed,
    this.queueTotal,
    this.reviewedToday = 0,
    this.now,
  });

  final List<DeckProgress> decks;
  final ValueChanged<Deck>? onOpenDeck;
  final VoidCallback? onCreateDeck;
  final ValueChanged<DeckNode>? onDeleteDeck;

  /// Today's queue, when known explicitly (tests / future loader
  /// data). Null derives the track from [reviewedToday] and due counts.
  /// Test seam only; production callers leave both null.
  final int? queueReviewed;
  final int? queueTotal;
  final int reviewedToday;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    // Presentation-only filter (Task 12): the Anki-supplied
    // `Default` deck (id 1) ships inside imported packages with 0
    // cards; on its own it is meaningless, but the row must NOT
    // be deleted — a package may hang cards under did 1. A
    // Default WITH cards stays visible.
    final visible = decks
        .where((d) => !(d.deck.name == 'Default' && d.total == 0))
        .toList();
    if (visible.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppTheme.cardPadding + 6),
            decoration: BoxDecoration(
              color: AppTheme.card,
              borderRadius: BorderRadius.circular(AppTheme.cardRadius),
              border: Border.all(color: AppTheme.hairline),
              boxShadow: AppTheme.raisedLg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.layers_outlined,
                  size: 36,
                  color: AppTheme.ink400,
                ),
                const SizedBox(height: 12),
                const Text(
                  '暂无牌组，请先导入',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.ink900,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  '你也可以直接新建一个空白牌组',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.ink500,
                  ),
                ),
                const SizedBox(height: 18),
                _CreateDeckButton(onTap: onCreateDeck),
              ],
            ),
          ),
        ),
      );
    }
    final tree = buildDeckTree(visible);
    var totalReviewDue = 0;
    var totalNew = 0;
    for (final d in visible) {
      totalReviewDue += d.reviewDue;
      totalNew += d.newCount;
    }
    final heroDue = totalReviewDue + totalNew;
    // Queue track: explicit values win; otherwise derived from
    // today's completed reviews and remaining due+new.
    final reviewed = queueReviewed ?? reviewedToday;
    final queueSize = queueTotal ?? (reviewedToday + heroDue);
    Deck? startReviewDeck;
    if (heroDue > 0) {
      final dueDecks = visible.where((d) => (d.reviewDue + d.newCount) > 0);
      startReviewDeck =
          dueDecks.isNotEmpty ? dueDecks.first.deck : visible.first.deck;
    }
    final startDeck = startReviewDeck;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
      children: [
        _GreetingHeader(
          due: heroDue,
          now: now ?? DateTime.now(),
          onStartReview:
              startDeck == null ? null : () => onOpenDeck?.call(startDeck),
        ),
        const SizedBox(height: 14),
        _CountTiles(
          due: totalReviewDue,
          newCount: totalNew,
          deckCount: tree.length,
          done: reviewedToday,
        ),
        const SizedBox(height: 14),
        _QueueTrack(reviewed: reviewed, total: queueSize),
        const SizedBox(height: 14),
        _CreateDeckButton(onTap: onCreateDeck),
        const SizedBox(height: 14),
        for (final node in tree)
          _DeckNodeTile(
            node: node,
            depth: 0,
            onOpenDeck: onOpenDeck,
            onDeleteDeck: onDeleteDeck,
          ),
      ],
    );
  }
}

/// Draft E secondary outline pill button shared by empty and populated home views.
class _CreateDeckButton extends StatelessWidget {
  const _CreateDeckButton({this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      builder: (context, pressed) => Transform.scale(
        scale: pressed ? 0.98 : 1.0,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
          decoration: BoxDecoration(
            color: pressed ? AppTheme.borderSubtle : Colors.transparent,
            border: Border.all(
              color: AppTheme.outlineButtonBorder,
              width: 1.25,
            ),
            borderRadius: BorderRadius.circular(AppTheme.controlRadius),
          ),
          child: const Text(
            '新建牌组',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppTheme.ink900,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

/// Dialog for creating a deck with empty-name and duplicate-name feedback.
class _CreateDeckDialog extends StatefulWidget {
  const _CreateDeckDialog({required this.onCreate});

  final Future<String?> Function(String trimmedName) onCreate;

  @override
  State<_CreateDeckDialog> createState() => _CreateDeckDialogState();
}

class _CreateDeckDialogState extends State<_CreateDeckDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _errorText;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    super.dispose();
  }

  bool _isValidName(String text) {
    final trimmed = text.trim();
    return trimmed.isNotEmpty &&
        trimmed.split('::').any((s) => s.trim().isNotEmpty);
  }

  void _onTextChanged() {
    if (!mounted) return;
    if (_errorText != null) {
      setState(() {
        _errorText = null;
      });
    } else {
      setState(() {});
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final trimmed = _controller.text.trim();
    if (!_isValidName(trimmed)) {
      setState(() {
        _errorText = '请输入牌组名称';
      });
      return;
    }
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    final error = await widget.onCreate(trimmed);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _submitting = false;
        _errorText = error;
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final rawInsets = mq.viewInsets;
    // Guard against transient negative viewInsets during keyboard transitions
    // (observed on iOS 27 simulator triggering AnimatedPadding's assertion).
    final clampedInsets = EdgeInsets.fromLTRB(
      rawInsets.left < 0 ? 0 : rawInsets.left,
      rawInsets.top < 0 ? 0 : rawInsets.top,
      rawInsets.right < 0 ? 0 : rawInsets.right,
      rawInsets.bottom < 0 ? 0 : rawInsets.bottom,
    );
    final canSubmit = !_submitting && _isValidName(_controller.text);
    return MediaQuery(
      data: mq.copyWith(viewInsets: clampedInsets),
      child: AlertDialog(
        backgroundColor: AppTheme.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.cardRadius),
          side: const BorderSide(color: AppTheme.hairline),
        ),
        title: const Text(
          '新建牌组',
          style: TextStyle(
            color: AppTheme.ink900,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(
            hintText: '牌组名称',
            errorText: _errorText,
            errorMaxLines: 2,
          ),
          onSubmitted: (_) => _submit(),
        ),
        actions: [
          TextButton(
            onPressed:
                _submitting ? null : () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: canSubmit ? _submit : null,
            child: const Text('创建'),
          ),
        ],
      ),
    );
  }
}

/// Greeting header (Task R2 / Draft E hero card): local-time eyebrow,
/// 36px w900 due headline, date line, and primary pill CTA when due > 0.
class _GreetingHeader extends StatelessWidget {
  const _GreetingHeader({
    required this.due,
    required this.now,
    this.onStartReview,
  });

  final int due;
  final DateTime now;
  final VoidCallback? onStartReview;

  @override
  Widget build(BuildContext context) {
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return Container(
      padding: const EdgeInsets.all(AppTheme.cardPadding),
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        border: Border.all(color: AppTheme.hairline),
        boxShadow: AppTheme.raisedLg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            greetingForTime(now),
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: AppTheme.ink500,
              letterSpacing: 0.46,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '今天有 $due 张待复习',
            style: AppTheme.heroTitle,
          ),
          const SizedBox(height: 4),
          Text(
            '${now.month}月${now.day}日 ${weekdays[now.weekday - 1]}',
            style: const TextStyle(fontSize: 13, color: AppTheme.ink500),
          ),
          if (due > 0) ...[
            const SizedBox(height: 10),
            Pressable(
              onTap: onStartReview,
              builder: (context, pressed) => Transform.scale(
                scale: pressed ? 0.98 : 1.0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    gradient: AppTheme.primaryButtonGradient,
                    border: Border.all(color: AppTheme.primaryButtonBorder),
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: pressed
                        ? AppTheme.primaryPressedShadow
                        : AppTheme.primaryButtonShadow,
                  ),
                  child: const Text(
                    '开始复习',
                    style: TextStyle(
                      color: AppTheme.primaryButtonText,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 2×2 count tiles (Task R2 / Draft E): regular-weight tabular figures,
/// compact height, raised neumorphic surface matching the hero card.
class _CountTiles extends StatelessWidget {
  const _CountTiles({
    required this.due,
    required this.newCount,
    required this.deckCount,
    required this.done,
  });

  final int due;
  final int newCount;
  final int deckCount;
  final int done;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: _tile('待复习', due)),
            const SizedBox(width: 10),
            Expanded(child: _tile('新卡', newCount)),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: _tile('牌组', deckCount)),
            const SizedBox(width: 10),
            Expanded(child: _tile('已完成', done)),
          ],
        ),
      ],
    );
  }

  Widget _tile(String label, int value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(AppTheme.panelRadius),
        border: Border.all(color: AppTheme.hairline),
        boxShadow: AppTheme.raisedSm,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$value',
            style: AppTheme.tabularFigure(fontSize: 22)
                .copyWith(color: AppTheme.ink900, height: 1.1),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              height: 1.2,
              color: AppTheme.ink500,
            ),
          ),
        ],
      ),
    );
  }
}

/// Shared capsule progress bar alias for deck home and its tests.
typedef DeckProgressBar = AppProgressBar;

/// Due-queue track (Task R2): true ratio bar, both ends labelled
/// (reviewed on the left, remaining on the right). Numbers are
/// standalone Texts so tests can match them exactly.
class _QueueTrack extends StatelessWidget {
  const _QueueTrack({required this.reviewed, required this.total});

  final int reviewed;
  final int total;

  @override
  Widget build(BuildContext context) {
    final remaining = total - reviewed < 0 ? 0 : total - reviewed;
    final ratio = total <= 0 ? 0.0 : (reviewed / total).clamp(0.0, 1.0);
    return Row(
      children: [
        const Text('已复习'),
        const SizedBox(width: 4),
        Text(
          '$reviewed',
          style: AppTheme.tabularFigure(),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: DeckProgressBar(value: ratio),
        ),
        const SizedBox(width: 8),
        Text(
          '$remaining',
          style: AppTheme.tabularFigure(),
        ),
        const SizedBox(width: 4),
        const Text('剩余'),
      ],
    );
  }
}

/// Card-style load-failure notice shared by the loaders (Task 12):
/// friendly copy plus a retry button. Raw exception text never
/// reaches the screen — first-launch sqlite errors used to render
/// as `SqliteException(14)` on the home and stats tabs.
class LoadErrorCard extends StatelessWidget {
  const LoadErrorCard({super.key, required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppTheme.card,
            borderRadius: BorderRadius.circular(AppTheme.cardRadius),
            border: Border.all(color: AppTheme.hairline),
            boxShadow: AppTheme.raisedMd,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('加载失败，请重试'),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: onRetry,
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DeckNodeTile extends StatefulWidget {
  const _DeckNodeTile({
    required this.node,
    required this.depth,
    required this.onOpenDeck,
    this.onDeleteDeck,
  });

  final DeckNode node;
  final int depth;
  final ValueChanged<Deck>? onOpenDeck;
  final ValueChanged<DeckNode>? onDeleteDeck;

  @override
  State<_DeckNodeTile> createState() => _DeckNodeTileState();
}

class _DeckNodeTileState extends State<_DeckNodeTile> {
  // Parents collapse by default (Task 12): tapping a parent used
  // to open a usually-empty review session for the parent deck
  // itself; now it expands the unit list instead.
  var _expanded = false;

  Future<void> _showDeckActions(BuildContext context, DeckNode node) async {
    if (widget.onDeleteDeck == null) return;
    final subtitle = node.descendantDeckCount > 0
        ? '包含 ${node.descendantDeckCount} 个子牌组 · 共 ${node.aggregateTotal} 张卡片'
        : '共 ${node.aggregateTotal} 张卡片';
    final shouldConfirm = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: AppTheme.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.cardRadius),
        ),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                node.name,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.ink900,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.ink500,
                ),
              ),
              const SizedBox(height: 14),
              Pressable(
                onTap: () => Navigator.of(sheetContext).pop(true),
                builder: (context, pressed) => Container(
                  key: const ValueKey('deck-action-delete'),
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.surface,
                    borderRadius: BorderRadius.circular(AppTheme.panelRadius),
                    border: Border.all(color: AppTheme.hairline),
                    boxShadow:
                        pressed ? AppTheme.pressedShadow : AppTheme.raisedSm,
                  ),
                  child: const Row(
                    children: [
                      Icon(
                        Icons.delete_outline,
                        size: 20,
                        color: AppTheme.ink900,
                      ),
                      SizedBox(width: 10),
                      Text(
                        '删除牌组',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.ink900,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: () => Navigator.of(sheetContext).pop(false),
                  style: TextButton.styleFrom(
                    foregroundColor: AppTheme.ink500,
                  ),
                  child: const Text('取消'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (shouldConfirm == true && context.mounted) {
      await _confirmDeleteDeck(context, node);
    }
  }

  Future<void> _confirmDeleteDeck(BuildContext context, DeckNode node) async {
    final hasSubdecks = node.descendantDeckCount > 0;
    final message = hasSubdecks
        ? '确定删除「${node.name}」吗？该操作将连同其下的 ${node.descendantDeckCount} 个子牌组，以及共 ${node.aggregateTotal} 张卡片一并删除，且不可恢复。'
        : '确定删除「${node.name}」吗？将删除该牌组下的 ${node.aggregateTotal} 张卡片，且不可恢复。';
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: AppTheme.card,
            borderRadius: BorderRadius.circular(AppTheme.cardRadius),
            border: Border.all(color: AppTheme.hairline),
            boxShadow: AppTheme.raisedLg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '删除牌组',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.ink900,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                message,
                style: const TextStyle(
                  fontSize: 13.5,
                  height: 1.55,
                  color: AppTheme.ink700,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: AppTheme.borderSubtle),
                ),
                child: const Text(
                  '历史复习记录将保留用于学习统计；仅被本牌组使用的媒体文件将自动清理。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: AppTheme.ink500,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Pressable(
                    onTap: () => Navigator.of(dialogContext).pop(false),
                    builder: (context, pressed) => Transform.scale(
                      scale: pressed ? 0.97 : 1.0,
                      child: Container(
                        key: const ValueKey('delete-deck-cancel'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 9,
                        ),
                        decoration: ShapeDecoration(
                          color: AppTheme.surface,
                          shape: const StadiumBorder(
                            side: BorderSide(color: AppTheme.hairline),
                          ),
                          shadows: pressed
                              ? AppTheme.pressedShadow
                              : AppTheme.pillShadow,
                        ),
                        child: const Text(
                          '取消',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.ink700,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Pressable(
                    onTap: () => Navigator.of(dialogContext).pop(true),
                    builder: (context, pressed) => Transform.scale(
                      scale: pressed ? 0.97 : 1.0,
                      child: Container(
                        key: const ValueKey('delete-deck-confirm'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 9,
                        ),
                        decoration: ShapeDecoration(
                          gradient: AppTheme.primaryButtonGradient,
                          shape: const StadiumBorder(
                            side: BorderSide(
                              color: AppTheme.primaryButtonBorder,
                            ),
                          ),
                          shadows: pressed
                              ? AppTheme.primaryPressedShadow
                              : AppTheme.primaryButtonShadow,
                        ),
                        child: const Text(
                          '确认删除',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.primaryButtonText,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (confirmed == true) {
      widget.onDeleteDeck?.call(node);
    }
  }

  Widget _moreButton(BuildContext context, DeckNode node, Key buttonKey) {
    return GestureDetector(
      key: buttonKey,
      behavior: HitTestBehavior.opaque,
      onTap: () => _showDeckActions(context, node),
      child: Semantics(
        button: true,
        label: '更多操作',
        child: const Padding(
          padding: EdgeInsets.only(left: 8, top: 2, bottom: 2),
          child: Icon(
            Icons.more_horiz,
            size: 18,
            color: AppTheme.ink500,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final node = widget.node;
    final summary = node.summary;
    final hasChildren = node.children.isNotEmpty;
    final canDelete = widget.onDeleteDeck != null;
    final moreKey = summary?.deck.id != null
        ? ValueKey('deck-more-${summary!.deck.id}')
        : ValueKey('deck-more-group-${node.name}');
    return Padding(
      padding: EdgeInsets.only(left: widget.depth * 16.0, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (summary != null)
            if (hasChildren)
              _parentCard(context, node, summary, moreKey)
            else
              Pressable(
                onTap: () => widget.onOpenDeck?.call(summary.deck),
                onLongPress:
                    canDelete ? () => _showDeckActions(context, node) : null,
                builder: (context, pressed) => _deckCard(
                  pressed: pressed,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              node.name,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: AppTheme.ink900,
                              ),
                            ),
                          ),
                          if (canDelete) _moreButton(context, node, moreKey),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '待复习 ${node.aggregateDue} · 共 ${node.aggregateTotal} 张',
                        style: const TextStyle(color: AppTheme.ink500),
                      ),
                      const SizedBox(height: 4),
                      DeckProgressBar(value: node.aggregateProgress),
                    ],
                  ),
                ),
              )
          else
            GestureDetector(
              onTap: hasChildren
                  ? () => setState(() => _expanded = !_expanded)
                  : null,
              onLongPress:
                  canDelete ? () => _showDeckActions(context, node) : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (hasChildren)
                          AnimatedRotation(
                            turns: _expanded ? 0.25 : 0.0,
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOut,
                            child: const Icon(
                              Icons.chevron_right,
                              color: AppTheme.ink700,
                            ),
                          ),
                        if (hasChildren) const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            node.name,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              color: AppTheme.ink900,
                            ),
                          ),
                        ),
                        if (canDelete) _moreButton(context, node, moreKey),
                      ],
                    ),
                    if (hasChildren) ...[
                      const SizedBox(height: 4),
                      Text(
                        '待复习 ${node.aggregateDue} · 共 ${node.aggregateTotal} 张',
                        style: const TextStyle(color: AppTheme.ink500),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_expanded)
                  for (final child in node.children)
                    _DeckNodeTile(
                      node: child,
                      depth: widget.depth + 1,
                      onOpenDeck: widget.onOpenDeck,
                      onDeleteDeck: widget.onDeleteDeck,
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _deckCard({required Widget child, bool pressed = false}) {
    final inner = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: child,
    );
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(AppTheme.panelRadius),
        border: Border.all(color: AppTheme.hairline),
        boxShadow: pressed ? AppTheme.pressedShadow : AppTheme.raisedMd,
      ),
      child: widget.depth > 0
          ? ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.panelRadius),
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  border: Border(
                    left: BorderSide(color: AppTheme.ink700, width: 3),
                  ),
                ),
                child: inner,
              ),
            )
          : inner,
    );
  }

  /// A parent deck's card: tapping the card (name, counts,
  /// progress) toggles the unit list; the review entry is a
  /// separate tap target outside the toggle detector, and only
  /// appears when the parent has cards of its own.
  Widget _parentCard(
    BuildContext context,
    DeckNode node,
    DeckProgress summary,
    Key moreKey,
  ) {
    final canDelete = widget.onDeleteDeck != null;
    return _deckCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: () => setState(() => _expanded = !_expanded),
            onLongPress:
                canDelete ? () => _showDeckActions(context, node) : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    AnimatedRotation(
                      turns: _expanded ? 0.25 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                      child: const Icon(
                        Icons.chevron_right,
                        color: AppTheme.ink700,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        node.name,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.ink900,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (canDelete) _moreButton(context, node, moreKey),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '待复习 ${node.aggregateDue} · 共 ${node.aggregateTotal} 张',
                  style: const TextStyle(color: AppTheme.ink500),
                ),
                const SizedBox(height: 4),
                DeckProgressBar(value: node.aggregateProgress),
              ],
            ),
          ),
          // Review entry stays own-cards-only: an aggregated row
          // must not imply the parent's own session covers its
          // subdecks (tapping the parent still just expands).
          if (summary.total > 0) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () =>
                    widget.onOpenDeck?.call(summary.deck),
                style: TextButton.styleFrom(
                  foregroundColor: AppTheme.ink900,
                ),
                child: const Text('复习'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Loads [DeckHome] from the app store (same paths as
/// [ReviewSessionLoader]): the documents-directory collection plus
/// its `crt` meta for the Anki due anchor. Tapping a deck opens a
/// review session for exactly that deck.
///
/// When [refreshSignal] notifies (Task 11: after an import), the
/// loader reloads from the store — the tab shell keeps pages
/// alive in an IndexedStack, so without this the deck list would
/// stay stale until an app restart.
class DeckHomeLoader extends StatefulWidget {
  const DeckHomeLoader({
    super.key,
    this.settingsStore,
    this.refreshSignal,
    this.onReviewClosed,
    this.onDeckDeleted,
    this.translationSettingsStore,
    this.translationService,
  });

  final AudioSettingsStore? settingsStore;
  final Listenable? refreshSignal;
  final TranslationSettingsStore? translationSettingsStore;
  final TranslationService? translationService;

  /// Called once when a deck review route pushed from this loader
  /// pops (2026-11-03 fix). Production wires it to bump the
  /// shared store version, so this loader (via its own
  /// refreshSignal listener) and the review tab reload from the
  /// store instead of showing pre-review counts. It deliberately
  /// does NOT call [_DeckHomeLoaderState._refresh] directly: the
  /// signal listener already reloads this loader, and a direct
  /// call would load twice.
  final VoidCallback? onReviewClosed;

  /// Called once after a deck subtree is deleted from the home list so
  /// sibling tabs (review/stats) and this loader refresh from the store.
  final VoidCallback? onDeckDeleted;

  @override
  State<DeckHomeLoader> createState() => _DeckHomeLoaderState();
}

class _DeckHomeLoaderState extends State<DeckHomeLoader> {
  late Future<_DeckHomeData> _future;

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

  Future<_DeckHomeData> _load() async {
    final dir = await getApplicationDocumentsDirectory();
    final base = Directory('${dir.path}/memojourney');
    final dbPath = '${base.path}/collection.db';
    final mediaDirectory = Directory('${base.path}/media');
    // First-launch guarantee (Task 12, same as ReviewSession.open):
    // sqlite CANTOPENs (14) when the parent directory is missing.
    await base.create(recursive: true);
    await mediaDirectory.create(recursive: true);
    final db = AnkiDatabase.openFile(dbPath);
    try {
      final decks = await DeckRepository(db).getAll();
      final cards = await CardRepository(db).getAll();
      final revlogs = await RevlogRepository(db).getAll();
      final reviewedToday = Stats.from(revlogs).reviewedToday;
      // Per-deck anchors (final-review fix): each deck's day
      // number counts from ITS OWN collection creation
      // (`crt_<deckId>`, global `crt` fallback for legacy
      // stores). One global day number for all decks would
      // mis-schedule every deck but the last imported one.
      final globalCrt = await db.meta('crt');
      final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final byDeck = <int, List<Card>>{};
      for (final card in cards) {
        (byDeck[card.did] ??= []).add(card);
      }
      final summaries = <DeckProgress>[];
      for (final deck in decks) {
        final crt = (deck.id != null
                ? await db.meta('crt_${deck.id}')
                : null) ??
            globalCrt;
        final todayAnkiDay = crt == null ? 0 : _ankiDay(crt, nowSeconds);
        summaries.add(DeckProgress.summarize(
          deck,
          byDeck[deck.id] ?? const [],
          todayAnkiDay,
          nowSeconds,
        ));
      }
      return _DeckHomeData(
        dbPath: dbPath,
        mediaDirectory: mediaDirectory,
        summaries: summaries,
        reviewedToday: reviewedToday,
      );
    } finally {
      await db.close();
    }
  }

  static int _ankiDay(int crt, int nowSeconds) {
    final day = (nowSeconds - crt) ~/ 86400;
    return day < 0 ? 0 : day;
  }

  Future<void> _deleteDeckNode(_DeckHomeData data, DeckNode node) async {
    final deckIds = node.subtreeSummaries
        .map((s) => s.deck.id)
        .whereType<int>()
        .toList();
    if (deckIds.isEmpty) return;
    try {
      final db = AnkiDatabase.openFile(data.dbPath);
      try {
        await DeckRepository(db).deleteDecks(
          deckIds,
          includeSubdecks: true,
          mediaDirectory: data.mediaDirectory,
        );
      } finally {
        await db.close();
      }
      if (!mounted) return;
      if (widget.onDeckDeleted != null) {
        widget.onDeckDeleted!.call();
      } else {
        _refresh();
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('删除失败，请重试')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_DeckHomeData>(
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
        return DeckHome(
          decks: data.summaries,
          reviewedToday: data.reviewedToday,
          onDeleteDeck: (node) => _deleteDeckNode(data, node),
          onOpenDeck: (deck) async {
            if (deck.id == null) return;
            await Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => _DeckReviewOpener(
                  dbPath: data.dbPath,
                  mediaDirectory: data.mediaDirectory,
                  deckId: deck.id!,
                  settingsStore: widget.settingsStore,
                  translationSettingsStore: widget.translationSettingsStore,
                  translationService: widget.translationService,
                ),
              ),
            );
            widget.onReviewClosed?.call();
          },
          onCreateDeck: () async {
            // Name dialog → validate & insert → reload. Nothing more:
            // no note-type choice (create fills existing types only,
            // ruling R5) and no template editing.
            final created = await showDialog<bool>(
              context: context,
              builder: (_) => _CreateDeckDialog(
                onCreate: (trimmedName) async {
                  final db = AnkiDatabase.openFile(data.dbPath);
                  try {
                    await DeckRepository(db).create(trimmedName);
                    return null;
                  } on DuplicateDeckNameException catch (e) {
                    return '牌组「${e.name}」已存在，请换一个名称';
                  } on ArgumentError {
                    return '请输入牌组名称';
                  } catch (_) {
                    return '创建失败，请重试';
                  } finally {
                    await db.close();
                  }
                },
              ),
            );
            if (created != true || !mounted) return;
            setState(() {
              _future = _load();
            });
          },
        );
      },
    );
  }
}

class _DeckHomeData {
  const _DeckHomeData({
    required this.dbPath,
    required this.mediaDirectory,
    required this.summaries,
    required this.reviewedToday,
  });

  final String dbPath;
  final Directory mediaDirectory;
  final List<DeckProgress> summaries;
  final int reviewedToday;
}

/// Opens a review session for one deck and shows it, closing the
/// session on pop. Mirrors [ReviewSessionLoader]'s ownership: the
/// page owns the session it opened.
class _DeckReviewOpener extends StatefulWidget {
  const _DeckReviewOpener({
    required this.dbPath,
    required this.mediaDirectory,
    required this.deckId,
    this.settingsStore,
    this.translationSettingsStore,
    this.translationService,
  });

  final String dbPath;
  final Directory mediaDirectory;
  final int deckId;
  final AudioSettingsStore? settingsStore;
  final TranslationSettingsStore? translationSettingsStore;
  final TranslationService? translationService;

  @override
  State<_DeckReviewOpener> createState() => _DeckReviewOpenerState();
}

class _DeckReviewOpenerState extends State<_DeckReviewOpener> {
  late final Future<ReviewSession> _future;
  ReviewSession? _session;
  bool _disposed = false;

  /// Card-area visibility signal owned by this opener (Task 16):
  /// visible by default — the deck-tap page is the top route.
  /// Toggled around the audio-settings push (W2); disposed with
  /// this state (ReviewPage removes its listener first, and
  /// removeListener is safe on disposed notifiers).
  final ValueNotifier<bool> _hostVisible = ValueNotifier<bool>(true);

  @override
  void initState() {
    super.initState();
    _future = ReviewSession.open(
      dbPath: widget.dbPath,
      mediaDirectory: widget.mediaDirectory,
      deckId: widget.deckId,
      settingsStore: widget.settingsStore,
      translationService: widget.translationService,
    ).then((session) {
      // Same load-window leak guard as ReviewSessionLoader: a
      // session arriving after dispose is closed immediately.
      if (_disposed) {
        unawaited(session.close());
      } else {
        _session = session;
      }
      return session;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_session?.close());
    _hostVisible.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ReviewSession>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (snapshot.hasError) {
          return Scaffold(
            body: Center(child: Text('加载失败：${snapshot.error}')),
          );
        }
        final settingsStore = widget.settingsStore;
        return ReviewPage(
          session: snapshot.data!,
          hostVisible: _hostVisible,
          onAudioSettingsTap: settingsStore == null
              ? null
              : () {
                  // Task 16 (W2): hide the overlay host before
                  // pushing a route above it; restore on pop.
                  _hostVisible.value = false;
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => SettingsPage(
                        settingsStore: settingsStore,
                        missingCounts:
                            snapshot.data!.audioService.missingCounts,
                        translationSettingsStore:
                            widget.translationSettingsStore,
                        translationService: widget.translationService,
                      ),
                    ),
                  ).then((_) {
                    if (mounted) _hostVisible.value = true;
                  });
                },
        );
      },
    );
  }
}
