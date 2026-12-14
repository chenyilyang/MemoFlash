// ignore_for_file: avoid_print, deprecated_member_use

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' hide Card;
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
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
import 'package:memojourney/theme/app_progress_bar.dart';
import 'package:memojourney/theme/app_shell.dart';
import 'package:memojourney/theme/app_theme.dart';
import 'package:memojourney/translation/translation_backend.dart';
import 'package:memojourney/translation/translation_cache.dart';
import 'package:memojourney/translation/translation_service.dart';
import 'package:memojourney/translation/translation_settings.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

const int _miniDeckId = 1700000000001;
const int _essentialDeckId = 1434549471428;
const String _essentialDeckName =
    '4000 Essential English Words (all books) [en-en] M4R4M';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _DailyUseTestApp());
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

class _TestCaseResult {
  _TestCaseResult({
    required this.id,
    required this.scenario,
    required this.passed,
    required this.notes,
    this.elapsedMs = 0,
  });

  final String id;
  final String scenario;
  final bool passed;
  final String notes;
  final int elapsedMs;

  Map<String, dynamic> toJson() => {
        'id': id,
        'scenario': scenario,
        'passed': passed,
        'notes': notes,
        'elapsedMs': elapsedMs,
      };

  factory _TestCaseResult.fromJson(Map<String, dynamic> json) => _TestCaseResult(
        id: json['id'] as String? ?? '',
        scenario: json['scenario'] as String? ?? '',
        passed: json['passed'] as bool? ?? false,
        notes: json['notes'] as String? ?? '',
        elapsedMs: (json['elapsedMs'] as num?)?.toInt() ?? 0,
      );
}

class _BugReport {
  _BugReport({
    required this.id,
    required this.title,
    required this.severity,
    required this.steps,
    required this.expected,
    required this.actual,
  });

