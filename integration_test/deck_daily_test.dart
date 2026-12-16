// ignore_for_file: avoid_print, deprecated_member_use

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' hide Card;
import 'package:memojourney/audio/audio_service.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/models.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/features/decks/deck_home.dart';
import 'package:memojourney/features/import/import_page.dart';
import 'package:memojourney/features/review/review_page.dart';
import 'package:memojourney/features/settings/settings_page.dart';
import 'package:memojourney/features/stats/stats.dart';
import 'package:memojourney/features/stats/stats_page.dart';
import 'package:memojourney/import/apkg_importer.dart';
import 'package:memojourney/media/media_store.dart';
import 'package:memojourney/render/card_renderer.dart';
import 'package:memojourney/scheduling/fsrs6.dart';
import 'package:memojourney/theme/app_shell.dart';
import 'package:memojourney/theme/app_theme.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

const String _deckFileDefine =
    String.fromEnvironment('DECK_FILE', defaultValue: '');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _DeckDailyTestApp());
}

class _CapturedError {
  _CapturedError(this.source, this.message);

  final String source;
  final String message;

  Map<String, dynamic> toJson() => {
        'source': source,
        'message': message,
      };
}

class _ItemResult {
  _ItemResult({
    required this.id,
    required this.name,
    required this.status,
    required this.detail,
    required this.elapsedMs,
  });

  final String id;
  final String name;
  final String status; // 'pass' | 'fail' | 'na'
  final String detail;
  final int elapsedMs;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'status': status,
        'detail': detail,
        'elapsedMs': elapsedMs,
      };

  factory _ItemResult.fromJson(Map<String, dynamic> json) => _ItemResult(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        status: json['status'] as String? ?? 'fail',
        detail: json['detail'] as String? ?? '',
        elapsedMs: (json['elapsedMs'] as num?)?.toInt() ?? 0,
      );
}

class _RecordingAudioBackend implements AudioPlayerBackend {
  final List<Uri> playedUris = <Uri>[];
  final List<Uri> playAndWaitUris = <Uri>[];
  int stopCount = 0;
  int disposeCount = 0;

  void resetLogs() {
    playedUris.clear();
    playAndWaitUris.clear();
    stopCount = 0;
  }

  @override
  Future<void> play(Uri uri) async {
    playedUris.add(uri);
  }

  @override
  Future<void> playAndWait(Uri uri) async {
    playedUris.add(uri);
    playAndWaitUris.add(uri);
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
  }
}

class _DeckDailyTestApp extends StatefulWidget {
  const _DeckDailyTestApp();

  @override
  State<_DeckDailyTestApp> createState() => _DeckDailyTestAppState();
}