  final String id;
  final String title;
  final String severity;
  final String steps;
  final String expected;
  final String actual;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'severity': severity,
        'steps': steps,
        'expected': expected,
        'actual': actual,
      };

  factory _BugReport.fromJson(Map<String, dynamic> json) => _BugReport(
        id: json['id'] as String? ?? '',
        title: json['title'] as String? ?? '',
        severity: json['severity'] as String? ?? '',
        steps: json['steps'] as String? ?? '',
        expected: json['expected'] as String? ?? '',
        actual: json['actual'] as String? ?? '',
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

class _DailyUseTestApp extends StatefulWidget {
  const _DailyUseTestApp();

  @override
  State<_DailyUseTestApp> createState() => _DailyUseTestAppState();
}

class _DailyUseTestAppState extends State<_DailyUseTestApp>
    with WidgetsBindingObserver {
  late final AudioSettingsStore audioSettings = AudioSettingsStore(
    storageFileProvider: () async {
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/memojourney/audio_settings.json');
    },
  );

  late final TranslationSettingsStore translationSettings =
      TranslationSettingsStore(
    storageFileProvider: () async {
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/memojourney/translation_settings.json');
    },
  );

  late final TranslationService translationService = TranslationService(
    settingsStore: translationSettings,
    translatorBackend: MlKitTranslationBackend(),
    languageIdBackend: MlKitLanguageIdBackend(),
    cacheOpener: () async {
      final dir = await getApplicationDocumentsDirectory();
      return SqliteTranslationCache.open(
        '${dir.path}/memojourney/translation_cache.db',
      );
    },
  );

  final ValueNotifier<int> storeVersion = ValueNotifier<int>(0);
  final ValueNotifier<bool> reviewHostVisible = ValueNotifier<bool>(false);

  String? _nextPickPath;
  final List<AppLifecycleState> _lifecycleHistory = <AppLifecycleState>[];
  final List<_CapturedError> _capturedErrors = <_CapturedError>[];
  final List<_TestCaseResult> _results = <_TestCaseResult>[];
  final List<_BugReport> _bugs = <_BugReport>[];
  final List<String> _screenshots = <String>[];

  late Directory _docsDir;
  late Directory _fixturesDir;
  late Directory _memoDir;
  late Directory _mediaDir;
  late String _dbPath;
  late File _logFile;
  late File _reportFile;
  late File _snapshotFile;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _installErrorCapture();
    unawaited(audioSettings.load());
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

  Future<String?> _pickNextApkg() async => _nextPickPath;

  void _appendLog(String msg) {
    final line = '${DateTime.now().toIso8601String()} $msg';
    print(line);
    try {
      _logFile.writeAsStringSync('$line\n', mode: FileMode.append);
    } catch (_) {
      // Ignore logging failure before _logFile initialization.
    }
  }

  Future<void> _saveReport({required bool completed, required int phase}) async {
    final payload = <String, dynamic>{
      'completed': completed,
      'phase': phase,
      'updatedAt': DateTime.now().toIso8601String(),
      'results': _results.map((r) => r.toJson()).toList(),
      'bugs': _bugs.map((b) => b.toJson()).toList(),
      'screenshots': _screenshots,
      'capturedErrors': _capturedErrors.map((e) => e.toJson()).toList(),
    };
    await _reportFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(payload),
    );
  }

  Future<void> _recordCase(
    String id,
    String scenario,
    Future<String> Function() body,
  ) async {
    _appendLog('[CASE_START] $id $scenario');
    final sw = Stopwatch()..start();
    try {
      final notes = await body();
      sw.stop();
      _results.add(
        _TestCaseResult(
          id: id,
          scenario: scenario,
          passed: true,
          notes: notes,
          elapsedMs: sw.elapsedMilliseconds,
        ),
      );
      _appendLog('[CASE_PASS] $id (${sw.elapsedMilliseconds}ms): $notes');
    } catch (e, st) {
      sw.stop();
      final msg = '$e';
      _results.add(
        _TestCaseResult(
          id: id,
          scenario: scenario,
          passed: false,
          notes: msg,
          elapsedMs: sw.elapsedMilliseconds,
        ),
      );
      _appendLog('[CASE_FAIL] $id (${sw.elapsedMilliseconds}ms): $msg\n$st');
    }
  }

  void _addBug({
    required String id,
    required String title,
    required String severity,
    required String steps,
    required String expected,
    required String actual,
  }) {
    _bugs.add(
      _BugReport(
        id: id,
        title: title,
        severity: severity,
        steps: steps,
        expected: expected,
        actual: actual,
      ),
    );
    _appendLog('[BUG] $id [$severity] $title -> $actual');
  }

  // ---------------------------------------------------------------------------
  // Host handshake helpers (screenshots & background/foreground lifecycle)
  // ---------------------------------------------------------------------------

  Future<void> _takeScreenshot(String name) async {
    await _pumpFrames(4);
    final req = File('${_docsDir.path}/screenshot_req.txt');
    final ack = File('${_docsDir.path}/screenshot_ack.txt');
    if (await ack.exists()) await ack.delete();
    await req.writeAsString(name);
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (DateTime.now().isBefore(deadline)) {
      if (await ack.exists()) {
        await ack.delete();
        final path = '/tmp/daily-use-$name.png';
        _screenshots.add(path);
        _appendLog('[SCREENSHOT] captured $path');
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    _appendLog('[SCREENSHOT] TIMEOUT waiting ack for $name');
  }

  Future<void> _triggerBackgroundAndForeground() async {
    final req = File('${_docsDir.path}/lifecycle_req.txt');
    final ack = File('${_docsDir.path}/lifecycle_ack.txt');
    if (await ack.exists()) await ack.delete();
    await req.writeAsString('bg_fg');
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (DateTime.now().isBefore(deadline)) {
      if (await ack.exists()) {
        await ack.delete();
        _appendLog('[LIFECYCLE] host ack received');
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    throw StateError('Timed out waiting for host lifecycle_ack.txt');
  }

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
    // 1. Check target and its descendants first (e.g. a Key on Container
    //    wrapping or wrapped by GestureDetector).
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
    // 2. Walk up ancestors.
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

  Future<void> _tapByText(
    String text, {
    bool exact = true,
    Element? scope,
  }) async {
    final el = await _waitFor(
      () => _findElementByText(text, exact: exact, start: scope),
      description: 'text "$text"',
    );
    if (!_invokeTapOnElement(el)) {
      throw StateError('Found element for "$text" but no tap handler found');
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
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final tab0 = _activeTabRoot(0);
    return _waitFor<DeckHome>(
      () {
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

  Future<ReviewPage> _waitForTopReviewPage({
    Duration timeout = const Duration(seconds: 20),
  }) async {
    return _waitFor<ReviewPage>(
      () {
        final pages = <ReviewPage>[];
        for (final el in _allElements()) {
          final w = el.widget;
          if (w is ReviewPage && w.showAppBar) {
            pages.add(w);
          }
        }
        return pages.isEmpty ? null : pages.last;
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

  Future<void> _popTopReviewPage() async {
    final el = _topReviewPageElement();
    Navigator.of(el).pop();
    await _pumpFrames(5);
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

  Future<Map<String, dynamic>> _waitWebViewReady(
    WebViewController controller, {
    bool requireText = true,
    bool requireImagesLoaded = false,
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
  var bodyText = document.body ? (document.body.innerText || '').trim() : '';
  var imgs = Array.prototype.slice.call(document.querySelectorAll('img'));
  var imgStats = imgs.map(function(i){
    return {src: i.getAttribute('src') || '', complete: !!i.complete, w: i.naturalWidth || 0};
  });
  var selCount = ${requiredSelector == null ? '0' : 'document.querySelectorAll(${jsonEncode(requiredSelector)}).length'};
  var soundBtns = document.querySelectorAll('[data-sound]').length;
  var trBtns = document.querySelectorAll('.memo-translate-btn').length;
  return JSON.stringify({
    ready: ready,
    textLen: bodyText.length,
    textSample: bodyText.slice(0, 120),
    imgs: imgStats,
    selCount: selCount,
    soundBtns: soundBtns,
    trBtns: trBtns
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
          final selCount = (decoded['selCount'] as num?)?.toInt() ?? 0;
          final imgs = (decoded['imgs'] as List<dynamic>? ?? const []);
          final imgsOk = !requireImagesLoaded ||
              imgs.every((item) {
                if (item is! Map) return false;
                return item['complete'] == true &&
                    ((item['w'] as num?)?.toInt() ?? 0) > 0;
              });
          if (ready &&
              (!requireText || textLen > 0) &&
              (requiredSelector == null || selCount > 0) &&
              imgsOk) {
            return decoded;
          }
        }
      } catch (_) {
        // Ignore transient JS errors during navigation.
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    throw StateError(
      'WebView not ready (requireText=$requireText, '
      'requireImagesLoaded=$requireImagesLoaded, '
      'requiredSelector=$requiredSelector): last=$lastSnapshot',
    );
  }

  bool _readToggleValue(ValueKey<String> key, Element scope) {
    final el = _findElementByKey(key, scope);
    if (el == null) {
      throw StateError('Toggle $key not found');
    }
    bool? toggled;
    Element? cur = el;
    while (cur != null) {
      final w = cur.widget;
      if (w is Semantics && w.properties.toggled != null) {
        toggled = w.properties.toggled;
        break;
      }
      Element? parent;
      cur.visitAncestorElements((p) {
        parent = p;
        return false;
      });
      cur = parent;
    }
    if (toggled == null) {
      throw StateError('Semantics.toggled not found for $key');
    }
    return toggled;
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

  Future<Map<String, int>> _dbCounts() async {
    final db = AnkiDatabase.openFile(_dbPath);
    try {
      final decks = await DeckRepository(db).getAll();
      final notes = await NoteRepository(db).getAll();
      final cards = await CardRepository(db).getAll();
      final revlogs = await RevlogRepository(db).getAll();
      return {
        'decks': decks.length,
        'notes': notes.length,
        'cards': cards.length,
        'revlogs': revlogs.length,
      };
    } finally {
      await db.close();
    }
  }

  Future<({int reviewDue, int newCount, int totalCards, Stats stats})>
      _computeExpectedStats() async {
    final db = AnkiDatabase.openFile(_dbPath);
    try {
      final revlogs = await RevlogRepository(db).getAll();
      final decks = await DeckRepository(db).getAll();
      final cards = await CardRepository(db).getAll();
      final globalCrt = await db.meta('crt');
      final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final byDeck = <int, List<Card>>{};
      for (final card in cards) {
        (byDeck[card.did] ??= []).add(card);
      }
      var reviewDue = 0;
      var newCount = 0;
      var totalCards = 0;
      for (final deck in decks) {
        final crt = (deck.id != null
                ? await db.meta('crt_${deck.id}')
                : null) ??
            globalCrt;
        final day = crt == null ? 0 : ((nowSeconds - crt) ~/ 86400).clamp(0, 1 << 30);
        final summary = DeckProgress.summarize(
          deck,
          byDeck[deck.id] ?? const [],
          day,
          nowSeconds,
        );
        reviewDue += summary.reviewDue;
        newCount += summary.newCount;
        totalCards += summary.total;
      }
      return (
        reviewDue: reviewDue,
        newCount: newCount,
        totalCards: totalCards,
        stats: Stats.from(revlogs),
      );
    } finally {
      await db.close();
    }
  }

  // ---------------------------------------------------------------------------
  // Main test orchestrator
  // ---------------------------------------------------------------------------

  Future<void> _bootstrapAndRun() async {
    _docsDir = await getApplicationDocumentsDirectory();
    _fixturesDir = Directory('${_docsDir.path}/daily_use_fixtures');
    _memoDir = Directory('${_docsDir.path}/memojourney');
    _mediaDir = Directory('${_memoDir.path}/media');
    _dbPath = '${_memoDir.path}/collection.db';
    _logFile = File('${_docsDir.path}/daily_use.log');
    _reportFile = File('${_docsDir.path}/daily_use_report.json');
    _snapshotFile = File('${_docsDir.path}/daily_use_snapshot.json');

    final phaseFile = File('${_docsDir.path}/daily_use_phase.txt');
    var phase = 1;
    if (await phaseFile.exists()) {
      final raw = (await phaseFile.readAsString()).trim();
      phase = int.tryParse(raw) ?? 1;
    }

    _appendLog('[BOOT] Starting daily_use_test Phase $phase');
    await audioSettings.load();

    // Wait for root widget tree to mount cleanly.
    await _waitFor(
      () => _findWidget<AppShell>(),
      timeout: const Duration(seconds: 20),
      description: 'AppShell mount',
    );
    await _pumpFrames(3);

    if (phase == 1) {
      await _runPhase1();
    } else {
      await _runPhase2();
    }
  }

  Future<void> _runPhase1() async {
    await _saveReport(completed: false, phase: 1);

    // TC-01: First launch empty state
    await _recordCase('TC-01', '首次启动空状态：首页空提示与无报错', () async {
      await _waitForDeckHome(expectEmpty: true);
      final tab0 = _activeTabRoot(0);
      final texts = _collectTexts(tab0);
      if (!texts.contains('暂无牌组，请先导入')) {
        throw StateError('Expected empty prompt, got texts=$texts');
      }
      if (texts.contains('加载失败，请重试')) {
        throw StateError('Unexpected LoadErrorCard on first launch');
      }
      await _takeScreenshot('01-empty-home');
      return '首页显示 "暂无牌组，请先导入"，无 LoadErrorCard，无异常';
    });

    // TC-02: Bottom 5 tabs switching
    await _recordCase('TC-02', '底栏五 Tab 可切换及初始空状态检查', () async {
      // Tab 1: 复习
      await _selectTab(1);
      if (reviewHostVisible.value != true) {
        throw StateError('Expected reviewHostVisible==true on tab 1');
      }
      final tab1 = _activeTabRoot(1);
      await _waitUntil(
        () => _collectTexts(tab1).contains('暂无卡组，请先导入'),
        description: 'Review tab empty prompt',
      );

      // Tab 2: 统计
      await _selectTab(2);
      if (reviewHostVisible.value != false) {
        throw StateError('Expected reviewHostVisible==false on tab 2');
      }
      final tab2 = _activeTabRoot(2);
      await _waitUntil(
        () => _collectTexts(tab2).contains('累计复习 0 次'),
        description: 'Stats tab empty state',
      );
      final statsTexts = _collectTexts(tab2);
      if (!statsTexts.contains('—')) {
        throw StateError('Expected dash "—" for streak when totalReviews==0, got $statsTexts');
      }

      // Tab 3: 导入
      await _selectTab(3);
      final tab3 = _activeTabRoot(3);
      await _waitUntil(
        () => _collectTexts(tab3).contains('选择 .apkg 文件'),
        description: 'Import tab idle state',
      );

      // Tab 4: 我的
      await _selectTab(4);
      final tab4 = _activeTabRoot(4);
      await _waitUntil(
        () =>
            _collectTexts(tab4).contains('问题侧自动播放') &&
            _collectTexts(tab4).contains('答案侧自动播放') &&
            _collectTexts(tab4).contains('静音'),
        description: 'Settings tab audio toggles',
      );

      // Back to Tab 0
      await _selectTab(0);
      await _waitForDeckHome(expectEmpty: true);
      return '5 个 Tab（牌组首页/复习/统计/导入/我的）均可正常切换，reviewHostVisible 与各页初始文案正确';
    });

    // TC-03: Import corrupt.apkg
    await _recordCase('TC-03', '导入损坏包 corrupt.apkg 的报错提示与原子回滚', () async {
      await _selectTab(3);
      final tab3 = _activeTabRoot(3);
      _nextPickPath = '${_fixturesDir.path}/corrupt.apkg';
      await _tapByText('选择 .apkg 文件', scope: tab3);
      await _waitUntil(
        () => _collectTexts(tab3).contains('导入失败'),
        timeout: const Duration(seconds: 15),
        description: 'Import failure card for corrupt.apkg',
      );
      final texts = _collectTexts(tab3);
      final errDetail = texts.where((t) =>
          t != '导入失败' &&
          t != '重新选择' &&
          t != '未导入任何内容，原有牌组不受影响。').join(' | ');
      if (!texts.contains('未导入任何内容，原有牌组不受影响。')) {
        throw StateError('Missing rollback guarantee copy in $texts');
      }
      final counts = await _dbCounts();
      if (counts['decks'] != 0 || counts['notes'] != 0 || counts['cards'] != 0) {
        throw StateError('Corrupt import polluted store: $counts');
      }
      await _takeScreenshot('02-import-corrupt');
      await _tapByText('重新选择', scope: tab3);
      await _waitUntil(
        () => _collectTexts(tab3).contains('选择 .apkg 文件'),
        description: 'Import page reset to idle',
      );
      return '显示 "导入失败" 与回滚提示，报错原文="$errDetail"，store 保持 0 写入';
    });

    // TC-04: Import mini.apkg
    await _recordCase('TC-04', '导入小卡组 mini.apkg', () async {
      final tab3 = _activeTabRoot(3);
      _nextPickPath = '${_fixturesDir.path}/mini.apkg';
      await _tapByText('选择 .apkg 文件', scope: tab3);
      await _waitUntil(
        () => _collectTexts(tab3).contains('导入完成'),
        timeout: const Duration(seconds: 20),
        description: 'mini.apkg import done',
      );
      final texts = _collectTexts(tab3);
      for (final expected in [
        '新增笔记 2 条',
        '新增卡片 2 张',
        '更新笔记 0 条',
        '跳过 0 条',
        '音频 1 个',
        '图片 1 张',
        '缺失媒体 0 个',
      ]) {
        if (!texts.contains(expected)) {
          throw StateError('Missing "$expected" in report texts: $texts');
        }
      }
      final counts = await _dbCounts();
      if (counts['notes'] != 2 || counts['cards'] != 2) {
        throw StateError('Unexpected DB counts after mini import: $counts');
      }
      await _tapByText('再导入一个', scope: tab3);
      await _waitUntil(
        () => _collectTexts(tab3).contains('选择 .apkg 文件'),
        description: 'Import page reset after mini',
      );
      return '导入完成：新增笔记 2 条、新增卡片 2 张、更新笔记 0 条、跳过 0 条、音频 1 个、图片 1 张、缺失媒体 0 个';
    });

    // TC-05: Duplicate import of mini.apkg (zero additions + schedule preservation)
    await _recordCase('TC-05', '重复导入同一卡组 mini.apkg 的行为', () async {
      final tab3 = _activeTabRoot(3);
      _nextPickPath = '${_fixturesDir.path}/mini.apkg';
      await _tapByText('选择 .apkg 文件', scope: tab3);
      await _waitUntil(
        () => _collectTexts(tab3).contains('导入完成'),
        timeout: const Duration(seconds: 20),
        description: 'duplicate mini.apkg import done',
      );
      final texts = _collectTexts(tab3);
      for (final expected in [
        '新增笔记 0 条',
        '新增卡片 0 张',
        '更新笔记 0 条',
        '跳过 2 条',
      ]) {
        if (!texts.contains(expected)) {
          throw StateError('Missing "$expected" in reimport report texts: $texts');
        }
      }
      final counts = await _dbCounts();
      if (counts['decks'] != 1 || counts['notes'] != 2 || counts['cards'] != 2) {
        throw StateError('Duplicate import created extra rows: $counts');
      }
      await _tapByText('再导入一个', scope: tab3);
      await _waitUntil(
        () => _collectTexts(tab3).contains('选择 .apkg 文件'),
        description: 'Import page reset after duplicate mini',
      );

      // Isolated test: already-reviewed progress must be preserved on re-import.
      final tmpDir = await _docsDir.createTemp('dup_import_probe_');
      try {
        final tmpDbPath = '${tmpDir.path}/collection.db';
        final tmpMediaDir = Directory('${tmpDir.path}/media');
        final tmpDb = AnkiDatabase.openFile(tmpDbPath);
        await ApkgImporter(db: tmpDb, mediaDirectory: tmpMediaDir)
            .import('${_fixturesDir.path}/mini.apkg');
        await tmpDb.close();

        final session = await ReviewSession.open(
          dbPath: tmpDbPath,
          mediaDirectory: tmpMediaDir,
          deckId: _miniDeckId,
        );
        await session.grade(Rating.good);
        await session.close();

        final beforeDb = AnkiDatabase.openFile(tmpDbPath);
        final cardsBefore = await CardRepository(beforeDb).getAll();
        final revlogsBefore = await RevlogRepository(beforeDb).getAll();
        await beforeDb.close();

        final gradedBefore = cardsBefore.firstWhere(
          (c) => c.type == 2 && c.ivl >= 1,
        );
        final ungradedBefore = cardsBefore.firstWhere((c) => c.id != gradedBefore.id);

        final reimportDb = AnkiDatabase.openFile(tmpDbPath);
        final report = await ApkgImporter(db: reimportDb, mediaDirectory: tmpMediaDir)
            .import('${_fixturesDir.path}/mini.apkg');
        final cardsAfter = await CardRepository(reimportDb).getAll();
        final revlogsAfter = await RevlogRepository(reimportDb).getAll();
        await reimportDb.close();

        if (report.importedNotes != 0 ||
            report.importedCards != 0 ||
            report.updatedNotes != 0 ||
            report.skipped != 2) {
          throw StateError(
            'Expected zero-addition report on re-import, got '
            'notes=${report.importedNotes}, cards=${report.importedCards}, '
            'updated=${report.updatedNotes}, skipped=${report.skipped}',
          );
        }
        if (cardsAfter.length != 2 || revlogsAfter.length != revlogsBefore.length) {
          throw StateError(
            'Row count changed on re-import: cards=${cardsAfter.length}, '
            'revlogs=${revlogsAfter.length}/${revlogsBefore.length}',
          );
        }
        final gradedAfter =
            cardsAfter.firstWhere((c) => c.id == gradedBefore.id);
        final ungradedAfter =
            cardsAfter.firstWhere((c) => c.id == ungradedBefore.id);

        final schedulePreserved = gradedAfter.type == gradedBefore.type &&
            gradedAfter.queue == gradedBefore.queue &&
            gradedAfter.due == gradedBefore.due &&
            gradedAfter.ivl == gradedBefore.ivl &&
            gradedAfter.factor == gradedBefore.factor &&
            gradedAfter.reps == gradedBefore.reps &&
            gradedAfter.lapses == gradedBefore.lapses &&
            gradedAfter.stability == gradedBefore.stability &&
            gradedAfter.difficulty == gradedBefore.difficulty &&
            ungradedAfter.type == 0;
        if (!schedulePreserved) {
          throw StateError(
            'Schedule lost on re-import: before=(type=${gradedBefore.type}, '
            'ivl=${gradedBefore.ivl}, due=${gradedBefore.due}, reps=${gradedBefore.reps}, '
            'S=${gradedBefore.stability}, D=${gradedBefore.difficulty}) '
            'after=(type=${gradedAfter.type}, ivl=${gradedAfter.ivl}, '
            'due=${gradedAfter.due}, reps=${gradedAfter.reps}, '
            'S=${gradedAfter.stability}, D=${gradedAfter.difficulty})',
          );
        }
        return '重复导入零新增（新增笔记 0 / 新增卡片 0 / 更新笔记 0 / 跳过 2，decks=1, notes=2, cards=2）；'
            '已学习(Good毕业)卡片保留全部本地排程与FSRS状态'
            '（type=${gradedAfter.type}, ivl=${gradedAfter.ivl}, reps=${gradedAfter.reps}, '
            'S=${gradedAfter.stability?.toStringAsFixed(2)}, revlog=${revlogsAfter.length}条）';
      } finally {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      }
    });

    // TC-06: Import large deck essential.apkg
    await _recordCase('TC-06', '导入大卡组 essential.apkg', () async {
      final tab3 = _activeTabRoot(3);
      final sw = Stopwatch()..start();
      _nextPickPath = '${_fixturesDir.path}/essential.apkg';
      await _tapByText('选择 .apkg 文件', scope: tab3);
      await _waitUntil(
        () => _collectTexts(tab3).contains('导入完成'),
        timeout: const Duration(seconds: 90),
        description: 'essential.apkg import done',
      );
      sw.stop();
      final texts = _collectTexts(tab3);
      for (final expected in [
        '新增笔记 3599 条',
        '新增卡片 3599 张',
        '更新笔记 0 条',
        '跳过 0 条',
        '音频 10765 个',
        '图片 3589 张',
        '缺失媒体 0 个',
      ]) {
        if (!texts.contains(expected)) {
          throw StateError('Missing "$expected" in essential report: $texts');
        }
      }
      final counts = await _dbCounts();
      if (counts['notes'] != 3601 || counts['cards'] != 3601) {
        throw StateError('Unexpected cumulative DB counts: $counts');
      }
      await _takeScreenshot('03-import-essential');
      await _tapByText('再导入一个', scope: tab3);
      await _waitUntil(
        () => _collectTexts(tab3).contains('选择 .apkg 文件'),
        description: 'Import page reset after essential',
      );
      return '耗时 ${sw.elapsedMilliseconds}ms，导入完成：新增笔记 3599 条、新增卡片 3599 张、音频 10765 个、图片 3589 张、缺失媒体 0 个';
    });

    // TC-07: Import missing-media.apkg & verify tolerance
    await _recordCase('TC-07', '导入 missing-media.apkg 及缺失媒体容忍表现', () async {
      final tab3 = _activeTabRoot(3);
      _nextPickPath = '${_fixturesDir.path}/missing-media.apkg';
      await _tapByText('选择 .apkg 文件', scope: tab3);
      await _waitUntil(
        () => _collectTexts(tab3).contains('导入完成'),
        timeout: const Duration(seconds: 20),
        description: 'missing-media.apkg import done',
      );
      final texts = _collectTexts(tab3);
      if (!texts.contains('缺失媒体 1 个')) {
        throw StateError('Expected "缺失媒体 1 个", got $texts');
      }
      await _takeScreenshot('04-import-missing-media');
      await _tapByText('再导入一个', scope: tab3);
      await _waitUntil(
        () => _collectTexts(tab3).contains('选择 .apkg 文件'),
        description: 'Import page reset after missing-media',
      );

      // Verify runtime tolerance on Mini's media scope (missing sound.mp3).
      final probeSession = await ReviewSession.open(
        dbPath: _dbPath,
        mediaDirectory: _mediaDir,
        deckId: _miniDeckId,
      );
      try {
        final existsMissing = probeSession.mediaStore.exists('sound.mp3');
        final playMissingResult =
            await probeSession.audioService.playFile('sound.mp3');
        final missTotal = probeSession.mediaStore.missingCounts.total;
        final (http404, _) = await _httpGet(
          probeSession.mediaBaseUri!.resolve('/sound.mp3'),
        );
        final (picStatus, picBytes) = await _httpGet(
          probeSession.mediaBaseUri!.resolve('/pic.png'),
        );
        final renderer = CardRenderer(
          probeSession.entries.first.card,
          note: probeSession.entries.first.note.copyWith(
            flds: 'hello [sound:sound.mp3] <img src="missing_img.png">\x1f你好',
          ),
          noteType: probeSession.entries.first.noteType,
          mediaStore: probeSession.mediaStore,
          mediaBaseUri: probeSession.mediaBaseUri,
        );
        final rendered = renderer.load(showAnswer: true);
        if (existsMissing ||
            playMissingResult != false ||
            missTotal < 1 ||
            http404 != HttpStatus.notFound ||
            picStatus != HttpStatus.ok ||
            picBytes.isEmpty ||
            rendered.isEmpty) {
          throw StateError(
            'Unexpected missing-media behavior: exists=$existsMissing, '
            'playResult=$playMissingResult, missTotal=$missTotal, '
            'http404=$http404, picStatus=$picStatus',
          );
        }
        return '导入报告正确显示 "缺失媒体 1 个"；存在媒体 pic.png(HTTP 200) 正常，'
            '缺失 sound.mp3 不崩溃(exists=false, playFile=false, missingTotal=$missTotal, HTTP 404)';
      } finally {
        await probeSession.close();
      }
    });

    // TC-08: Home deck list & count consistency
    await _recordCase('TC-08', '首页牌组列表与待复习/新卡计数一致性', () async {
      await _selectTab(0);
      final dh = await _waitForDeckHome(expectEmpty: false);
      final tab0 = _activeTabRoot(0);
      final texts = _collectTexts(tab0);

      // Default (0 cards) must be hidden.
      if (texts.contains('Default')) {
        throw StateError('Empty Default deck should be hidden on DeckHome');
      }
      if (!texts.contains('Mini') || !texts.contains(_essentialDeckName)) {
        throw StateError('Expected Mini and Essential on DeckHome, got $texts');
      }
      if (!texts.contains('今天有 3601 张待复习')) {
        throw StateError('Expected hero headline "今天有 3601 张待复习", got $texts');
      }
      if (!texts.contains('待复习 2 · 共 2 张') ||
          !texts.contains('待复习 3599 · 共 3599 张')) {
        throw StateError('Deck card counts mismatch: $texts');
      }
      final visible = dh.decks
          .where((d) => !(d.deck.name == 'Default' && d.total == 0))
          .toList();
      if (visible.length != 2) {
        throw StateError('Expected 2 visible decks, got ${visible.length}');
      }
      await _takeScreenshot('05-home-decks');
      return '首页显示 Mini(2/2) 与 Essential(3599/3599)，Default(0)已隐藏；'
          'Hero="今天有 3601 张待复习"，新卡=3601，待复习=0，牌组=2，已完成=0';
    });

    // TC-09: Bottom "复习" tab check (expected to hit Default 0-card deck bug!)
    await _recordCase('TC-09', '底栏「复习」Tab 直接进入复习检查', () async {
      await _selectTab(1);
      final tab1 = _activeTabRoot(1);
      await _waitUntil(
        () => _findWidget<ReviewPage>(tab1) != null,
        timeout: const Duration(seconds: 15),
        description: 'ReviewPage in tab 1',
      );
      await _pumpFrames(4);
      final rp = _findWidget<ReviewPage>(tab1)!;
      final session = rp.session;
      final texts = _collectTexts(tab1);
      await _takeScreenshot('06-review-tab');
      if (session.entries.isEmpty) {
        _addBug(
          id: 'BUG-01',
          title: '底栏「复习」Tab 选中 0 张卡的 Default 牌组导致显示复习完成空页',
          severity: 'P1',
          steps: '1. 导入 essential.apkg（内含 id=1 的 0 卡 Default 牌组）；\n'
              '2. 在首页确认有 3601 张待复习后，点击底栏「复习」Tab。',
          expected: '应跳过空牌组 Default，自动打开首个有待复习卡片的牌组进入复习。',
          actual: 'ReviewSession.openFirstDeck() 取 decks.first（${session.deck.name}, id=${session.deck.id}, entries=0），'
              '导致「复习」Tab 直接显示「${texts.join(" / ")}」。',
        );
        await _selectTab(0);
        throw StateError(
          '底栏「复习」Tab 打开了空牌组 "${session.deck.name}"(id=${session.deck.id})，显示 ${texts.join(" / ")}',
        );
      }
      await _selectTab(0);
      return '底栏复习 Tab 打开牌组 ${session.deck.name} (${session.entries.length} 张)';
    });

    // TC-10: Full review flow on Essential (Question -> Answer -> 4 ratings -> advance -> progress -> pop & home count)
    await _recordCase('TC-10', '复习流程：问题面→显示答案→四档评分→切卡→进度与计数更新', () async {
      final dbBefore = AnkiDatabase.openFile(_dbPath);
      late int revlogBefore;
      try {
        revlogBefore = (await RevlogRepository(dbBefore).getAll()).length;
      } finally {
        await dbBefore.close();
      }

      await _selectTab(0);
      final tab0 = _activeTabRoot(0);
      await _waitForDeckHome(expectEmpty: false);
      await _tapByText(_essentialDeckName, scope: tab0);

      final rp = await _waitForTopReviewPage();
      final session = rp.session;
      final reviewEl = _topReviewPageElement();
      var controller = await _waitActiveWebViewController(reviewEl, session);

      // Question side check
      final qSnap = await _waitWebViewReady(controller);
      final barBefore = _findWidget<AppProgressBar>(reviewEl)!;
      if (barBefore.value != 0.0) {
        throw StateError('Initial progress bar expected 0.0, got ${barBefore.value}');
      }
      await _takeScreenshot('07-review-question');

      final ratings = [Rating.again, Rating.hard, Rating.good, Rating.easy];
      final keyNames = ['rate-again', 'rate-hard', 'rate-good', 'rate-easy'];
      final seenCardIds = <int?>[];
      final previewsObserved = <String>[];

      for (var i = 0; i < ratings.length; i++) {
        final curCardId = session.current?.card.id;
        seenCardIds.add(curCardId);

        // Reveal answer
        await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
        await _waitUntil(() => session.revealed, description: 'session.revealed');
        final aSnap = await _waitWebViewReady(
          controller,
          requireImagesLoaded: true,
        );
        if (i == 0) {
          // Verify all 4 rating buttons & previews on first reveal
          for (final kn in keyNames) {
            if (_findElementByKey(ValueKey(kn), reviewEl) == null) {
              throw StateError('Missing grading button $kn');
            }
          }
          previewsObserved.addAll(
            session.previews.entries.map((e) => '${e.key.name}:${e.value}'),
          );
          await _takeScreenshot('08-review-answer');
          _appendLog('[TC-10] answer snap=$aSnap');
        }

        // Tap rating button
        await _tapByKey(ValueKey(keyNames[i]), scope: reviewEl);
        await _waitUntil(
          () => session.reviewedCount == i + 1 && !session.isGrading,
          description: 'grade ${ratings[i].name} persisted',
        );
        await _pumpFrames(4);

        final nextCardId = session.current?.card.id;
        if (nextCardId == curCardId) {
          throw StateError('Card did not advance after rating ${ratings[i].name}');
        }
        final barAfter = _findWidget<AppProgressBar>(reviewEl)!;
        if (barAfter.value <= 0.0) {
          throw StateError('Progress bar did not increase: ${barAfter.value}');
        }
        // Re-bind to new card's WebView after AnimatedSwitcher transition
        controller = await _waitActiveWebViewController(reviewEl, session);
        await _waitWebViewReady(controller);
      }

      // Check top pill updated: 3599 - 4 = 3595 remaining in session
      final pillTexts = _collectTexts(
        _findElementByKey(const ValueKey('deck-pill'), reviewEl),
      );
      if (!pillTexts.any((t) => t.contains('新卡 3595'))) {
        throw StateError('Expected pill to show "新卡 3595", got $pillTexts');
      }

      // Pop back to home and verify counts updated
      await _popTopReviewPage();
      await _waitForDeckHome(expectEmpty: false);
      await _waitUntil(() {
        final tab = _activeTabRoot(0);
        final dh = _findWidget<DeckHome>(tab);
        final texts = _collectTexts(tab);
        return dh != null &&
            dh.reviewedToday == 4 &&
            texts.contains('今天有 3599 张待复习');
      }, description: 'DeckHome refreshed after review pop');

      final db = AnkiDatabase.openFile(_dbPath);
      late int revlogAfter;
      try {
        revlogAfter = (await RevlogRepository(db).getAll()).length;
      } finally {
        await db.close();
      }
      final revlogDelta = revlogAfter - revlogBefore;
      if (revlogDelta != 4) {
        throw StateError('Expected 4 new revlog rows, got delta=$revlogDelta (before=$revlogBefore, after=$revlogAfter)');
      }

      return '问题面(${qSnap['textSample']})→显示答案(图片naturalWidth>0)→'
          '重来/困难/良好/容易各评1次(预览=${previewsObserved.join(",")})，'
          '切卡ID=${seenCardIds.join("->")}，进度条递增；回首页 已完成=4，'
          '待复习总量更新为 3599（Good/Easy毕业2张），新增 revlog=4条(总计=$revlogAfter)';
    });

    // TC-11: Complete a full deck round on Mini (2 cards)
    await _recordCase('TC-11', '学完一轮牌组（Mini 2张）回首页计数更新', () async {
      await _selectTab(0);
      final tab0 = _activeTabRoot(0);
      await _waitForDeckHome(expectEmpty: false);
      await _tapByText('Mini', scope: tab0);

      final rp = await _waitForTopReviewPage();
      final session = rp.session;
      final reviewEl = _topReviewPageElement();
      var controller = await _waitActiveWebViewController(reviewEl, session);

      await _waitWebViewReady(controller);
      await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
      await _waitUntil(() => session.revealed, description: 'mini card 1 reveal');
      await _tapByKey(const ValueKey('rate-good'), scope: reviewEl);
      await _waitUntil(
        () => session.reviewedCount == 1 && !session.isGrading,
        description: 'mini card 1 graded',
      );
      await _pumpFrames(4);

      controller = await _waitActiveWebViewController(reviewEl, session);
      await _waitWebViewReady(controller);
      await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
      await _waitUntil(() => session.revealed, description: 'mini card 2 reveal');
      await _tapByKey(const ValueKey('rate-easy'), scope: reviewEl);
      await _waitUntil(
        () => session.isComplete && !session.isGrading,
        description: 'mini session complete',
      );
      await _pumpFrames(3);

      final completeTexts = _collectTexts(reviewEl);
      if (!completeTexts.contains('复习完成') ||
          !completeTexts.contains('已复习 2 张')) {
        throw StateError('Missing completion texts: $completeTexts');
      }
      await _takeScreenshot('09-review-complete');

      await _popTopReviewPage();
      await _waitForDeckHome(expectEmpty: false);
      await _waitUntil(() {
        final texts = _collectTexts(_activeTabRoot(0));
        return texts.contains('待复习 0 · 共 2 张') &&
            texts.contains('今天有 3597 张待复习');
      }, description: 'home counts after mini completion');

      return 'Mini 2张牌学完显示 "复习完成 / 已复习 2 张"，回首页 Mini="待复习 0 · 共 2 张"，'
          '总待复习="今天有 3597 张待复习"，已完成=6';
    });

    // TC-12: Type input card interaction
    await _recordCase('TC-12', '卡片交互：{{type:}} 输入框输入+Enter提交+正误比对', () async {
      final tmpDir = await _docsDir.createTemp('type_card_test_');
      ReviewSession? typeSession;
      try {
        final tmpDbPath = '${tmpDir.path}/collection.db';
        final tmpMedia = Directory('${tmpDir.path}/media');
        final db = AnkiDatabase.openFile(tmpDbPath);
        try {
          await DeckRepository(db).insert(Deck(id: 9001, name: 'TypeDeck'));
          await NoteTypeRepository(db).insert(
            NoteType(
              id: 9001000,
              name: 'TypeBasic',
              qfmt: '<div class="q">{{Front}}</div><div class="t">{{type:Back}}</div>',
              afmt: '{{FrontSide}}<hr id="answer"><div class="a">{{type:Back}}</div>',
              fieldNames: ['Front', 'Back'],
            ),
          );
          await NoteRepository(db).insert(
            Note(id: 9101, guid: 'g1', mid: 9001, flds: 'apple\x1fhello'),
          );
          await NoteRepository(db).insert(
            Note(id: 9102, guid: 'g2', mid: 9001, flds: 'earth\x1fworld'),
          );
          await CardRepository(db).insert(
            const Card(id: 9201, nid: 9101, did: 9001, ord: 0, type: 0, queue: 0),
          );
          await CardRepository(db).insert(
            const Card(id: 9202, nid: 9102, did: 9001, ord: 0, type: 0, queue: 0),
          );
        } finally {
          await db.close();
        }

        typeSession = await ReviewSession.open(
          dbPath: tmpDbPath,
          mediaDirectory: tmpMedia,
          deckId: 9001,
        );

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
        var controller = await _waitActiveWebViewController(reviewEl, typeSession);

        // Card 1: exact match 'hello'
        await _waitWebViewReady(controller, requiredSelector: 'input.memo-type');
        await controller.runJavaScript('''
(function(){
  var inp = document.querySelector('input.memo-type');
  inp.value = 'hello';
  inp.dispatchEvent(new Event('input', {bubbles:true}));
  inp.dispatchEvent(new KeyboardEvent('keydown', {key:'Enter', bubbles:true}));
})()
''');
        await _waitUntil(
          () => typeSession!.revealed && typeSession.typedAnswer == 'hello',
          description: 'type submitAnswer reveal card 1',
        );
        await _waitWebViewReady(controller, requiredSelector: '.memo-type-answer');
        final card1Cmp = await controller.runJavaScriptReturningResult(
          "JSON.stringify({given: document.querySelector('.memo-type-given')?.textContent, "
          "correct: document.querySelector('.memo-type-correct')?.textContent})",
        );

        // Grade to Card 2 and submit wrong answer 'wrng'
        await _tapByKey(const ValueKey('rate-good'), scope: reviewEl);
        await _waitUntil(
          () => typeSession!.reviewedCount == 1 && !typeSession.isGrading,
          description: 'type card 1 graded',
        );
        await _pumpFrames(4);
        controller = await _waitActiveWebViewController(reviewEl, typeSession);
        await _waitWebViewReady(controller, requiredSelector: 'input.memo-type');
        await controller.runJavaScript('''
(function(){
  var inp = document.querySelector('input.memo-type');
  inp.value = 'wrng';
  inp.dispatchEvent(new Event('input', {bubbles:true}));
  inp.dispatchEvent(new KeyboardEvent('keydown', {key:'Enter', bubbles:true}));
})()
''');
        await _waitUntil(
          () => typeSession!.revealed && typeSession.typedAnswer == 'wrng',
          description: 'type submitAnswer reveal card 2',
        );
        await _waitWebViewReady(controller, requiredSelector: '.memo-type-answer');
        final card2Cmp = await controller.runJavaScriptReturningResult(
          "JSON.stringify({given: document.querySelector('.memo-type-given')?.textContent, "
          "correct: document.querySelector('.memo-type-correct')?.textContent})",
        );

        await _popTopReviewPage();
        return '（注：essential/mini/top5 实测无 {{type:}} 模板，采用临时 type 模板验证真实 WKWebView）：'
            '问题面渲染 input.memo-type，Enter 经 MemoBridgeChannel 触发 submitAnswer 翻面；'
            '正确输入比对=$card1Cmp，错误输入比对=$card2Cmp';
      } finally {
        await typeSession?.close();
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      }
    });

    // TC-13: Translation button existence & click without crash
    await _recordCase('TC-13', '卡片交互：翻译按钮存在且点击不崩', () async {
      await _selectTab(0);
      final tab0 = _activeTabRoot(0);
      await _waitForDeckHome(expectEmpty: false);
      await _tapByText(_essentialDeckName, scope: tab0);

      final rp = await _waitForTopReviewPage();
      final session = rp.session;
      final reviewEl = _topReviewPageElement();
      final controller = await _waitActiveWebViewController(reviewEl, session);

      await _waitWebViewReady(controller);
      await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
      await _waitUntil(() => session.revealed, description: 'reveal for translate');
      await _waitWebViewReady(controller, requireImagesLoaded: true);

      // Wait for translation availability check & injection script
      await _waitUntil(
        () => translationService.availabilityChecked,
        timeout: const Duration(seconds: 10),
        description: 'translationService availabilityChecked',
      );
      Map<String, dynamic>? trSnap;
      try {
        trSnap = await _waitWebViewReady(
          controller,
          requiredSelector: '.memo-translate-btn',
          timeout: const Duration(seconds: 8),
        );
      } catch (_) {
        // Handled below by inspecting actual btnCount.
      }

      final btnCountRaw = await controller.runJavaScriptReturningResult(
        'document.querySelectorAll(".memo-translate-btn").length',
      );
      final parsedCount = num.tryParse('$btnCountRaw')?.toInt();
      final btnCount = parsedCount ?? (trSnap?['trBtns'] as num?)?.toInt() ?? 0;

      String clickBehavior;
      Map<String, dynamic>? finalDomState;
      if (btnCount > 0) {
        await controller.runJavaScript('''
(function(){
  var btns = document.querySelectorAll('.memo-translate-btn');
  if (btns.length > 0) {
    var b = btns[btns.length - 1];
    try { b.scrollIntoView({block:'center'}); } catch(_) {}
    b.click();
  }
})()
''');
        var cellularShown = false;
        final deadline = DateTime.now().add(const Duration(seconds: 60));
        while (DateTime.now().isBefore(deadline)) {
          final okBtn = _findElementByKey(
            const ValueKey('cellular-confirm-ok'),
          );
          if (okBtn != null) {
            cellularShown = true;
            _invokeTapOnElement(okBtn);
            await _pumpFrames(3);
          }
          final stateRaw = await controller.runJavaScriptReturningResult('''
(function(){
  var btns = document.querySelectorAll('.memo-translate-btn');
  var lastBtn = btns.length ? btns[btns.length - 1] : null;
  var boxes = document.querySelectorAll('.memo-translation');
  var lastBox = boxes.length ? boxes[boxes.length - 1] : null;
  return JSON.stringify({
    btnText: lastBtn ? lastBtn.textContent : null,
    btnState: lastBtn ? lastBtn.getAttribute('data-state') : null,
    boxHidden: lastBox ? lastBox.hidden : null,
    boxHasResult: lastBox ? lastBox.getAttribute('data-mj-has-result') : null,
    boxText: lastBox ? lastBox.textContent : null
  });
})()
''');
          var jsonStr = stateRaw.toString();
          if (jsonStr.startsWith('"') && jsonStr.endsWith('"')) {
            jsonStr = jsonDecode(jsonStr) as String;
          }
          final decoded = jsonDecode(jsonStr);
          if (decoded is Map<String, dynamic>) {
            finalDomState = decoded;
            final btnState = decoded['btnState'] as String?;
            final btnText = decoded['btnText'] as String?;
            final boxHidden = decoded['boxHidden'] as bool?;
            final boxHasResult = decoded['boxHasResult'] as String?;
            final boxText = (decoded['boxText'] as String?)?.trim() ?? '';
            if (btnState == 'active' &&
                btnText == '收起' &&
                boxHidden == false &&
                boxHasResult == '1' &&
                boxText.isNotEmpty) {
              break;
            }
            if ((btnState == null || btnState.isEmpty) &&
                boxHidden == false &&
                boxText.isNotEmpty &&
                (boxText.contains('失败') || boxText.contains('不可用'))) {
              break;
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        clickBehavior =
            'btnCount=$btnCount, cellularDialog=$cellularShown, domAfterClick=$finalDomState';
      } else {
        clickBehavior = 'btnCount=0 (raw=$btnCountRaw, translationService.isAvailable=${translationService.isAvailable}, '
            'status=${translationService.statusMessage})';
      }

      await _takeScreenshot('10-translate');
      await _popTopReviewPage();
      await _waitForDeckHome(expectEmpty: false);

      if (btnCount == 0) {
        throw StateError(
          '卡片答案面未注入翻译按钮 (.memo-translate-btn count=0): '
          'isAvailable=${translationService.isAvailable}, '
          'downloadedModels=${translationService.downloadedModels.map((e) => e.bcpCode).toList()}, '
          'status=${translationService.statusMessage}',
        );
      }
      final boxText = (finalDomState?['boxText'] as String?)?.trim() ?? '';
      final isTranslated = finalDomState?['btnState'] == 'active' &&
          finalDomState?['btnText'] == '收起' &&
          finalDomState?['boxHidden'] == false &&
          finalDomState?['boxHasResult'] == '1' &&
          boxText.isNotEmpty &&
          !boxText.contains('正在下载') &&
          !boxText.contains('正在翻译') &&
          !boxText.contains('失败') &&
          !boxText.contains('不可用');
      if (!isTranslated) {
        throw StateError(
          '首次点击翻译未在当前卡片显示译文: state=$finalDomState, '
          'downloadedModels=${translationService.downloadedModels.map((e) => e.bcpCode).toList()}',
        );
      }
      return 'isAvailable=${translationService.isAvailable}, '
          'downloadedModels=${translationService.downloadedModels.map((e) => e.bcpCode).toList()}, '
          '$clickBehavior（首次点击下载后直接显示译文）';
    });

    // TC-14 & TC-15: Programmatic audio autoplay + manual click + mute/off switches
    await _runAudioSpyCases();

    // TC-16: Stats page consistency
    await _recordCase('TC-16', '统计页数字与复习记录一致', () async {
      await _selectTab(2);
      final tab2 = _activeTabRoot(2);
      final expected = await _computeExpectedStats();
      await _waitUntil(() {
        final sp = _findWidget<StatsPage>(tab2);
        return sp != null && sp.stats.totalReviews == expected.stats.totalReviews;
      }, description: 'StatsPage matching revlog count');

      final sp = _findWidget<StatsPage>(tab2)!;
      final texts = _collectTexts(tab2);
      await _takeScreenshot('11-stats');

      if (sp.stats.dayStreak != expected.stats.dayStreak ||
          sp.stats.totalReviews != expected.stats.totalReviews ||
          sp.stats.mastered != expected.stats.mastered ||
          sp.reviewDue != expected.reviewDue ||
          sp.newCount != expected.newCount ||
          sp.totalCards != expected.totalCards) {
        throw StateError(
          'Stats mismatch: rendered=(streak=${sp.stats.dayStreak}, '
          'totalReviews=${sp.stats.totalReviews}, mastered=${sp.stats.mastered}, '
          'reviewDue=${sp.reviewDue}, new=${sp.newCount}, total=${sp.totalCards}) '
          'vs expected=(streak=${expected.stats.dayStreak}, '
          'totalReviews=${expected.stats.totalReviews}, mastered=${expected.stats.mastered}, '
          'reviewDue=${expected.reviewDue}, new=${expected.newCount}, total=${expected.totalCards})',
        );
      }
      if (!texts.contains('累计复习 ${expected.stats.totalReviews} 次')) {
        throw StateError('Missing totalReviews text in StatsPage: $texts');
      }
      return '连续天数=${sp.stats.dayStreak}天，累计复习=${sp.stats.totalReviews}次，'
          '待复习=${sp.reviewDue}，新卡=${sp.newCount}，已掌握=${sp.stats.mastered}，总卡片=${sp.totalCards}';
    });

    // TC-17: Settings page toggle switches
    await _recordCase('TC-17', '我的页：开关切换状态更新', () async {
      await _selectTab(4);
      final tab4 = _activeTabRoot(4);
      const wordKey = ValueKey('settings-toggle-autoplay-word');
      const exampleKey = ValueKey('settings-toggle-autoplay-example');
      const mutedKey = ValueKey('settings-toggle-muted');

      final initWord = _readToggleValue(wordKey, tab4);
      final initExample = _readToggleValue(exampleKey, tab4);
      final initMuted = _readToggleValue(mutedKey, tab4);
      if (!initWord || initExample || initMuted) {
        throw StateError(
          'Unexpected initial toggles: word=$initWord example=$initExample muted=$initMuted',
        );
      }

      await _tapByKey(wordKey, scope: tab4);
      await _tapByKey(exampleKey, scope: tab4);
      await _tapByKey(mutedKey, scope: tab4);
      await _pumpFrames(4);

      final afterWord = _readToggleValue(wordKey, tab4);
      final afterExample = _readToggleValue(exampleKey, tab4);
      final afterMuted = _readToggleValue(mutedKey, tab4);
      if (afterWord != false || afterExample != true || afterMuted != true) {
        throw StateError(
          'Toggles did not update in UI: word=$afterWord example=$afterExample muted=$afterMuted',
        );
      }
      final s = audioSettings.settings;
      if (s.autoplayWord != false ||
          s.autoplayExample != true ||
          s.muted != true) {
        throw StateError('AudioSettingsStore mismatch: $s');
      }
      await _takeScreenshot('12-settings');
      return '初始(word=true,example=false,muted=false) → 切换后(word=false,example=true,muted=true)，'
          'UI 与 AudioSettingsStore 均已更新';
    });

    // TC-18: Lifecycle background -> foreground recovery during review
    // TC-19: Long stay (12s) + card switch + media server health probe & restart
    await _runLifecycleAndLongStayCases();

    // TC-20a / TC-20b / TC-20c: Delete deck UI check, data delete, media isolation, orphan check
    await _runDeleteDeckCases();

    // Write Phase 1 snapshot and signal host for cold restart into Phase 2
    await _writeSnapshotAndFinishPhase1();
  }

  Future<void> _runAudioSpyCases() async {
    final tmpDir = await _docsDir.createTemp('audio_spy_');
    ReviewSession? spySession;
    try {
      final tmpDbPath = '${tmpDir.path}/collection.db';
      await File(_dbPath).copy(tmpDbPath);

      final tmpDb = AnkiDatabase.openFile(tmpDbPath);
      late Deck deck;
      DeckConfig? config;
      late List<ReviewEntry> entries;
      late Map<int, List<Revlog>> revlogsByCard;
      int? crt;
      late Map<String, String>? mediaMap;

      try {
        deck = (await DeckRepository(tmpDb).getById(_essentialDeckId))!;
        if (deck.configId != null) {
          config = await DeckConfigRepository(tmpDb).getById(deck.configId!);
        }
        final cards = await CardRepository(tmpDb).getByDeck(_essentialDeckId);
        final notes = {
          for (final n in await NoteRepository(tmpDb).getAll())
            if (n.id != null) n.id!: n,
        };
        final noteTypes = {
          for (final nt in await NoteTypeRepository(tmpDb).getAll())
            if (nt.id != null) nt.id!: nt,
        };
        final globalCrt = await tmpDb.meta('crt');
        crt = (await tmpDb.meta('crt_${deck.id}')) ?? globalCrt;
        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final todayAnkiDay =
            crt == null ? 0 : ((nowSec - crt) ~/ 86400).clamp(0, 1 << 30);
        revlogsByCard = {};
        for (final log in await RevlogRepository(tmpDb).getAll()) {
          (revlogsByCard[log.cid] ??= []).add(log);
        }
        entries = [];
        for (final card in cards) {
          if (!isCardDue(card, todayAnkiDay, nowSec)) continue;
          final note = notes[card.nid];
          final nt = noteTypes[(note?.mid ?? 0) * 1000 + card.ord];
          if (note != null && nt != null) {
            entries.add(ReviewEntry(card: card, note: note, noteType: nt));
          }
        }
        mediaMap =
            await DeckMediaRepository(tmpDb).mediaMapForDeck(_essentialDeckId);
      } catch (e) {
        await tmpDb.close();
        rethrow;
      }

      final spyBackend = _RecordingAudioBackend();
      final spySettings = AudioSettingsStore()
        ..update(const AudioSettings(
          autoplayWord: true,
          autoplayExample: true,
          muted: false,
        ));
      final mediaStore = MediaStore(directory: _mediaDir, mediaMap: mediaMap);
      final spyAudio = AudioService(
        store: mediaStore,
        settingsStore: spySettings,
        player: spyBackend,
      );

      spySession = ReviewSession(
        db: tmpDb,
        deck: deck,
        entries: entries,
        mediaStore: mediaStore,
        config: config,
        revlogsByCard: revlogsByCard,
        collectionCrt: crt,
        audioService: spyAudio,
      );
      await spySession.start();

      // TC-14
      await _recordCase('TC-14', '音频：自动播放(首卡/翻面/切卡)与手动点击按钮程序化断言', () async {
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
        var controller = await _waitActiveWebViewController(reviewEl, spySession!);
        await _waitWebViewReady(controller);

        // First card question autoplay
        await _waitUntil(
          () => spyBackend.playedUris.isNotEmpty,
          timeout: const Duration(seconds: 5),
          description: 'first card question autoplay',
        );
        final firstCardQCount = spyBackend.playedUris.length;
        final firstQSound = spySession!.questionSounds();
        for (final uri in spyBackend.playedUris) {
          final f = File.fromUri(uri);
          if (!f.existsSync() || f.lengthSync() == 0) {
            throw StateError('Played file missing or empty: $uri');
          }
        }

        // Flip to answer -> answer autoplay (must not replay question sound)
        spyBackend.resetLogs();
        await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
        await _waitUntil(() => spySession!.revealed, description: 'spy reveal 1');
        await _waitWebViewReady(controller, requiredSelector: '[data-sound]');
        final expectedAnsSounds = spySession!.answerSounds();
        await _waitUntil(
          () => spyBackend.playedUris.length >= expectedAnsSounds.length,
          timeout: const Duration(seconds: 5),
          description: 'answer autoplay sequence',
        );
        final answerPlayCount = spyBackend.playedUris.length;
        for (final uri in spyBackend.playedUris) {
          final f = File.fromUri(uri);
          if (!f.existsSync() || f.lengthSync() == 0) {
            throw StateError('Answer played file missing/empty: $uri');
          }
        }

        // Grade card 1 -> stopAutoplay + card 2 question autoplay
        spyBackend.resetLogs();
        await _tapByKey(const ValueKey('rate-good'), scope: reviewEl);
        await _waitUntil(
          () => spySession!.reviewedCount == 1 && !spySession.isGrading,
          description: 'spy card 1 graded',
        );
        await _waitUntil(
          () => spyBackend.playedUris.isNotEmpty && spyBackend.stopCount >= 1,
          timeout: const Duration(seconds: 5),
          description: 'card 2 question autoplay',
        );
        final nextCardQCount = spyBackend.playedUris.length;

        // Manual click [data-sound] in WKWebView
        spyBackend.resetLogs();
        controller = await _waitActiveWebViewController(reviewEl, spySession!);
        await _waitWebViewReady(controller, requiredSelector: '[data-sound]');
        await controller.runJavaScript(
          "document.querySelector('[data-sound]').click();",
        );
        await _waitUntil(
          () => spyBackend.playedUris.isNotEmpty,
          timeout: const Duration(seconds: 5),
          description: 'manual audio button click',
        );
        final manualCount = spyBackend.playedUris.length;
        final manualUri = spyBackend.playedUris.first;
        if (File.fromUri(manualUri).lengthSync() == 0) {
          throw StateError('Manual clicked file empty: $manualUri');
        }

        return '首卡问题自动播=$firstCardQCount个(${firstQSound.join(",")})，'
            '翻面答案自动播=$answerPlayCount个(${expectedAnsSounds.join(",")})，'
            '切卡stop+问题自动播=$nextCardQCount个，'
            '手动点[data-sound]播放=$manualCount个(fileSize=${File.fromUri(manualUri).lengthSync()})';
      });

      // TC-15
      await _recordCase('TC-15', '音频：静音与关闭自动播放开关后不自动播，手动点按仍有效', () async {
        final reviewEl = _topReviewPageElement();
        var controller = await _waitActiveWebViewController(reviewEl, spySession!);

        // 1. Muted = true
        spySettings.update(const AudioSettings(
          autoplayWord: true,
          autoplayExample: true,
          muted: true,
        ));
        spyBackend.resetLogs();
        await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
        await _waitUntil(() => spySession!.revealed, description: 'muted reveal');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final mutedAnswerCount = spyBackend.playedUris.length;

        await _tapByKey(const ValueKey('rate-good'), scope: reviewEl);
        await _waitUntil(
          () => spySession!.reviewedCount == 2 && !spySession.isGrading,
          description: 'muted advance',
        );
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final mutedNextCount = spyBackend.playedUris.length;

        // Manual tap still works when muted
        controller = await _waitActiveWebViewController(reviewEl, spySession!);
        await _waitWebViewReady(controller, requiredSelector: '[data-sound]');
        await controller.runJavaScript(
          "document.querySelector('[data-sound]').click();",
        );
        await _waitUntil(
          () => spyBackend.playedUris.isNotEmpty,
          timeout: const Duration(seconds: 5),
          description: 'manual click while muted',
        );
        final mutedManualCount = spyBackend.playedUris.length;

        // 2. Both autoplay switches off, muted = false
        spySettings.update(const AudioSettings(
          autoplayWord: false,
          autoplayExample: false,
          muted: false,
        ));
        spyBackend.resetLogs();
        await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
        await _waitUntil(() => spySession!.revealed, description: 'autoplay-off reveal');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final offAnswerCount = spyBackend.playedUris.length;

        await _tapByKey(const ValueKey('rate-good'), scope: reviewEl);
        await _waitUntil(
          () => spySession!.reviewedCount == 3 && !spySession.isGrading,
          description: 'autoplay-off advance',
        );
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final offNextCount = spyBackend.playedUris.length;

        if (mutedAnswerCount != 0 ||
            mutedNextCount != 0 ||
            mutedManualCount != 1 ||
            offAnswerCount != 0 ||
            offNextCount != 0) {
          throw StateError(
            'Unexpected mute/autoplay-off counts: '
            'mutedAns=$mutedAnswerCount mutedNext=$mutedNextCount '
            'mutedManual=$mutedManualCount offAns=$offAnswerCount offNext=$offNextCount',
          );
        }

        await _popTopReviewPage();
        return '静音时翻面/切卡自动播=0/0，手动点击=1；'
            '关闭问题+答案自动播放开关后翻面/切卡自动播=0/0';
      });
    } finally {
      await spySession?.close();
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    }
  }

  Future<void> _runLifecycleAndLongStayCases() async {
    await _selectTab(0);
    final tab0 = _activeTabRoot(0);
    await _waitForDeckHome(expectEmpty: false);
    await _tapByText(_essentialDeckName, scope: tab0);

    final rp = await _waitForTopReviewPage();
    final session = rp.session;
    final reviewEl = _topReviewPageElement();
    var controller = await _waitActiveWebViewController(reviewEl, session);

    await _waitWebViewReady(controller);
    await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
    await _waitUntil(() => session.revealed, description: 'reveal before bg');
    await _waitWebViewReady(controller, requireImagesLoaded: true);

    // TC-18: Background -> Foreground recovery
    await _recordCase('TC-18', '生命周期：复习中切后台再回前台内容恢复', () async {
      _lifecycleHistory.clear();
      await _triggerBackgroundAndForeground();
      await _waitUntil(
        () =>
            _lifecycleHistory.contains(AppLifecycleState.resumed) &&
            (_lifecycleHistory.contains(AppLifecycleState.paused) ||
                _lifecycleHistory.contains(AppLifecycleState.hidden)),
        timeout: const Duration(seconds: 15),
        description: 'paused/hidden and resumed lifecycle events',
      );
      await Future<void>.delayed(const Duration(seconds: 2));

      if (!session.isServerRunning || session.mediaBaseUri == null) {
        throw StateError('Media server not running after resume');
      }
      final healthUri =
          session.mediaBaseUri!.resolve(LocalMediaServer.healthPath);
      final (healthStatus, _) = await _httpGet(healthUri);
      if (healthStatus != HttpStatus.ok) {
        throw StateError('Health check returned $healthStatus after resume');
      }
      final snap = await _waitWebViewReady(
        controller,
        requireImagesLoaded: true,
      );
      await _takeScreenshot('13-after-resume');
      return '生命周期事件=${_lifecycleHistory.map((e) => e.name).join("->")}，'
          '媒体服务健康(HTTP 200 @ ${session.mediaBaseUri})，'
          'WKWebView 恢复正常(textLen=${snap['textLen']}, imgs=${snap['imgs']})';
    });

    // TC-19: Long stay (12s) + card switch + media server probe & restart
    await _recordCase('TC-19', '长时间停留后切卡图片/音频与媒体服务探活路径', () async {
      await Future<void>.delayed(const Duration(seconds: 12));

      final prevPort = session.mediaBaseUri?.port;
      await _tapByKey(const ValueKey('rate-good'), scope: reviewEl);
      await _waitUntil(
        () => session.reviewedCount == 1 && !session.isGrading,
        description: 'long stay card graded',
      );
      await _pumpFrames(4);
      controller = await _waitActiveWebViewController(reviewEl, session);
      await _waitWebViewReady(controller);

      await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
      await _waitUntil(() => session.revealed, description: 'long stay card 2 reveal');
      final snap2 = await _waitWebViewReady(
        controller,
        requireImagesLoaded: true,
      );

      final imgs = (snap2['imgs'] as List<dynamic>);
      if (imgs.isEmpty) {
        throw StateError('Expected image on card 2 after long stay');
      }
      final imgSrc = (imgs.first as Map)['src'] as String;
      final imgUri = session.mediaBaseUri!.resolve('/${Uri.encodeComponent(imgSrc.split('/').last)}');
      final (imgStatus, imgBytes) = await _httpGet(imgUri);
      if (imgStatus != HttpStatus.ok || imgBytes.isEmpty) {
        throw StateError('Image HTTP fetch failed: status=$imgStatus len=${imgBytes.length}');
      }

      // Check audio resolve on current card
      final sounds = [...session.questionSounds(), ...session.answerSounds()];
      if (sounds.isEmpty) {
        throw StateError('Expected audio files on card 2');
      }
      final resolvedAudio = session.mediaStore.resolve(sounds.first);
      if (resolvedAudio == null || !File.fromUri(resolvedAudio).existsSync()) {
        throw StateError('Audio resolve failed for ${sounds.first}');
      }

      // Exercise forceRestart recovery path
      final restarted = await session.ensureMediaServerRunning(forceRestart: true);
      await _pumpFrames(3);
      final newUri = session.mediaBaseUri;
      if (!restarted || newUri == null) {
        throw StateError('forceRestart failed: restarted=$restarted newUri=$newUri');
      }
      final (newHealth, _) =
          await _httpGet(newUri.resolve(LocalMediaServer.healthPath));
      final (newImgStatus, _) = await _httpGet(
        newUri.resolve('/${Uri.encodeComponent(imgSrc.split('/').last)}'),
      );
      if (newHealth != HttpStatus.ok || newImgStatus != HttpStatus.ok) {
        throw StateError('Restarted server check failed: health=$newHealth img=$newImgStatus');
      }

      return '停留12秒切卡后图片(${imgs.length}张, HTTP $imgStatus, len=${imgBytes.length})与'
          '音频(${sounds.first})正常；forceRestart 端口 $prevPort->${newUri.port}，探活 HTTP 200';
    });

    await _popTopReviewPage();
    await _waitForDeckHome(expectEmpty: false);
  }

  Future<void> _runDeleteDeckCases() async {
    // TC-20a: Check DeckHome UI for delete entry & confirmation dialog
    await _recordCase('TC-20a', '删卡组：首页删除牌组 UI 入口检查', () async {
      await _selectTab(0);
      final tab0 = _activeTabRoot(0);
      await _waitForDeckHome(expectEmpty: false);

      final moreKey = ValueKey('deck-more-$_miniDeckId');
      final moreEl = _findElementByKey(moreKey, tab0);
      final hasLongPress = _allElements(tab0).any((el) {
        final w = el.widget;
        return w is GestureDetector && w.onLongPress != null;
      });
      if (moreEl == null || !hasLongPress) {
        throw StateError('DeckHome 缺少更多菜单或长按删除入口: moreEl=$moreEl, hasLongPress=$hasLongPress');
      }

      await _tapByKey(moreKey, scope: tab0);
      await _waitUntil(
        () => _findElementByKey(const ValueKey('deck-action-delete')) != null,
        description: 'deck action bottom sheet',
      );
      await _tapByKey(const ValueKey('deck-action-delete'));
      await _waitUntil(
        () => _findElementByKey(const ValueKey('delete-deck-confirm')) != null,
        description: 'delete deck confirmation dialog',
      );
      final dialogTexts = _collectTexts();
      if (!dialogTexts.any((t) => t.contains('2 张卡片'))) {
        throw StateError('Confirmation dialog missing card count "2 张卡片": $dialogTexts');
      }
      await _tapByKey(const ValueKey('delete-deck-cancel'));
      await _pumpFrames(3);
      if (!_collectTexts(tab0).contains('Mini')) {
        throw StateError('Cancelling delete unexpectedly removed Mini');
      }
      return '首页牌组提供 more_horiz 菜单与长按入口，弹出删除菜单及二次确认框（明示 2 张卡片），取消后牌组保留';
    });

    // TC-20b: Repository delete + Home/Stats update + Media isolation
    await _recordCase('TC-20b', '删卡组：删除 Mini 后首页与统计更新且 Essential 媒体不受影响', () async {
      final db = AnkiDatabase.openFile(_dbPath);
      late int pruned;
      try {
        await DeckRepository(db).delete(_miniDeckId);
        pruned = await DeckMediaRepository(db).pruneUnreferencedBlobs(_mediaDir);
      } finally {
        await db.close();
      }
      storeVersion.value++;
      await _pumpFrames(5);

      await _selectTab(0);
      final tab0 = _activeTabRoot(0);
      await _waitForDeckHome(expectEmpty: false);
      await _waitUntil(() {
        final texts = _collectTexts(tab0);
        return !texts.contains('Mini') && texts.contains(_essentialDeckName);
      }, description: 'Mini removed from DeckHome');
      final dh = _findWidget<DeckHome>(tab0)!;

      final visible = dh.decks
          .where((d) => !(d.deck.name == 'Default' && d.total == 0))
          .toList();
      if (visible.length != 1) {
        throw StateError('Expected 1 visible deck after delete, got ${visible.length}');
      }

      // Check Stats tab
      await _selectTab(2);
      final tab2 = _activeTabRoot(2);
      await _waitUntil(() {
        final sp = _findWidget<StatsPage>(tab2);
        return sp != null && sp.totalCards == 3599;
      }, description: 'StatsPage totalCards=3599 after Mini delete');
      await _selectTab(0);
      await _takeScreenshot('14-after-delete');

      // Check Essential media isolation
      final essSession = await ReviewSession.open(
        dbPath: _dbPath,
        mediaDirectory: _mediaDir,
        deckId: _essentialDeckId,
      );
      try {
        final audioUri = essSession.mediaStore.resolve('afraid.mp3');
        if (audioUri == null || !File.fromUri(audioUri).existsSync()) {
          throw StateError('Essential audio afraid.mp3 missing after Mini delete');
        }
        final (img1Status, img1Bytes) =
            await _httpGet(essSession.mediaBaseUri!.resolve('/afraid.jpg'));
        final (img2Status, img2Bytes) =
            await _httpGet(essSession.mediaBaseUri!.resolve('/angry.jpg'));
        if (img1Status != HttpStatus.ok ||
            img1Bytes.isEmpty ||
            img2Status != HttpStatus.ok ||
            img2Bytes.isEmpty) {
          throw StateError('Essential images affected: $img1Status/$img2Status');
        }
        return '删除 Mini 并清理 $pruned 个未引用 blob 后，首页仅剩 Essential(牌组=1)，'
            '统计总卡片更新为 3599；Essential afraid.mp3 与 afraid.jpg/angry.jpg(HTTP 200) 完整保留';
      } finally {
        await essSession.close();
      }
    });

    // TC-20c: Check orphan cards/notes/graves after DeckRepository.delete
    await _recordCase('TC-20c', '删卡组：孤立 cards/notes 与 graves 数据一致性检查', () async {
      final db = AnkiDatabase.openFile(_dbPath);
      try {
        final miniCards = await CardRepository(db).getByDeck(_miniDeckId);
        final allNotes = await NoteRepository(db).getAll();
        final allCards = await CardRepository(db).getAll();
        final cardNids = allCards.map((c) => c.nid).toSet();
        final orphanNotes =
            allNotes.where((n) => n.id != null && !cardNids.contains(n.id)).toList();
        final graves = await db.graves();
        if (miniCards.isNotEmpty || orphanNotes.isNotEmpty || graves.isEmpty) {
          throw StateError(
            'DeckRepository.delete 数据不一致：miniCards=${miniCards.length}, '
            'orphanNotes=${orphanNotes.length}, graves=${graves.length}',
          );
        }
        return '无孤立 cards/notes，graves=${graves.length}（含 card/note/deck 墓碑）';
      } finally {
        await db.close();
      }
    });
  }

  Future<void> _writeSnapshotAndFinishPhase1() async {
    final db = AnkiDatabase.openFile(_dbPath);
    late List<int> graduatedIds;
    try {
      final cards = await CardRepository(db).getByDeck(_essentialDeckId);
      graduatedIds = cards
          .where((c) => c.id != null && c.type == 2)
          .map((c) => c.id!)
          .toList();
    } finally {
      await db.close();
    }

    await audioSettings.flush();
    final expectedStats = await _computeExpectedStats();

    await _selectTab(0);
    final dh = await _waitForDeckHome(expectEmpty: false);

    final snapshot = <String, dynamic>{
      'homeReviewedToday': dh.reviewedToday,
      'homeDeckCount': dh.decks
          .where((d) => !(d.deck.name == 'Default' && d.total == 0))
          .length,
      'homeDeckNames': dh.decks
          .where((d) => !(d.deck.name == 'Default' && d.total == 0))
          .map((d) => d.deck.name)
          .toList(),
      'statsTotalReviews': expectedStats.stats.totalReviews,
      'statsDayStreak': expectedStats.stats.dayStreak,
      'statsMastered': expectedStats.stats.mastered,
      'statsReviewDue': expectedStats.reviewDue,
      'statsNewCount': expectedStats.newCount,
      'statsTotalCards': expectedStats.totalCards,
      'graduatedCardIds': graduatedIds,
      'expectedAudioSettings': {
        'autoplayWord': audioSettings.settings.autoplayWord,
        'autoplayExample': audioSettings.settings.autoplayExample,
        'muted': audioSettings.settings.muted,
      },
      'phase1Results': _results.map((r) => r.toJson()).toList(),
      'phase1Bugs': _bugs.map((b) => b.toJson()).toList(),
      'phase1Screenshots': _screenshots,
      'phase1Errors': _capturedErrors.map((e) => e.toJson()).toList(),
    };
    await _snapshotFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(snapshot),
    );
    await _saveReport(completed: false, phase: 1);

    final phase1Done = File('${_docsDir.path}/daily_use_phase1_done.txt');
    await phase1Done.writeAsString('phase1_done');
    _appendLog('[PHASE1] Done, waiting for host cold restart...');
  }

  Future<void> _runPhase2() async {
    final snapshotJson =
        jsonDecode(await _snapshotFile.readAsString()) as Map<String, dynamic>;
    for (final item in (snapshotJson['phase1Results'] as List<dynamic>)) {
      _results.add(_TestCaseResult.fromJson(item as Map<String, dynamic>));
    }
    for (final item in (snapshotJson['phase1Bugs'] as List<dynamic>)) {
      _bugs.add(_BugReport.fromJson(item as Map<String, dynamic>));
    }
    for (final s in (snapshotJson['phase1Screenshots'] as List<dynamic>)) {
      _screenshots.add(s as String);
    }

    // TC-21: Data & review progress preserved after cold restart
    await _recordCase('TC-21', '重启 App 后数据、删卡组状态与复习进度保留', () async {
      await _selectTab(0);
      final dh = await _waitForDeckHome(expectEmpty: false);
      final tab0 = _activeTabRoot(0);
      final homeTexts = _collectTexts(tab0);

      final visibleDecks = dh.decks
          .where((d) => !(d.deck.name == 'Default' && d.total == 0))
          .toList();
      final expDeckNames =
          (snapshotJson['homeDeckNames'] as List<dynamic>).cast<String>();
      final actualDeckNames = visibleDecks.map((d) => d.deck.name).toList();
      if (actualDeckNames.toString() != expDeckNames.toString()) {
        throw StateError('Deck list mismatch after restart: $actualDeckNames vs $expDeckNames');
      }
      final expDone = (snapshotJson['homeReviewedToday'] as num).toInt();
      if (dh.reviewedToday != expDone) {
        throw StateError('reviewedToday mismatch after restart: ${dh.reviewedToday} vs $expDone');
      }
      await _takeScreenshot('15-after-restart-home');

      // Check Stats tab after restart
      await _selectTab(2);
      final tab2 = _activeTabRoot(2);
      await _waitUntil(
        () => _findWidget<StatsPage>(tab2) != null,
        description: 'StatsPage after restart',
      );
      final sp = _findWidget<StatsPage>(tab2)!;
      final expTotalReviews = (snapshotJson['statsTotalReviews'] as num).toInt();
      final expStreak = (snapshotJson['statsDayStreak'] as num).toInt();
      final expTotalCards = (snapshotJson['statsTotalCards'] as num).toInt();
      if (sp.stats.totalReviews != expTotalReviews ||
          sp.stats.dayStreak != expStreak ||
          sp.totalCards != expTotalCards) {
        throw StateError(
          'Stats mismatch after restart: reviews=${sp.stats.totalReviews}/$expTotalReviews, '
          'streak=${sp.stats.dayStreak}/$expStreak, total=${sp.totalCards}/$expTotalCards',
        );
      }

      // Open essential review and confirm graduated cards are NOT in queue
      await _selectTab(0);
      await _tapByText(_essentialDeckName, scope: _activeTabRoot(0));
      final rp = await _waitForTopReviewPage();
      final session = rp.session;
      final reviewEl = _topReviewPageElement();
      final controller = await _waitActiveWebViewController(reviewEl, session);

      final graduatedIds =
          (snapshotJson['graduatedCardIds'] as List<dynamic>).cast<int>();
      final queueIds = session.entries.map((e) => e.card.id).toSet();
      final leaked = graduatedIds.where(queueIds.contains).toList();
      if (leaked.isNotEmpty) {
        throw StateError('Graduated cards reappeared in queue after restart: $leaked');
      }

      await _waitWebViewReady(controller);
      await _tapByKey(const ValueKey('show-answer-button'), scope: reviewEl);
      await _waitUntil(() => session.revealed, description: 'restart review reveal');
      final aSnap = await _waitWebViewReady(
        controller,
        requireImagesLoaded: true,
      );
      await _popTopReviewPage();

      return '冷重启后牌组列表=$actualDeckNames(Mini保持已删)，已完成=$expDone，'
          '统计(连续$expStreak天, 累计复习$expTotalReviews次, 总卡片$expTotalCards)一致；'
          '已毕业卡片(${graduatedIds.length}张)未重现于今日队列，卡片与图片渲染正常(${aSnap['imgs']}) '
          'homeTextsSample=${homeTexts.take(6).toList()}';
    });

    // TC-22: Settings persistence after cold restart
    await _recordCase('TC-22', '我的页：开关切换后重启 App 保持', () async {
      await _selectTab(4);
      final tab4 = _activeTabRoot(4);
      const wordKey = ValueKey('settings-toggle-autoplay-word');
      const exampleKey = ValueKey('settings-toggle-autoplay-example');
      const mutedKey = ValueKey('settings-toggle-muted');

      await _waitUntil(
        () => _findElementByKey(wordKey, tab4) != null,
        description: 'Settings toggles after restart',
      );
      final wordVal = _readToggleValue(wordKey, tab4);
      final exampleVal = _readToggleValue(exampleKey, tab4);
      final mutedVal = _readToggleValue(mutedKey, tab4);
      await _takeScreenshot('16-after-restart-settings');

      final exp =
          snapshotJson['expectedAudioSettings'] as Map<String, dynamic>;
      if (wordVal != exp['autoplayWord'] ||
          exampleVal != exp['autoplayExample'] ||
          mutedVal != exp['muted']) {
        _addBug(
          id: 'BUG-04',
          title: '「我的」页音频开关设置未持久化，重启 App 后全部重置回默认值',
          severity: 'P1',
          steps: '1. 打开「我的」页，将问题侧自动播放关闭、答案侧自动播放开启、静音开启；\n'
              '2. 杀掉 App 进程后冷重启，再次进入「我的」页查看开关状态。',
          expected: '重启后开关应保持重启前状态：word=${exp['autoplayWord']}, '
              'example=${exp['autoplayExample']}, muted=${exp['muted']}。',
          actual: 'AudioSettingsStore 仅在内存中保存状态（未落盘），重启后恢复为默认：'
              'word=$wordVal, example=$exampleVal, muted=$mutedVal。',
        );
        throw StateError(
          '重启后音频开关未保持：期望(word=${exp['autoplayWord']}, example=${exp['autoplayExample']}, muted=${exp['muted']})，'
          '实际(word=$wordVal, example=$exampleVal, muted=$mutedVal)',
        );
      }
      return '重启后开关保持一致：word=$wordVal, example=$exampleVal, muted=$mutedVal';
    });

    await _saveReport(completed: true, phase: 2);
    final allDone = File('${_docsDir.path}/daily_use_all_done.txt');
    await allDone.writeAsString('all_done');
    _appendLog('[PHASE2] ALL_DONE');
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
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
            translationSettingsStore: translationSettings,
            translationService: translationService,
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
            translationSettingsStore: translationSettings,
            translationService: translationService,
          ),
          StatsPageLoader(refreshSignal: storeVersion),
          ImportPage(
            pickFile: _pickNextApkg,
            onImported: () {
              storeVersion.value++;
            },
          ),
          SettingsPage(
            settingsStore: audioSettings,
            showAppBar: false,
            translationSettingsStore: translationSettings,
            translationService: translationService,
          ),
        ],
      ),
    );
  }
}