class _DeckDailyTestAppState extends State<_DeckDailyTestApp>
    with WidgetsBindingObserver {
  static const List<({String id, String name})> _itemSpecs = [
    (id: 'a', name: '首页牌组列表'),
    (id: 'b', name: '正面卡片渲染'),
    (id: 'c', name: '翻面显示答案'),
    (id: 'd', name: '四档评分'),
    (id: 'e', name: '音频自动播放'),
    (id: 'f', name: '输入卡 type-in'),
    (id: 'g', name: '统计页一致'),
    (id: 'h', name: '切后台恢复'),
    (id: 'i', name: '重启保留'),
    (id: 'j', name: '删除级联清理'),
  ];

  final ValueNotifier<int> storeVersion = ValueNotifier<int>(0);
  final ValueNotifier<bool> reviewHostVisible = ValueNotifier<bool>(false);

  late final AudioSettingsStore audioSettings = AudioSettingsStore(
    initial: const AudioSettings(
      autoplayWord: false,
      autoplayExample: false,
      muted: true,
    ),
    storageFileProvider: () async {
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/memojourney/audio_settings.json');
    },
  );

  final List<AppLifecycleState> _lifecycleHistory = <AppLifecycleState>[];
  final List<_CapturedError> _capturedErrors = <_CapturedError>[];
  final Map<String, _ItemResult> _items = <String, _ItemResult>{};
  final Stopwatch _totalStopwatch = Stopwatch();

  late Directory _docsDir;
  late Directory _memoDir;
  late Directory _mediaDir;
  late String _dbPath;
  late File _logFile;
  late File _reportFile;
  late File _snapshotFile;

  String _deckFile = 'deck.apkg';
  bool _appMounted = false;
  Key _shellKey = UniqueKey();
  String _statusText = 'Initializing deck_daily_test...';

  Map<String, dynamic> _importStats = <String, dynamic>{};
  int _totalCards = 0;
  int _initialRevlogCount = 0;
  int _initialReviewedToday = 0;
  int _gradedCount = 0;
  DeckProgress? _targetDeck;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _installErrorCapture();
    unawaited(_bootstrapAndRun());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleHistory.add(state);
    _appendLog('[LIFECYCLE] $state');
  }

  void _installErrorCapture() {
    final prevFlutterError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      _capturedErrors.add(
        _CapturedError('FlutterError', details.exceptionAsString()),
      );
      _appendLog('[ERROR_CAPTURE] FlutterError: ${details.exceptionAsString()}');
      prevFlutterError?.call(details);
    };
    final prevPlatformError = WidgetsBinding.instance.platformDispatcher.onError;
    WidgetsBinding.instance.platformDispatcher.onError = (error, stack) {
      _capturedErrors.add(
        _CapturedError('PlatformDispatcher', '$error'),
      );
      _appendLog('[ERROR_CAPTURE] PlatformError: $error');
      return prevPlatformError?.call(error, stack) ?? false;
    };
  }

  void _appendLog(String msg) {
    final line = '${DateTime.now().toIso8601String()} $msg';
    print(line);
    try {
      _logFile.writeAsStringSync('$line\n', mode: FileMode.append);
    } catch (_) {
      // Ignore logging failure before _logFile initialization.
    }
  }

  Future<void> _ensureMutedAudioSettingsFile() async {
    final f = File('${_memoDir.path}/audio_settings.json');
    await f.parent.create(recursive: true);
    await f.writeAsString(
      jsonEncode({
        'autoplayWord': false,
        'autoplayExample': false,
        'muted': true,
      }),
      flush: true,
    );
    audioSettings.update(
      const AudioSettings(
        autoplayWord: false,
        autoplayExample: false,
        muted: true,
      ),
    );
    await audioSettings.flush();
  }

  Future<void> _saveReport({required bool completed, required int phase}) async {
    var passCount = 0;
    var failCount = 0;
    var naCount = 0;
    final itemsJson = <String, dynamic>{};
    final failedItems = <Map<String, dynamic>>[];

    for (final spec in _itemSpecs) {
      final item = _items[spec.id];
      if (item == null) {
        itemsJson[spec.id] = {
          'id': spec.id,
          'name': spec.name,
          'status': 'fail',
          'detail': '未执行',
          'elapsedMs': 0,
        };
        if (completed) {
          failCount++;
          failedItems.add({'id': spec.id, 'name': spec.name, 'detail': '未执行'});
        }
        continue;
      }
      itemsJson[spec.id] = item.toJson();
      switch (item.status) {
        case 'pass':
          passCount++;
        case 'na':
          naCount++;
        default:
          failCount++;
          failedItems.add({
            'id': spec.id,
            'name': spec.name,
            'detail': item.detail,
          });
      }
    }

    final payload = <String, dynamic>{
      'deckFile': _deckFile,
      'completed': completed,
      'phase': phase,
      'overall': failCount == 0 && completed ? 'PASS' : 'FAIL',
      'totalCards': _totalCards,
      'deckNames': _importStats['deckNames'] ?? const <String>[],
      'targetDeck': _targetDeck == null
          ? null
          : {
              'id': _targetDeck!.deck.id,
              'name': _targetDeck!.deck.name,
              'due': _targetDeck!.due,
              'total': _targetDeck!.total,
            },
      'import': _importStats,
      'passCount': passCount,
      'failCount': failCount,
      'naCount': naCount,
      'failedItems': failedItems,
      'items': itemsJson,
      'capturedErrors': _capturedErrors.map((e) => e.toJson()).toList(),
      'elapsedMs': _totalStopwatch.elapsedMilliseconds,
      'updatedAt': DateTime.now().toIso8601String(),
    };

    await _reportFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(payload),
      flush: true,
    );
  }

  Future<void> _finalizeReportAndPrint({required int phase}) async {
    _totalStopwatch.stop();
    await _saveReport(completed: true, phase: phase);
    final raw = jsonDecode(await _reportFile.readAsString()) as Map<String, dynamic>;
    final overall = raw['overall'] as String? ?? 'FAIL';
    final passCount = (raw['passCount'] as num?)?.toInt() ?? 0;
    final failCount = (raw['failCount'] as num?)?.toInt() ?? 0;
    final naCount = (raw['naCount'] as num?)?.toInt() ?? 0;
    final failedIds = (raw['failedItems'] as List<dynamic>? ?? const [])
        .map((e) => (e as Map)['id'])
        .toList();
    print(
      '[DECK_DAILY] $overall $_deckFile cards=$_totalCards '
      'pass=$passCount fail=$failCount na=$naCount '
      'failed=$failedIds elapsedMs=${_totalStopwatch.elapsedMilliseconds}',
    );
    await File('${_docsDir.path}/deck_daily_all_done.txt')
        .writeAsString('all_done', flush: true);
  }

  Future<void> _runItem(
    String id,
    String name,
    Future<({String status, String detail})> Function() body, {
    Duration timeout = const Duration(seconds: 45),
  }) async {
    _appendLog('[ITEM_START] $id $name');
    final sw = Stopwatch()..start();
    try {
      final res = await body().timeout(
        timeout,
        onTimeout: () => throw TimeoutException('超时 (${timeout.inSeconds}s)'),
      );
      sw.stop();
      _items[id] = _ItemResult(
        id: id,
        name: name,
        status: res.status,
        detail: res.detail,
        elapsedMs: sw.elapsedMilliseconds,
      );
      _appendLog(
        '[ITEM_${res.status.toUpperCase()}] $id (${sw.elapsedMilliseconds}ms): ${res.detail}',
      );
    } catch (e, st) {
      sw.stop();
      final detail = '$e';
      _items[id] = _ItemResult(
        id: id,
        name: name,
        status: 'fail',
        detail: detail,
        elapsedMs: sw.elapsedMilliseconds,
      );
      _appendLog('[ITEM_FAIL] $id (${sw.elapsedMilliseconds}ms): $detail\n$st');
    }
    await _saveReport(completed: false, phase: _currentPhase);
  }

  int _currentPhase = 1;

  // ---------------------------------------------------------------------------
  // Element tree traversal & UI interaction helpers
  // ---------------------------------------------------------------------------

  Future<void> _pumpFrames([int count = 3]) async {
    for (var i = 0; i < count; i++) {
      WidgetsBinding.instance.scheduleFrame();
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
  }

  Future<T> _waitFor<T>(
    T? Function() probe, {
    Duration timeout = const Duration(seconds: 15),
    Duration interval = const Duration(milliseconds: 200),
    String description = 'condition',
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final result = probe();
      if (result != null) return result;
      await Future<void>.delayed(interval);
    }
    throw StateError('Timed out waiting for $description after $timeout');
  }

  Future<void> _waitUntil(
    FutureOr<bool> Function() condition, {
    Duration timeout = const Duration(seconds: 15),
    Duration interval = const Duration(milliseconds: 200),
    String description = 'condition',
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (await condition()) return;
      await Future<void>.delayed(interval);
    }
    throw StateError('Timed out waiting for $description after $timeout');
  }

  Element? _rootElement() => WidgetsBinding.instance.rootElement;

  List<Element> _allElements([Element? start]) {
    final root = start ?? _rootElement();
    if (root == null) return const [];
    final out = <Element>[];
    void visit(Element el) {
      out.add(el);
      el.visitChildren(visit);
    }

    visit(root);
    return out;
  }

  T? _findWidget<T extends Widget>([Element? start]) {
    for (final el in _allElements(start)) {
      final w = el.widget;
      if (w is T) return w;
    }
    return null;
  }

  Element? _findElement<T extends Widget>([Element? start]) {
    for (final el in _allElements(start)) {
      if (el.widget is T) return el;
    }
    return null;
  }

  Element? _findElementByKey(Key key, [Element? start]) {
    for (final el in _allElements(start)) {
      if (el.widget.key == key) return el;
    }
    return null;
  }

  Element? _findElementByText(String text, {bool exact = true, Element? start}) {
    for (final el in _allElements(start)) {
      final w = el.widget;
      if (w is Text) {
        final data = w.data ?? w.textSpan?.toPlainText() ?? '';
        if (exact ? data == text : data.contains(text)) {
          return el;
        }
      }
    }
    return null;
  }

  List<String> _collectTexts([Element? start]) {
    final texts = <String>[];
    for (final el in _allElements(start)) {
      final w = el.widget;
      if (w is Text) {
        final data = w.data ?? w.textSpan?.toPlainText() ?? '';
        if (data.isNotEmpty) texts.add(data);
      }
    }
    return texts;
  }

  bool _invokeTapOnElement(Element target) {
    for (final el in _allElements(target)) {
      final w = el.widget;
      if (w is GestureDetector && w.onTap != null) {
        w.onTap!();
        return true;
      }
      if (w is InkWell && w.onTap != null) {
        w.onTap!();
        return true;
      }
      if (w is ButtonStyleButton && w.onPressed != null) {
        w.onPressed!();
        return true;
      }
      if (w is IconButton && w.onPressed != null) {
        w.onPressed!();
        return true;
      }
      if (w is ListTile && w.onTap != null) {
        w.onTap!();
        return true;
      }
    }
    Element? cur = target;
    while (cur != null) {
      final w = cur.widget;
      if (w is GestureDetector && w.onTap != null) {
        w.onTap!();
        return true;
      }
      if (w is InkWell && w.onTap != null) {
        w.onTap!();
        return true;
      }
      if (w is ButtonStyleButton && w.onPressed != null) {
        w.onPressed!();
        return true;
      }
      if (w is IconButton && w.onPressed != null) {
        w.onPressed!();
        return true;
      }
      if (w is ListTile && w.onTap != null) {
        w.onTap!();
        return true;
      }
      Element? parent;
      cur.visitAncestorElements((p) {
        parent = p;
        return false;
      });
      cur = parent;
    }
    return false;
  }

  bool _invokeAncestorTapExcludingSelf(Element target) {
    Element? cur;
    target.visitAncestorElements((p) {
      cur = p;
      return false;
    });
    while (cur != null) {
      final w = cur!.widget;
      if (w is GestureDetector && w.onTap != null) {
        w.onTap!();
        return true;
      }
      if (w is InkWell && w.onTap != null) {
        w.onTap!();
        return true;
      }
      if (w is ButtonStyleButton && w.onPressed != null) {
        w.onPressed!();
        return true;
      }
      if (w is ListTile && w.onTap != null) {
        w.onTap!();
        return true;
      }
      Element? parent;
      cur!.visitAncestorElements((p) {
        parent = p;
        return false;
      });
      cur = parent;
    }
    return false;
  }

  Future<void> _tapByKey(Key key, {Element? scope}) async {
    final el = await _waitFor(
      () => _findElementByKey(key, scope),
      description: 'key $key',
    );
    if (!_invokeTapOnElement(el)) {
      throw StateError('Found element for $key but no tap handler found');
    }
    await _pumpFrames(3);
  }

  Element _activeTabRoot(int index) {
    final shellEl = _findElement<AppShell>();
    if (shellEl == null) {
      throw StateError('AppShell not found in tree');
    }
    final el = switch (index) {
      0 => _findElement<DeckHomeLoader>(shellEl),
      1 => _findElement<ReviewSessionLoader>(shellEl),
      2 => _findElement<StatsPageLoader>(shellEl),
      3 => _findElement<ImportPage>(shellEl),
      4 => _findElement<SettingsPage>(shellEl),
      _ => throw StateError('Tab index $index out of range'),
    };
    if (el == null) {
      throw StateError('Tab $index widget not found inside AppShell');
    }
    return el;
  }

  Future<void> _selectTab(int index) async {
    final navBar = await _waitFor(
      () => _findWidget<NavigationBar>(),
      description: 'NavigationBar',
    );
    navBar.onDestinationSelected?.call(index);
    await _pumpFrames(4);
  }

  Future<DeckHome> _waitForDeckHome({
    bool? expectEmpty,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    return _waitFor<DeckHome>(
      () {
        final shellEl = _findElement<AppShell>();
        if (shellEl == null) return null;
        final tab0 = _findElement<DeckHomeLoader>(shellEl);
        if (tab0 == null) return null;
        final dh = _findWidget<DeckHome>(tab0);
        if (dh == null) return null;
        if (expectEmpty != null) {
          final texts = _collectTexts(tab0);
          final isEmptyShown = texts.contains('暂无牌组，请先导入');
          if (expectEmpty && !isEmptyShown) return null;
          if (!expectEmpty && isEmptyShown) return null;
        }
        return dh;
      },
      timeout: timeout,
      description: 'DeckHome (expectEmpty=$expectEmpty)',
    );
  }

  Future<ReviewPage?> _findTopReviewPageIfAny() async {
    ReviewPage? found;
    for (final el in _allElements()) {
      final w = el.widget;
      if (w is ReviewPage && w.showAppBar) {
        found = w;
      }
    }
    return found;
  }

  Future<ReviewPage> _waitForTopReviewPage({
    Duration timeout = const Duration(seconds: 20),
  }) async {
    return _waitFor<ReviewPage>(
      () {
        ReviewPage? found;
        for (final el in _allElements()) {
          final w = el.widget;
          if (w is ReviewPage && w.showAppBar) {
            found = w;
          }
        }
        return found;
      },
      timeout: timeout,
      description: 'top-route ReviewPage',
    );
  }

  Element _topReviewPageElement() {
    Element? found;
    for (final el in _allElements()) {
      final w = el.widget;
      if (w is ReviewPage && w.showAppBar) {
        found = el;
      }
    }
    if (found == null) {
      throw StateError('Top-route ReviewPage element not found');
    }
    return found;
  }

  Future<void> _popTopReviewPageIfOpen() async {
    final popped = <ReviewPage>{};
    for (var i = 0; i < 12; i++) {
      final top = await _findTopReviewPageIfAny();
      if (top == null) return;
      final el = _topReviewPageElement();
      final route = ModalRoute.of(el);
      if (!popped.contains(top) &&
          (route == null || route.isCurrent) &&
          Navigator.of(el).canPop()) {
        popped.add(top);
        Navigator.of(el).pop();
      }
      await _pumpFrames(3);
    }
  }

  Future<void> _dismissStrayRoutesToHome() async {
    final cancelDelete = _findElementByKey(const ValueKey('delete-deck-cancel'));
    if (cancelDelete != null) {
      _invokeTapOnElement(cancelDelete);
      await _pumpFrames(3);
    }
    final cancelText = _findElementByText('取消');
    if (cancelText != null && _findElementByKey(const ValueKey('deck-action-delete')) != null) {
      _invokeTapOnElement(cancelText);
      await _pumpFrames(3);
    }
    await _popTopReviewPageIfOpen();
  }

  Future<Element> _scrollTab0UntilFound(
    Element? Function() probe, {
    String description = 'element in DeckHome',
  }) async {
    final direct = probe();
    if (direct != null) return direct;

    final tab0 = _activeTabRoot(0);
    final scrollableEl = _findElement<Scrollable>(tab0);
    if (scrollableEl is StatefulElement && scrollableEl.state is ScrollableState) {
      final pos = (scrollableEl.state as ScrollableState).position;
      if (pos.hasPixels && pos.maxScrollExtent > 0) {
        pos.jumpTo(0);
        await _pumpFrames(2);
        var found = probe();
        if (found != null) return found;

        final maxExt = pos.maxScrollExtent;
        for (double offset = 0; offset <= maxExt + 350; offset += 350) {
          pos.jumpTo(offset.clamp(0.0, maxExt));
          await _pumpFrames(2);
          found = probe();
          if (found != null) return found;
        }
      }
    }

    return _waitFor(
      probe,
      timeout: const Duration(seconds: 10),
      description: description,
    );
  }

  List<DeckNode>? _findNodePathByDeckId(List<DeckNode> nodes, int deckId) {
    for (final node in nodes) {
      if (node.summary?.deck.id == deckId) {
        return [node];
      }
      final sub = _findNodePathByDeckId(node.children, deckId);
      if (sub != null) {
        return [node, ...sub];
      }
    }
    return null;
  }

  Key _moreKeyForNode(DeckNode node) {
    final id = node.summary?.deck.id;
    return id != null
        ? ValueKey('deck-more-$id')
        : ValueKey('deck-more-group-${node.name}');
  }

  Element? _enclosingColumnForNode(Element moreEl) {
    Element? cur;
    moreEl.visitAncestorElements((p) {
      if (p.widget is Column) {
        cur = p;
      }
      if (p.widget.runtimeType.toString() == '_DeckNodeTile') {
        return false;
      }
      return true;
    });
    return cur;
  }

  Element? _enclosingDeckNodeTile(Element el) {
    Element? found;
    el.visitAncestorElements((p) {
      if (p.widget.runtimeType.toString() == '_DeckNodeTile') {
        found = p;
        return false;
      }
      return true;
    });
    return found;
  }

  Future<void> _openDeckViaHomeUI(DeckProgress target) async {
    await _selectTab(0);
    final dh = await _waitForDeckHome(expectEmpty: false);
    final visible = dh.decks
        .where((d) => !(d.deck.name == 'Default' && d.total == 0))
        .toList();
    final tree = buildDeckTree(visible);
    final deckId = target.deck.id;
    if (deckId == null) {
      throw StateError('Target deck has null id: ${target.deck.name}');
    }
    final path = _findNodePathByDeckId(tree, deckId);
    if (path == null || path.isEmpty) {
      throw StateError(
        'Deck ${target.deck.name} (id=$deckId) not found in DeckHome tree',
      );
    }

    Element? currentScope;
    for (var i = 0; i < path.length; i++) {
      final node = path[i];
      final key = _moreKeyForNode(node);
      final scope = currentScope ?? _activeTabRoot(0);
      final moreEl = await _scrollTab0UntilFound(
        () => _findElementByKey(key, scope),
        description: 'deck node ${node.name} ($key)',
      );
      final tileEl = _enclosingDeckNodeTile(moreEl);

      final isLast = i == path.length - 1;
      if (!isLast || node.children.isEmpty) {
        // Ancestor (expand) or leaf (open review): invoke parent GestureDetector onTap.
        if (!_invokeAncestorTapExcludingSelf(moreEl)) {
          throw StateError('No tap handler found on deck tile ${node.name}');
        }
        await _pumpFrames(4);
        currentScope = tileEl;
      } else {
        // Parent node with own cards AND children: tap its explicit '复习' TextButton.
        final searchScope = tileEl ?? _enclosingColumnForNode(moreEl) ?? _activeTabRoot(0);
        final reviewBtn = await _scrollTab0UntilFound(
          () {
            for (final el in _allElements(searchScope)) {
              if (el.widget is TextButton) {
                if (_collectTexts(el).contains('复习')) return el;
              }
            }
            return null;
          },
          description: 'parent deck 复习 button for ${node.name}',
        );
        if (!_invokeTapOnElement(reviewBtn)) {
          throw StateError('Could not tap 复习 button for ${node.name}');
        }
        await _pumpFrames(4);
      }
    }
  }

  Future<WebViewController> _waitActiveWebViewController(
    Element reviewEl,
    ReviewSession session,
  ) async {
    return _waitFor<WebViewController>(
      () {
        final widgets = <WebViewWidget>[];
        for (final el in _allElements(reviewEl)) {
          final w = el.widget;
          if (w is WebViewWidget) widgets.add(w);
        }
        if (widgets.length != 1) return null;
        final curId = session.current?.card.id;
        final cardEl = _findElementByKey(ValueKey<int?>(curId), reviewEl);
        final w = _findWidget<WebViewWidget>(cardEl ?? reviewEl);
        if (w == null) return null;
        return WebViewController.fromPlatform(w.platform.params.controller);
      },
      timeout: const Duration(seconds: 15),
      description:
          'active WebViewController for card ${session.current?.card.id}',
    );
  }

  Future<Map<String, dynamic>> _waitWebViewNonBlank(
    WebViewController controller, {
    String? requiredSelector,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final deadline = DateTime.now().add(timeout);
    Map<String, dynamic>? lastSnapshot;
    while (DateTime.now().isBefore(deadline)) {
      try {
        final raw = await controller.runJavaScriptReturningResult('''
(function(){
  var ready = document.readyState || '';
  var body = document.body;
  var bodyText = body ? (body.innerText || '').trim() : '';
  var htmlLen = body ? (body.innerHTML || '').trim().length : 0;
  var imgs = Array.prototype.slice.call(document.querySelectorAll('img'));
  var imgStats = imgs.map(function(i){
    return {src: i.getAttribute('src') || '', complete: !!i.complete, w: i.naturalWidth || 0};
  });
  var soundBtns = document.querySelectorAll('[data-sound]').length;
  var typeInputs = document.querySelectorAll('input.memo-type').length;
  var mediaEls = document.querySelectorAll('svg, canvas, audio, video').length;
  var selCount = ${requiredSelector == null ? '0' : 'document.querySelectorAll(${jsonEncode(requiredSelector)}).length'};
  return JSON.stringify({
    ready: ready,
    textLen: bodyText.length,
    textSample: bodyText.slice(0, 120),
    htmlLen: htmlLen,
    imgCount: imgs.length,
    imgs: imgStats,
    soundBtns: soundBtns,
    typeInputs: typeInputs,
    mediaEls: mediaEls,
    selCount: selCount
  });
})()
''');
        var jsonStr = raw.toString();
        if (jsonStr.startsWith('"') && jsonStr.endsWith('"')) {
          jsonStr = jsonDecode(jsonStr) as String;
        }
        final decoded = jsonDecode(jsonStr);
        if (decoded is Map<String, dynamic>) {
          lastSnapshot = decoded;
          final ready = decoded['ready'] == 'complete' ||
              decoded['ready'] == 'interactive';
          final textLen = (decoded['textLen'] as num?)?.toInt() ?? 0;
          final imgCount = (decoded['imgCount'] as num?)?.toInt() ?? 0;
          final soundBtns = (decoded['soundBtns'] as num?)?.toInt() ?? 0;
          final typeInputs = (decoded['typeInputs'] as num?)?.toInt() ?? 0;
          final mediaEls = (decoded['mediaEls'] as num?)?.toInt() ?? 0;
          final selCount = (decoded['selCount'] as num?)?.toInt() ?? 0;
          final hasContent = textLen > 0 ||
              imgCount > 0 ||
              soundBtns > 0 ||
              typeInputs > 0 ||
              mediaEls > 0;
          if (ready &&
              hasContent &&
              (requiredSelector == null || selCount > 0)) {
            return decoded;
          }
        }
      } catch (_) {
        // Ignore transient JS errors while WebView navigates/loads.
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    throw StateError(
      'WebView blank or not ready (requiredSelector=$requiredSelector): last=$lastSnapshot',
    );
  }

  Future<(int statusCode, List<int> bytes)> _httpGet(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final req = await client.getUrl(uri);
      final res = await req.close();
      final bytes =
          await res.fold<List<int>>([], (prev, chunk) => prev..addAll(chunk));
      return (res.statusCode, bytes);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _triggerBackgroundAndForeground() async {
    final hostManaged =
        await File('${_docsDir.path}/deck_daily_host_managed.txt').exists();
    if (!hostManaged) {
      WidgetsBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      WidgetsBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      return;
    }

    final req = File('${_docsDir.path}/deck_daily_lifecycle_req.txt');
    final ack = File('${_docsDir.path}/deck_daily_lifecycle_ack.txt');
    if (await ack.exists()) await ack.delete();
    await req.writeAsString('bg_fg', flush: true);
    final deadline = DateTime.now().add(const Duration(seconds: 25));
    while (DateTime.now().isBefore(deadline)) {
      if (await ack.exists()) {
        await ack.delete();
        _appendLog('[LIFECYCLE] host ack received');
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    throw StateError('Timed out waiting for deck_daily_lifecycle_ack.txt');
  }

  // ---------------------------------------------------------------------------
  // Deck & card probing helpers
  // ---------------------------------------------------------------------------

  Future<DeckProgress?> _selectTargetDeck(List<DeckProgress> visible) async {
    if (visible.isEmpty) return null;
    final db = AnkiDatabase.openFile(_dbPath);
    try {
      final cards = await CardRepository(db).getAll();
      final notes = {
        for (final n in await NoteRepository(db).getAll())
          if (n.id != null) n.id!: n,
      };
      final noteTypes = {
        for (final nt in await NoteTypeRepository(db).getAll())
          if (nt.id != null) nt.id!: nt,
      };
      final globalCrt = await db.meta('crt');
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final byDeck = <int, List<Card>>{};
      for (final c in cards) {
        (byDeck[c.did] ??= []).add(c);
      }

      final candidates = <({DeckProgress dp, int renderableDue, int depth})>[];
      for (final dp in visible) {
        final did = dp.deck.id;
        if (did == null) continue;
        final crt = (await db.meta('crt_$did')) ?? globalCrt;
        final todayAnkiDay =
            crt == null ? 0 : ((nowSec - crt) ~/ 86400).clamp(0, 1 << 30);
        var renderableDue = 0;
        for (final c in (byDeck[did] ?? const <Card>[])) {
          if (!isCardDue(c, todayAnkiDay, nowSec)) continue;
          final note = notes[c.nid];
          if (note == null) continue;
          if (noteTypes[note.mid * 1000 + c.ord] != null) {
            renderableDue++;
          }
        }
        final depth = dp.deck.name.split('::').length;
        candidates.add((dp: dp, renderableDue: renderableDue, depth: depth));
      }

      final ge4 = candidates.where((c) => c.renderableDue >= 4).toList();
      if (ge4.isNotEmpty) {
        ge4.sort((a, b) {
          final depthCmp = a.depth.compareTo(b.depth);
          if (depthCmp != 0) return depthCmp;
          return b.renderableDue.compareTo(a.renderableDue);
        });
        return ge4.first.dp;
      }

      final gt0 = candidates.where((c) => c.renderableDue > 0).toList();
      if (gt0.isNotEmpty) {
        gt0.sort((a, b) => b.renderableDue.compareTo(a.renderableDue));
        return gt0.first.dp;
      }

      candidates.sort((a, b) => b.dp.total.compareTo(a.dp.total));
      return candidates.first.dp;
    } finally {
      await db.close();
    }
  }

  // ---------------------------------------------------------------------------
  // Orchestrator
  // ---------------------------------------------------------------------------

  Future<void> _bootstrapAndRun() async {
    _totalStopwatch.start();
    _docsDir = await getApplicationDocumentsDirectory();
    _memoDir = Directory('${_docsDir.path}/memojourney');
    _mediaDir = Directory('${_memoDir.path}/media');
    _dbPath = '${_memoDir.path}/collection.db';
    _logFile = File('${_docsDir.path}/deck_daily.log');
    _reportFile = File('${_docsDir.path}/deck_daily_report.json');
    _snapshotFile = File('${_docsDir.path}/deck_daily_snapshot.json');

    if (_deckFileDefine.isNotEmpty) {
      _deckFile = _deckFileDefine;
    } else {
      final targetFile = File('${_docsDir.path}/deck_daily_target.txt');
      if (await targetFile.exists()) {
        final raw = (await targetFile.readAsString()).trim();
        if (raw.isNotEmpty) _deckFile = raw;
      }
    }

    final phaseFile = File('${_docsDir.path}/deck_daily_phase.txt');
    var phase = 1;
    if (await phaseFile.exists()) {
      final raw = (await phaseFile.readAsString()).trim();
      phase = int.tryParse(raw) ?? 1;
    }
    _currentPhase = phase;
    _appendLog('[BOOT] deck=$_deckFile phase=$phase');

    if (phase == 1) {
      await _runPhase1();
    } else {
      await _runPhase2();
    }
  }

  Future<void> _mountAppShell() async {
    if (mounted) {
      setState(() {
        _shellKey = UniqueKey();
        _appMounted = true;
      });
    }
    await _waitFor(
      () => _findWidget<AppShell>(),
      timeout: const Duration(seconds: 25),
      description: 'AppShell mount',
    );
    await _pumpFrames(4);
  }

  Future<void> _runPhase1() async {
    if (await _memoDir.exists()) {
      await _memoDir.delete(recursive: true);
    }
    await _mediaDir.create(recursive: true);
    await _ensureMutedAudioSettingsFile();
    await audioSettings.load();

    final packagePath = '${_docsDir.path}/import_fixtures/$_deckFile';
    if (!await File(packagePath).exists()) {
      final msg = '测试包不存在: $packagePath';
      _appendLog('[IMPORT_FAIL] $msg');
      for (final spec in _itemSpecs) {
        _items[spec.id] = _ItemResult(
          id: spec.id,
          name: spec.name,
          status: 'fail',
          detail: msg,
          elapsedMs: 0,
        );
      }
      await _finalizeReportAndPrint(phase: 1);
      return;
    }

    if (mounted) {
      setState(() => _statusText = 'Importing $_deckFile...');
    }

    final importSw = Stopwatch()..start();
    try {
      final db = AnkiDatabase.openFile(_dbPath);
      late ImportReport report;
      late List<Deck> decks;
      late List<Card> allCards;
      late List<Revlog> allRevlogs;
      try {
        report = await ApkgImporter(db: db, mediaDirectory: _mediaDir)
            .import(packagePath)
            .timeout(const Duration(minutes: 10));
        decks = await DeckRepository(db).getAll();
        allCards = await CardRepository(db).getAll();
        allRevlogs = await RevlogRepository(db).getAll();
      } finally {
        await db.close();
      }
      importSw.stop();
      _totalCards = allCards.length;
      _initialRevlogCount = allRevlogs.length;
      _initialReviewedToday = Stats.from(allRevlogs).reviewedToday;
      _importStats = {
        'elapsedMs': importSw.elapsedMilliseconds,
        'subdeckCount': report.subdeckCount,
        'importedNotes': report.importedNotes,
        'importedCards': report.importedCards,
        'updatedNotes': report.updatedNotes,
        'skipped': report.skipped,
        'mediaAudio': report.mediaAudio,
        'mediaImages': report.mediaImages,
        'missingMedia': report.missingMedia,
        'failed': report.failed,
        'deckNames': decks.map((d) => d.name).toList(),
      };
      _appendLog(
        '[IMPORT_OK] $_deckFile cards=$_totalCards notes=${report.importedNotes} '
        'audio=${report.mediaAudio} img=${report.mediaImages} '
        'missing=${report.missingMedia} elapsedMs=${importSw.elapsedMilliseconds}',
      );
    } catch (e, st) {
      importSw.stop();
      _importStats = {
        'elapsedMs': importSw.elapsedMilliseconds,
        'error': '$e',
      };
      _appendLog('[IMPORT_FAIL] $_deckFile error=$e\n$st');
      for (final spec in _itemSpecs) {
        _items[spec.id] = _ItemResult(
          id: spec.id,
          name: spec.name,
          status: 'fail',
          detail: '导入失败: $e',
          elapsedMs: 0,
        );
      }
      await _finalizeReportAndPrint(phase: 1);
      return;
    }

    await _mountAppShell();

    // Item a: Home deck list & card count > 0
    await _runItem('a', '首页牌组列表', timeout: const Duration(seconds: 30), () async {
      await _selectTab(0);
      final dh = await _waitForDeckHome(expectEmpty: false);
      final tab0 = _activeTabRoot(0);
      final texts = _collectTexts(tab0);
      if (texts.contains('加载失败，请重试')) {
        throw StateError('DeckHome 显示 LoadErrorCard');
      }
      if (texts.contains('暂无牌组，请先导入')) {
        throw StateError('首页显示空提示 "暂无牌组，请先导入"');
      }
      final visible = dh.decks
          .where((d) => !(d.deck.name == 'Default' && d.total == 0))
          .toList();
      if (visible.isEmpty) {
        throw StateError('可见牌组为空');
      }
      final visibleTotal = visible.fold<int>(0, (s, d) => s + d.total);
      if (visibleTotal <= 0) {
        throw StateError('可见牌组总卡数为 0');
      }
      final tree = buildDeckTree(visible);
      final hasRootName = tree.any((n) => texts.contains(n.name));
      if (!hasRootName) {
        throw StateError('首页文本未包含任何根牌组名: roots=${tree.map((e) => e.name).toList()}');
      }
      final hasCountCopy = texts.any((t) => t.contains('共 ') && t.contains('张'));
      if (!hasCountCopy) {
        throw StateError('首页缺少牌组卡片数文案');
      }
      _targetDeck = await _selectTargetDeck(visible);
      return (
        status: 'pass',
        detail: '可见牌组 ${visible.length} 个（总卡数 $visibleTotal），'
            '选定复习目标=${_targetDeck?.deck.name} (due=${_targetDeck?.due}, total=${_targetDeck?.total})',
      );
    });

    // Ensure _targetDeck is populated even if item a failed before setting it
    if (_targetDeck == null) {
      try {
        await _selectTab(0);
        final dh = await _waitForDeckHome(expectEmpty: false);
        final visible = dh.decks
            .where((d) => !(d.deck.name == 'Default' && d.total == 0))
            .toList();
        _targetDeck = await _selectTargetDeck(visible);
      } catch (_) {}
    }

    // Item b: Enter deck -> front card renders non-blank in WebView
    await _runItem('b', '正面卡片渲染', timeout: const Duration(seconds: 35), () async {
      final target = _targetDeck;
      if (target == null) {
        throw StateError('无可用目标牌组');
      }
      await _openDeckViaHomeUI(target);
      final rp = await _waitForTopReviewPage(timeout: const Duration(seconds: 20));
      final session = rp.session;
      if (session.isComplete || session.current == null) {
        throw StateError(
          '进入牌组「${target.deck.name}」后无可复习卡片 (entries=${session.entries.length})',
        );
      }
      final reviewEl = _topReviewPageElement();
      final controller = await _waitActiveWebViewController(reviewEl, session);
      final snap = await _waitWebViewNonBlank(controller);
      return (
        status: 'pass',
        detail: '进入「${target.deck.name}」渲染正面内容: '
            'textLen=${snap['textLen']}, imgs=${snap['imgCount']}, '
            'sounds=${snap['soundBtns']}, inputs=${snap['typeInputs']}, '
            'sample=${snap['textSample']}',
      );
    });

    // Item c: Flip card -> answer renders & 4 rating buttons present
    await _runItem('c', '翻面显示答案', timeout: const Duration(seconds: 25), () async {
      var rp = await _findTopReviewPageIfAny();
      if (rp == null) {
        final target = _targetDeck;
        if (target == null) throw StateError('无可用目标牌组');
        await _openDeckViaHomeUI(target);
        rp = await _waitForTopReviewPage();
      }
      final session = rp.session;
      if (session.isComplete || session.current == null) {
        throw StateError('复习会话已结束，无法翻面');
      }
      final reviewEl = _topReviewPageElement();
      final controller = await _waitActiveWebViewController(reviewEl, session);
      if (!session.revealed) {
        await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
        await _waitUntil(() => session.revealed, description: 'session.revealed');
      }
      final snap = await _waitWebViewNonBlank(controller);
      for (final kn in ['rate-again', 'rate-hard', 'rate-good', 'rate-easy']) {
        if (_findElementByKey(ValueKey(kn), reviewEl) == null) {
          throw StateError('翻面后缺少评分按钮 $kn');
        }
      }
      return (
        status: 'pass',
        detail: '翻面显示答案成功 (textLen=${snap['textLen']}, imgs=${snap['imgCount']}, '
            'sounds=${snap['soundBtns']})，4 档评分按钮齐全',
      );
    });

    // Item d: Grade 4 consecutive cards with Again / Hard / Good / Easy
    await _runItem('d', '四档评分', timeout: const Duration(seconds: 60), () async {
      var rp = await _findTopReviewPageIfAny();
      if (rp == null) {
        final target = _targetDeck;
        if (target == null) throw StateError('无可用目标牌组');
        await _openDeckViaHomeUI(target);
        rp = await _waitForTopReviewPage();
      }
      final session = rp.session;
      if (session.isComplete || session.current == null) {
        throw StateError('复习会话已结束，无法评分');
      }
      final reviewEl = _topReviewPageElement();
      var controller = await _waitActiveWebViewController(reviewEl, session);
      final initialErrors = _capturedErrors.length;
      final totalEntries = session.entries.length;
      final ratings = [
        (rating: Rating.again, key: 'rate-again', label: '重来'),
        (rating: Rating.hard, key: 'rate-hard', label: '困难'),
        (rating: Rating.good, key: 'rate-good', label: '良好'),
        (rating: Rating.easy, key: 'rate-easy', label: '简单'),
      ];

      final gradedLabels = <String>[];
      for (final r in ratings) {
        if (session.isComplete || session.current == null) {
          break;
        }
        if (!session.revealed) {
          await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
          await _waitUntil(() => session.revealed, description: 'reveal before ${r.label}');
          await _waitWebViewNonBlank(controller);
        }
        final prevCardId = session.current?.card.id;
        final prevCount = session.reviewedCount;
        await _tapByKey(ValueKey(r.key), scope: reviewEl);
        await _waitUntil(
          () => session.reviewedCount == prevCount + 1 && !session.isGrading,
          description: 'grade ${r.rating.name}',
        );
        await _pumpFrames(4);
        _gradedCount++;
        gradedLabels.add(r.label);

        if (!session.isComplete) {
          final nextCardId = session.current?.card.id;
          if (nextCardId == prevCardId) {
            throw StateError('评分 ${r.label} 后未切换到下一张卡 (cardId=$prevCardId)');
          }
          controller = await _waitActiveWebViewController(reviewEl, session);
          await _waitWebViewNonBlank(controller);
        }
      }

      await _popTopReviewPageIfOpen();
      await _waitForDeckHome(expectEmpty: false);

      if (_capturedErrors.length > initialErrors) {
        final newErrs =
            _capturedErrors.sublist(initialErrors).map((e) => e.message).join(' | ');
        throw StateError('评分过程中捕获异常: $newErrs');
      }

      if (totalEntries >= 4 && gradedLabels.length < 4) {
        throw StateError('期望完成 4 档评分，实际仅完成 ${gradedLabels.length} 张');
      }
      if (gradedLabels.isEmpty) {
        throw StateError('未完成任何评分');
      }

      return (
        status: 'pass',
        detail: totalEntries >= 4
            ? '连续 4 张卡完成四档评分 (${gradedLabels.join("/")})，每档后均顺利切卡且无报错'
            : '牌组共 $totalEntries 张待复习卡，全部完成评分 (${gradedLabels.join("/")}) 且无报错',
      );
    });

    await _dismissStrayRoutesToHome();

    // Item e: Audio autoplay programmatic assertion (no real audio output)
    await _runItem('e', '音频自动播放', timeout: const Duration(seconds: 45), () async {
      return _verifyAudioAutoplay();
    });

    await _dismissStrayRoutesToHome();

    // Item f: Type-in card check
    await _runItem('f', '输入卡 type-in', timeout: const Duration(seconds: 45), () async {
      return _verifyTypeInCard();
    });

    await _dismissStrayRoutesToHome();

    // Item g: Stats page matches review count
    await _runItem('g', '统计页一致', timeout: const Duration(seconds: 30), () async {
      await _selectTab(2);
      final tab2 = _activeTabRoot(2);
      final expectedTotalReviews = _initialRevlogCount + _gradedCount;
      final expectedReviewedToday = _initialReviewedToday + _gradedCount;
      await _waitUntil(() {
        final sp = _findWidget<StatsPage>(tab2);
        return sp != null && sp.stats.totalReviews == expectedTotalReviews;
      }, description: 'StatsPage totalReviews == $expectedTotalReviews');
      final sp = _findWidget<StatsPage>(tab2)!;
      final texts = _collectTexts(tab2);
      if (texts.contains('加载失败，请重试')) {
        throw StateError('统计页显示 LoadErrorCard');
      }
      if (sp.stats.reviewedToday != expectedReviewedToday) {
        throw StateError(
          '今日复习次数不一致: UI=${sp.stats.reviewedToday} vs expected=$expectedReviewedToday',
        );
      }
      if (!texts.contains('累计复习 $expectedTotalReviews 次')) {
        throw StateError('统计页缺少文案 "累计复习 $expectedTotalReviews 次"');
      }
      return (
        status: 'pass',
        detail: '累计复习=${sp.stats.totalReviews} 次（初始 $_initialRevlogCount + 本次 $_gradedCount），'
            '今日=${sp.stats.reviewedToday} 次，总卡片=${sp.totalCards}',
      );
    });

    // Item h: Background -> Foreground recovery preserves ReviewPage state
    await _runItem('h', '切后台恢复', timeout: const Duration(seconds: 45), () async {
      final target = _targetDeck;
      if (target == null) {
        throw StateError('无可用目标牌组');
      }
      await _openDeckViaHomeUI(target);
      final rp = await _waitForTopReviewPage(timeout: const Duration(seconds: 20));
      final session = rp.session;
      final reviewEl = _topReviewPageElement();
      final wasComplete = session.isComplete;
      final cardIdBefore = session.current?.card.id;
      final revealedBefore = session.revealed;

      if (!wasComplete) {
        final ctrlBefore = await _waitActiveWebViewController(reviewEl, session);
        await _waitWebViewNonBlank(ctrlBefore);
      }

      _lifecycleHistory.clear();
      await _triggerBackgroundAndForeground();
      await _waitUntil(
        () =>
            _lifecycleHistory.contains(AppLifecycleState.resumed) &&
            (_lifecycleHistory.contains(AppLifecycleState.paused) ||
                _lifecycleHistory.contains(AppLifecycleState.hidden)),
        timeout: const Duration(seconds: 12),
        description: 'paused/hidden -> resumed lifecycle',
      );
      await Future<void>.delayed(const Duration(milliseconds: 1500));

      final rpAfter = await _findTopReviewPageIfAny();
      if (rpAfter == null) {
        throw StateError('切回前台后 ReviewPage 丢失');
      }
      final reviewElAfter = _topReviewPageElement();
      if (rpAfter.session.current?.card.id != cardIdBefore ||
          rpAfter.session.revealed != revealedBefore) {
        throw StateError(
          '切回前台后状态丢失: card=$cardIdBefore->${rpAfter.session.current?.card.id}, '
          'revealed=$revealedBefore->${rpAfter.session.revealed}',
        );
      }

      String extra = '';
      if (!wasComplete) {
        if (!rpAfter.session.isServerRunning || rpAfter.session.mediaBaseUri == null) {
          throw StateError('切回前台后本地媒体服务未运行');
        }
        final (healthStatus, _) = await _httpGet(
          rpAfter.session.mediaBaseUri!.resolve(LocalMediaServer.healthPath),
        );
        if (healthStatus != HttpStatus.ok) {
          throw StateError('媒体服务探活返回 $healthStatus');
        }
        final ctrlAfter =
            await _waitActiveWebViewController(reviewElAfter, rpAfter.session);
        final snap = await _waitWebViewNonBlank(ctrlAfter);
        extra = 'WebView 非空白(textLen=${snap['textLen']}, imgs=${snap['imgCount']})，媒体服务 HTTP 200';
      } else {
        final texts = _collectTexts(reviewElAfter);
        if (!texts.contains('复习完成')) {
          throw StateError('复习完成页切回前台后状态丢失: $texts');
        }
        extra = '复习完成页状态保留';
      }

      await _popTopReviewPageIfOpen();
      await _waitForDeckHome(expectEmpty: false);
      return (
        status: 'pass',
        detail: '生命周期=${_lifecycleHistory.map((e) => e.name).join("->")}，$extra',
      );
    });

    await _dismissStrayRoutesToHome();

    // Prepare Phase 2 snapshot for step i (restart persistence)
    final db = AnkiDatabase.openFile(_dbPath);
    late int expectedCards;
    late int expectedRevlogs;
    late int expectedReviewedToday;
    late List<String> expectedDeckNames;
    try {
      expectedCards = (await CardRepository(db).getAll()).length;
      final revlogs = await RevlogRepository(db).getAll();
      expectedRevlogs = revlogs.length;
      expectedReviewedToday = Stats.from(revlogs).reviewedToday;
      expectedDeckNames = (await DeckRepository(db).getAll())
          .map((d) => d.name)
          .toList();
    } finally {
      await db.close();
    }

    final snapshot = <String, dynamic>{
      'deckFile': _deckFile,
      'totalCards': _totalCards,
      'importStats': _importStats,
      'targetDeck': _targetDeck == null
          ? null
          : {
              'id': _targetDeck!.deck.id,
              'name': _targetDeck!.deck.name,
              'due': _targetDeck!.due,
              'total': _targetDeck!.total,
            },
      'expectedCards': expectedCards,
      'expectedRevlogs': expectedRevlogs,
      'expectedReviewedToday': expectedReviewedToday,
      'expectedDeckNames': expectedDeckNames,
      'phase1Items': _items.map((k, v) => MapEntry(k, v.toJson())),
      'capturedErrors': _capturedErrors.map((e) => e.toJson()).toList(),
      'elapsedMsBeforeRestart': _totalStopwatch.elapsedMilliseconds,
    };
    await _snapshotFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(snapshot),
      flush: true,
    );
    await _saveReport(completed: false, phase: 1);

    final hostManaged =
        await File('${_docsDir.path}/deck_daily_host_managed.txt').exists();
    if (hostManaged) {
      await File('${_docsDir.path}/deck_daily_phase1_done.txt')
          .writeAsString('phase1_done', flush: true);
      _appendLog('[PHASE1] Done, waiting for host cold restart...');
      return;
    }

    // Standalone fallback when run directly without host wrapper script:
    await _runPhase2Items(snapshot, remountShell: true);
  }

  Future<void> _runPhase2() async {
    final snapshot =
        jsonDecode(await _snapshotFile.readAsString()) as Map<String, dynamic>;
    _deckFile = snapshot['deckFile'] as String? ?? _deckFile;
    _totalCards = (snapshot['totalCards'] as num?)?.toInt() ?? 0;
    _importStats =
        (snapshot['importStats'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    final td = snapshot['targetDeck'] as Map<String, dynamic>?;
    if (td != null) {
      _targetDeck = DeckProgress(
        deck: Deck(id: (td['id'] as num?)?.toInt(), name: td['name'] as String? ?? ''),
        total: (td['total'] as num?)?.toInt() ?? 0,
        due: (td['due'] as num?)?.toInt() ?? 0,
      );
    }
    final p1Items = (snapshot['phase1Items'] as Map<String, dynamic>?) ?? {};
    for (final e in p1Items.entries) {
      _items[e.key] = _ItemResult.fromJson(e.value as Map<String, dynamic>);
    }

    await _ensureMutedAudioSettingsFile();
    await audioSettings.load();
    await _mountAppShell();

    await _runPhase2Items(snapshot, remountShell: false);
  }

  Future<void> _runPhase2Items(
    Map<String, dynamic> snapshot, {
    required bool remountShell,
  }) async {
    final expectedCards = (snapshot['expectedCards'] as num?)?.toInt() ?? 0;
    final expectedRevlogs = (snapshot['expectedRevlogs'] as num?)?.toInt() ?? 0;
    final expectedReviewedToday =
        (snapshot['expectedReviewedToday'] as num?)?.toInt() ?? 0;

    if (remountShell) {
      await _mountAppShell();
    }

    // Item i: Persistence after cold restart / DB reopen
    await _runItem('i', '重启保留', timeout: const Duration(seconds: 35), () async {
      await _selectTab(0);
      final dh = await _waitForDeckHome(expectEmpty: false);
      final visible = dh.decks
          .where((d) => !(d.deck.name == 'Default' && d.total == 0))
          .toList();
      if (visible.isEmpty) {
        throw StateError('重启后首页牌组消失');
      }
      final uiTotalCards = visible.fold<int>(0, (s, d) => s + d.total);
      if (uiTotalCards != expectedCards) {
        throw StateError(
          '重启后首页卡数不一致: UI=$uiTotalCards vs expected=$expectedCards',
        );
      }

      final db = AnkiDatabase.openFile(_dbPath);
      late int dbCards;
      late int dbRevlogs;
      try {
        dbCards = (await CardRepository(db).getAll()).length;
        dbRevlogs = (await RevlogRepository(db).getAll()).length;
      } finally {
        await db.close();
      }
      if (dbCards != expectedCards || dbRevlogs != expectedRevlogs) {
        throw StateError(
          '重启后数据库不一致: cards=$dbCards/$expectedCards, revlogs=$dbRevlogs/$expectedRevlogs',
        );
      }

      await _selectTab(2);
      final tab2 = _activeTabRoot(2);
      await _waitUntil(() {
        final sp = _findWidget<StatsPage>(tab2);
        return sp != null && sp.stats.totalReviews == expectedRevlogs;
      }, description: 'StatsPage totalReviews after restart');
      final sp = _findWidget<StatsPage>(tab2)!;
      if (sp.stats.reviewedToday != expectedReviewedToday) {
        throw StateError(
          '重启后今日复习数不一致: ${sp.stats.reviewedToday} vs $expectedReviewedToday',
        );
      }
      await _selectTab(0);
      return (
        status: 'pass',
        detail: '重启后牌组(${visible.length}个, $dbCards张卡)与复习记录($dbRevlogs条, 今日$expectedReviewedToday次)完整保留',
      );
    });

    // Item j: Delete deck(s) -> home no longer displays & cascade cleanup verified
    await _runItem('j', '删除级联清理', timeout: const Duration(seconds: 120), () async {
      await _selectTab(0);
      var dh = await _waitForDeckHome(expectEmpty: false);
      var deletedNodes = 0;

      for (var guard = 0; guard < 200; guard++) {
        final visible = dh.decks
            .where((d) => !(d.deck.name == 'Default' && d.total == 0))
            .toList();
        if (visible.isEmpty) break;
        final tree = buildDeckTree(visible);
        if (tree.isEmpty) break;
        final rootNode = tree.first;
        final prevVisibleCount = visible.length;
        final moreKey = _moreKeyForNode(rootNode);
        final tab0 = _activeTabRoot(0);
        await _scrollTab0UntilFound(
          () => _findElementByKey(moreKey, tab0),
          description: 'delete target $moreKey',
        );
        await _tapByKey(moreKey, scope: tab0);
        await _waitUntil(
          () => _findElementByKey(const ValueKey('deck-action-delete')) != null,
          description: 'deck-action-delete sheet',
        );
        await _tapByKey(const ValueKey('deck-action-delete'));
        await _waitUntil(
          () => _findElementByKey(const ValueKey('delete-deck-confirm')) != null,
          description: 'delete-deck-confirm dialog',
        );
        await _tapByKey(const ValueKey('delete-deck-confirm'));
        deletedNodes++;

        await _waitUntil(() {
          if (_findElementByKey(const ValueKey('delete-deck-confirm')) != null) {
            return false;
          }
          final curDh = _findWidget<DeckHome>(_activeTabRoot(0));
          if (curDh == null) return false;
          final curVisible = curDh.decks
              .where((d) => !(d.deck.name == 'Default' && d.total == 0))
              .toList();
          return curVisible.length < prevVisibleCount;
        },
            timeout: const Duration(seconds: 90),
            description: 'DeckHome refresh after deleting ${rootNode.name}');
        dh = _findWidget<DeckHome>(_activeTabRoot(0))!;
      }

      await _waitForDeckHome(expectEmpty: true, timeout: const Duration(seconds: 20));
      final texts = _collectTexts(_activeTabRoot(0));
      if (!texts.contains('暂无牌组，请先导入')) {
        throw StateError('删除全部牌组后首页未显示空提示: $texts');
      }

      final db = AnkiDatabase.openFile(_dbPath);
      late int remCards;
      late int remNotes;
      late List<Deck> remDecks;
      try {
        remCards = (await CardRepository(db).getAll()).length;
        remNotes = (await NoteRepository(db).getAll()).length;
        remDecks = await DeckRepository(db).getAll();
      } finally {
        await db.close();
      }

      final nonDefaultDecks =
          remDecks.where((d) => d.name != 'Default').toList();
      if (remCards != 0 || remNotes != 0 || nonDefaultDecks.isNotEmpty) {
        throw StateError(
          '级联清理不彻底: remCards=$remCards, remNotes=$remNotes, '
          'remDecks=${remDecks.map((d) => d.name).toList()}',
        );
      }

      return (
        status: 'pass',
        detail: '通过 UI 删除 $deletedNodes 个根牌组节点后首页恢复空状态，"暂无牌组，请先导入"；'
            '数据库 cards=0, notes=0, 剩余decks=${remDecks.map((d) => d.name).toList()}',
      );
    });

    await _finalizeReportAndPrint(phase: 2);
  }

  // ---------------------------------------------------------------------------
  // Item e & f helpers (isolated temporary DB so real collection is untouched)
  // ---------------------------------------------------------------------------

  Future<({String status, String detail})> _verifyAudioAutoplay() async {
    final db = AnkiDatabase.openFile(_dbPath);
    late List<Deck> decks;
    late List<Card> allCards;
    late Map<int, Note> notes;
    late Map<int, NoteType> noteTypes;
    final deckMediaMaps = <int, Map<String, String>?>{};
    try {
      decks = await DeckRepository(db).getAll();
      allCards = await CardRepository(db).getAll();
      notes = {
        for (final n in await NoteRepository(db).getAll())
          if (n.id != null) n.id!: n,
      };
      noteTypes = {
        for (final nt in await NoteTypeRepository(db).getAll())
          if (nt.id != null) nt.id!: nt,
      };
      for (final d in decks) {
        if (d.id != null) {
          deckMediaMaps[d.id!] =
              await DeckMediaRepository(db).mediaMapForDeck(d.id!);
        }
      }
    } finally {
      await db.close();
    }

    final soundTagRegex = RegExp(r'\[sound:([^\]]+)\]');
    final deckById = {
      for (final d in decks)
        if (d.id != null) d.id!: d,
    };

    var hasAnySoundTag = false;
    Card? bestCard;
    Note? bestNote;
    NoteType? bestNt;
    Deck? bestDeck;
    var bestScore = -1;
    var scannedWithSound = 0;

    for (final card in allCards) {
      final note = notes[card.nid];
      if (note == null) continue;
      final nt = noteTypes[note.mid * 1000 + card.ord];
      if (nt == null) continue;
      final mightHaveSound = soundTagRegex.hasMatch(note.flds) ||
          soundTagRegex.hasMatch(nt.qfmt) ||
          soundTagRegex.hasMatch(nt.afmt);
      if (!mightHaveSound) continue;

      hasAnySoundTag = true;
      if (scannedWithSound >= 200 && bestScore > 0) continue;
      scannedWithSound++;

      final deck = deckById[card.did];
      if (deck == null) continue;
      final store = MediaStore(
        directory: _mediaDir,
        mediaMap: deckMediaMaps[card.did],
      );
      final renderer = CardRenderer(
        card,
        note: note,
        noteType: nt,
        mediaStore: store,
      );
      final qHtml = renderer.load(showAnswer: false);
      final aHtml = renderer.load(showAnswer: true);
      final qSounds = _extractPlayableSounds(qHtml, store);
      final qSet = qSounds.toSet();
      final aSounds =
          _extractPlayableSounds(aHtml, store).where((s) => !qSet.contains(s)).toList();

      var score = 0;
      if (qSounds.isNotEmpty && aSounds.isNotEmpty) {
        score = 3;
      } else if (qSounds.isNotEmpty) {
        score = 2;
      } else if (aSounds.isNotEmpty) {
        score = 1;
      }
      if (score > bestScore) {
        bestScore = score;
        bestCard = card;
        bestNote = note;
        bestNt = nt;
        bestDeck = deck;
        if (score == 3) break;
      }
    }

    if (!hasAnySoundTag) {
      return (status: 'na', detail: '该牌组无音频 ([sound:])');
    }
    if (bestScore <= 0 || bestCard == null || bestNote == null || bestNt == null || bestDeck == null) {
      return (
        status: 'fail',
        detail: '卡片存在 [sound:] 标签，但对应音频文件在媒体目录中均不可解析/缺失',
      );
    }

    final tmpDir = await _docsDir.createTemp('deck_daily_audio_spy_');
    ReviewSession? spySession;
    try {
      final tmpDbPath = '${tmpDir.path}/collection.db';
      await File(_dbPath).copy(tmpDbPath);
      final tmpDb = AnkiDatabase.openFile(tmpDbPath);
      final spyBackend = _RecordingAudioBackend();
      final spySettings = AudioSettingsStore()
        ..update(const AudioSettings(
          autoplayWord: true,
          autoplayExample: true,
          muted: false,
        ));
      final mediaStore = MediaStore(
        directory: _mediaDir,
        mediaMap: deckMediaMaps[bestDeck.id!],
      );
      final spyAudio = AudioService(
        store: mediaStore,
        settingsStore: spySettings,
        player: spyBackend,
      );
      spySession = ReviewSession(
        db: tmpDb,
        deck: bestDeck,
        entries: [ReviewEntry(card: bestCard, note: bestNote, noteType: bestNt)],
        mediaStore: mediaStore,
        audioService: spyAudio,
      );
      await spySession.start();

      final navCtx = _findElement<AppShell>()!;
      unawaited(
        Navigator.of(navCtx).push(
          MaterialPageRoute<void>(
            builder: (_) => ReviewPage(session: spySession!),
          ),
        ),
      );
      await _pumpFrames(4);
      await _waitForTopReviewPage();
      final reviewEl = _topReviewPageElement();
      final controller = await _waitActiveWebViewController(reviewEl, spySession);
      await _waitWebViewNonBlank(controller);

      final qSounds = spySession.questionSounds();
      var qPlayed = 0;
      if (qSounds.isNotEmpty) {
        await _waitUntil(
          () => spyBackend.playedUris.isNotEmpty,
          timeout: const Duration(seconds: 6),
          description: 'question audio autoplay',
        );
        for (final uri in spyBackend.playedUris) {
          final f = File.fromUri(uri);
          if (!f.existsSync() || f.lengthSync() == 0) {
            throw StateError('自动播放音频文件缺失或为空: $uri');
          }
        }
        qPlayed = spyBackend.playedUris.length;
      }

      spyBackend.resetLogs();
      await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
      await _waitUntil(() => spySession!.revealed, description: 'audio spy reveal');
      await _waitWebViewNonBlank(controller);

      final aSounds = spySession.answerSounds();
      var aPlayed = 0;
      if (aSounds.isNotEmpty) {
        await _waitUntil(
          () => spyBackend.playedUris.isNotEmpty,
          timeout: const Duration(seconds: 6),
          description: 'answer audio autoplay',
        );
        for (final uri in spyBackend.playedUris) {
          final f = File.fromUri(uri);
          if (!f.existsSync() || f.lengthSync() == 0) {
            throw StateError('答案面自动播放音频文件缺失或为空: $uri');
          }
        }
        aPlayed = spyBackend.playedUris.length;
      }

      await _popTopReviewPageIfOpen();

      if (qPlayed + aPlayed == 0) {
        throw StateError('音频解析后自动播放调用次数为 0 (qSounds=$qSounds, aSounds=$aSounds)');
      }

      return (
        status: 'pass',
        detail: '音频自动播放触发成功（RecordingAudioBackend 无实际出声）: '
            '正面=${qSounds.length}个/触发$qPlayed次, 答案=${aSounds.length}个/触发$aPlayed次',
      );
    } finally {
      await _popTopReviewPageIfOpen();
      await spySession?.close();
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    }
  }

  static final _soundBtnPattern =
      RegExp(r'''<[a-zA-Z][^>]*\bdata-sound=(?:"([^"]+)"|'([^']+)')[^>]*>''');

  static List<String> _extractPlayableSounds(String html, MediaStore store) {
    final names = <String>[];
    for (final m in _soundBtnPattern.allMatches(html)) {
      if (m.group(0)!.contains('data-missing')) continue;
      final raw = m.group(1) ?? m.group(2);
      if (raw == null || raw.isEmpty) continue;
      final unescaped = raw
          .replaceAll('&quot;', '"')
          .replaceAll('&#39;', "'")
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&amp;', '&');
      if (unescaped.isNotEmpty && store.exists(unescaped)) {
        names.add(unescaped);
      }
    }
    return names;
  }

  Future<({String status, String detail})> _verifyTypeInCard() async {
    final db = AnkiDatabase.openFile(_dbPath);
    late List<Deck> decks;
    late List<Card> allCards;
    late Map<int, Note> notes;
    late Map<int, NoteType> noteTypes;
    Map<String, String>? mediaMap;
    try {
      decks = await DeckRepository(db).getAll();
      allCards = await CardRepository(db).getAll();
      notes = {
        for (final n in await NoteRepository(db).getAll())
          if (n.id != null) n.id!: n,
      };
      noteTypes = {
        for (final nt in await NoteTypeRepository(db).getAll())
          if (nt.id != null) nt.id!: nt,
      };

      final typePattern = RegExp(r'\{\{type:([^}]+)\}\}');
      final deckById = {
        for (final d in decks)
          if (d.id != null) d.id!: d,
      };

      Card? typeCard;
      Note? typeNote;
      NoteType? typeNt;
      Deck? typeDeck;
      for (final c in allCards) {
        final note = notes[c.nid];
        if (note == null) continue;
        final nt = noteTypes[note.mid * 1000 + c.ord];
        if (nt == null) continue;
        if (typePattern.hasMatch(nt.qfmt)) {
          typeCard = c;
          typeNote = note;
          typeNt = nt;
          typeDeck = deckById[c.did];
          break;
        }
      }

      if (typeCard == null || typeNote == null || typeNt == null || typeDeck == null) {
        return (status: 'na', detail: '该牌组无 {{type:}} 输入卡');
      }
      mediaMap = await DeckMediaRepository(db).mediaMapForDeck(typeDeck.id!);

      final tmpDir = await _docsDir.createTemp('deck_daily_type_spy_');
      ReviewSession? typeSession;
      try {
        final tmpDbPath = '${tmpDir.path}/collection.db';
        await File(_dbPath).copy(tmpDbPath);
        final tmpDb = AnkiDatabase.openFile(tmpDbPath);
        final mediaStore = MediaStore(directory: _mediaDir, mediaMap: mediaMap);
        final silentBackend = _RecordingAudioBackend();
        final silentSettings = AudioSettingsStore()
          ..update(const AudioSettings(
            autoplayWord: false,
            autoplayExample: false,
            muted: true,
          ));
        typeSession = ReviewSession(
          db: tmpDb,
          deck: typeDeck,
          entries: [ReviewEntry(card: typeCard, note: typeNote, noteType: typeNt)],
          mediaStore: mediaStore,
          audioService: AudioService(
            store: mediaStore,
            settingsStore: silentSettings,
            player: silentBackend,
          ),
        );
        await typeSession.start();

        final navCtx = _findElement<AppShell>()!;
        unawaited(
          Navigator.of(navCtx).push(
            MaterialPageRoute<void>(
              builder: (_) => ReviewPage(session: typeSession!),
            ),
          ),
        );
        await _pumpFrames(4);
        await _waitForTopReviewPage();
        final reviewEl = _topReviewPageElement();
        final controller =
            await _waitActiveWebViewController(reviewEl, typeSession);

        await _waitWebViewNonBlank(
          controller,
          requiredSelector: 'input.memo-type',
        );
        await controller.runJavaScript('''
(function(){
  var inp = document.querySelector('input.memo-type');
  inp.value = 'memo_test_input';
  inp.dispatchEvent(new Event('input', {bubbles:true}));
  inp.dispatchEvent(new KeyboardEvent('keydown', {key:'Enter', bubbles:true}));
})()
''');
        await _waitUntil(
          () => typeSession!.revealed && typeSession.typedAnswer == 'memo_test_input',
          description: 'type-in submitAnswer reveal',
        );
        final ansSnap = await _waitWebViewNonBlank(
          controller,
          requiredSelector:
              typePattern.hasMatch(typeNt.afmt) ? '.memo-type-answer' : null,
        );
        await _popTopReviewPageIfOpen();

        return (
          status: 'pass',
          detail: '检测到 {{type:}} 模板(${typeNt.name})，成功在 input.memo-type 输入并 Enter 提交翻面'
              ' (textLen=${ansSnap['textLen']})',
        );
      } finally {
        await _popTopReviewPageIfOpen();
        await typeSession?.close();
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      }
    } finally {
      await db.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_appMounted) {
      return MaterialApp(
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(_statusText, textAlign: TextAlign.center),
            ),
          ),
        ),
      );
    }

    return MaterialApp(
      key: _shellKey,
      title: '忆途 MemoJourney',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: AppTheme.ink800),
        scaffoldBackgroundColor: AppTheme.canvas,
        useMaterial3: true,
      ),
      home: AppShell(
        reviewHostVisible: reviewHostVisible,
        tabs: <Widget>[
          DeckHomeLoader(
            settingsStore: audioSettings,
            refreshSignal: storeVersion,
            onReviewClosed: () {
              storeVersion.value++;
            },
            onDeckDeleted: () {
              storeVersion.value++;
            },
          ),
          ReviewSessionLoader(
            settingsStore: audioSettings,
            showAppBar: false,
            refreshSignal: storeVersion,
            hostVisible: reviewHostVisible,
          ),
          StatsPageLoader(refreshSignal: storeVersion),
          ImportPage(
            pickFile: () async => null,
            onImported: () {
              storeVersion.value++;
            },
          ),
          SettingsPage(
            settingsStore: audioSettings,
            showAppBar: false,
          ),
        ],
      ),
    );
  }
}
