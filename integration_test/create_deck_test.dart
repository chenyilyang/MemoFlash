// ignore_for_file: avoid_print, deprecated_member_use

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' hide Card;
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/models.dart';
import 'package:memojourney/data/repositories.dart';
import 'package:memojourney/features/decks/deck_home.dart';
import 'package:memojourney/main.dart' show MemoJourneyApp;
import 'package:memojourney/theme/app_shell.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _CreateDeckTestApp());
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

  factory _TestCaseResult.fromJson(Map<String, dynamic> json) =>
      _TestCaseResult(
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

class _CreateDeckTestApp extends StatefulWidget {
  const _CreateDeckTestApp();

  @override
  State<_CreateDeckTestApp> createState() => _CreateDeckTestAppState();
}

class _CreateDeckTestAppState extends State<_CreateDeckTestApp> {
  final Key _appKey = UniqueKey();

  final List<_CapturedError> _capturedErrors = <_CapturedError>[];
  final List<_TestCaseResult> _results = <_TestCaseResult>[];
  final List<_BugReport> _bugs = <_BugReport>[];
  final List<String> _screenshots = <String>[];

  late Directory _docsDir;
  late Directory _memoDir;
  late String _dbPath;
  late File _logFile;
  late File _reportFile;
  late File _snapshotFile;

  @override
  void initState() {
    super.initState();
    _installErrorCapture();
    unawaited(_bootstrapAndRun());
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

  // ---------------------------------------------------------------------------
  // Host handshake helper (screenshots)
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
        final path = '/tmp/create-deck-$name.png';
        _screenshots.add(path);
        _appendLog('[SCREENSHOT] captured $path');
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    _appendLog('[SCREENSHOT] TIMEOUT waiting ack for $name');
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
    Duration interval = const Duration(milliseconds: 150),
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
    Duration interval = const Duration(milliseconds: 150),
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

  List<Element> _findElementsByText(
    String text, {
    bool exact = true,
    Element? start,
  }) {
    final matched = <Element>[];
    for (final el in _allElements(start)) {
      final w = el.widget;
      if (w is Text) {
        final data = w.data ?? w.textSpan?.toPlainText() ?? '';
        if (exact ? data == text : data.contains(text)) {
          matched.add(el);
        }
      }
    }
    return matched;
  }

  Element? _findElementByText(
    String text, {
    bool exact = true,
    Element? start,
  }) {
    final matches = _findElementsByText(text, exact: exact, start: start);
    return matches.isEmpty ? null : matches.first;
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
      Element? parent;
      cur.visitAncestorElements((p) {
        parent = p;
        return false;
      });
      cur = parent;
    }
    return false;
  }

  bool _isButtonEnabledForText(String text, {required Element scope}) {
    final target = _findElementByText(text, exact: true, start: scope);
    if (target == null) {
      throw StateError('Text "$text" not found inside scope');
    }
    Element? cur = target;
    while (cur != null) {
      final w = cur.widget;
      if (w is ButtonStyleButton) {
        return w.onPressed != null;
      }
      if (w is GestureDetector) {
        return w.onTap != null;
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
      _ => throw StateError('Unsupported tab index $index'),
    };
    if (el == null) {
      throw StateError('Tab $index widget not found inside AppShell');
    }
    return el;
  }

  Future<DeckHome> _waitForDeckHome({
    bool? expectEmpty,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    return _waitFor<DeckHome>(
      () {
        final tab0 = _findElement<DeckHomeLoader>(_findElement<AppShell>());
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

  Future<List<Deck>> _dbDecks() async {
    final db = AnkiDatabase.openFile(_dbPath);
    try {
      return await DeckRepository(db).getAll();
    } finally {
      await db.close();
    }
  }

  Future<Element> _openCreateDeckDialog() async {
    final tab0 = _activeTabRoot(0);
    await _tapByText('新建牌组', scope: tab0);
    final dialogEl = await _waitFor<Element>(
      () => _findElement<AlertDialog>(),
      description: 'create deck AlertDialog',
    );
    // Let dialog transition and autofocus keyboard settle.
    await _pumpFrames(5);
    return dialogEl;
  }

  Future<void> _setDialogInput(Element dialogEl, String value) async {
    final tf = _findWidget<TextField>(dialogEl);
    if (tf == null || tf.controller == null) {
      throw StateError('TextField or controller missing inside AlertDialog');
    }
    tf.controller!.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    await _pumpFrames(3);
    final currentText = _findWidget<TextField>(dialogEl)?.controller?.text;
    if (currentText != value) {
      throw StateError(
        'Dialog TextField text was overwritten/reset after frame pump: '
        'expected="$value", actual="$currentText"',
      );
    }
  }

  Future<void> _waitDialogClosed() async {
    await _waitUntil(
      () => _findElement<AlertDialog>() == null,
      description: 'AlertDialog closed',
    );
    await _pumpFrames(4);
  }

  // ---------------------------------------------------------------------------
  // Main test orchestrator
  // ---------------------------------------------------------------------------

  Future<void> _bootstrapAndRun() async {
    _docsDir = await getApplicationDocumentsDirectory();
    _memoDir = Directory('${_docsDir.path}/memojourney');
    _dbPath = '${_memoDir.path}/collection.db';
    _logFile = File('${_docsDir.path}/create_deck.log');
    _reportFile = File('${_docsDir.path}/create_deck_report.json');
    _snapshotFile = File('${_docsDir.path}/create_deck_snapshot.json');

    final phaseFile = File('${_docsDir.path}/create_deck_phase.txt');
    var phase = 1;
    if (await phaseFile.exists()) {
      final raw = (await phaseFile.readAsString()).trim();
      phase = int.tryParse(raw) ?? 1;
    }

    _appendLog('[BOOT] Starting create_deck_test Phase $phase');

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

    // TC-01: Empty state create-deck entry check + create initial deck from empty state
    await _recordCase(
      'TC-01',
      '空状态首页「新建牌组」入口检查及直接新建首个牌组',
      () async {
        await _waitForDeckHome(expectEmpty: true);
        final tab0 = _activeTabRoot(0);
        final texts = _collectTexts(tab0);
        final hasCreateBtn = texts.contains('新建牌组');
        if (!texts.contains('暂无牌组，请先导入')) {
          throw StateError('Expected empty prompt, got texts=$texts');
        }
        if (!hasCreateBtn) {
          throw StateError('Expected create-deck entry in empty state, texts=$texts');
        }
        await _takeScreenshot('01-empty-home');

        final dialogEl = await _openCreateDeckDialog();
        await _setDialogInput(dialogEl, '初始牌组');
        await _tapByText('创建', scope: dialogEl);
        await _waitDialogClosed();

        await _waitForDeckHome(expectEmpty: false);
        await _waitUntil(
          () {
            final t = _collectTexts(_activeTabRoot(0));
            return t.contains('初始牌组') && t.contains('新建牌组');
          },
          description: 'home refreshes from empty state to show initial deck',
        );
        final dbDecks = await _dbDecks();
        if (dbDecks.length != 1 || dbDecks.first.name != '初始牌组') {
          throw StateError('Expected 1 DB deck 初始牌组, got $dbDecks');
        }

        return '空状态同时显示 "暂无牌组，请先导入" 与「新建牌组」入口；'
            '点击入口成功创建首个牌组「初始牌组」(id=${dbDecks.first.id}) 并刷新首页';
      },
    );

    // TC-02: Create deck "测试牌组A" -> dialog, DB persistence, UI list refresh
    await _recordCase(
      'TC-02',
      '新建牌组「测试牌组A」：弹窗输入、确认、落库与首页列表刷新',
      () async {
        final dialogEl = await _openCreateDeckDialog();
        final dialogTexts = _collectTexts(dialogEl);
        final tf = _findWidget<TextField>(dialogEl);
        if (!dialogTexts.contains('新建牌组') ||
            !dialogTexts.contains('取消') ||
            !dialogTexts.contains('创建') ||
            tf == null ||
            tf.decoration?.hintText != '牌组名称') {
          throw StateError(
            'Unexpected dialog structure: texts=$dialogTexts, hint=${tf?.decoration?.hintText}',
          );
        }

        await _setDialogInput(dialogEl, '测试牌组A');
        await _takeScreenshot('02-create-dialog');
        await _tapByText('创建', scope: dialogEl);
        await _waitDialogClosed();

        await _waitUntil(
          () => _collectTexts(_activeTabRoot(0)).contains('测试牌组A'),
          description: '首页刷新出现「测试牌组A」',
        );
        final dh = await _waitForDeckHome(expectEmpty: false);
        final dbDecks = await _dbDecks();
        final matchingDb = dbDecks.where((d) => d.name == '测试牌组A').toList();
        if (matchingDb.length != 1 || matchingDb.first.id == null) {
          throw StateError(
            'Expected exactly 1 DB row for 测试牌组A, got $matchingDb',
          );
        }
        final homeDeckNames = dh.decks.map((d) => d.deck.name).toList();
        if (!homeDeckNames.contains('测试牌组A')) {
          throw StateError(
            'DeckHome.decks missing 测试牌组A: $homeDeckNames',
          );
        }
        await _takeScreenshot('03-after-create-a');

        return '弹窗字段/按钮校验通过；创建后 SQLite 写入 id=${matchingDb.first.id}，'
            '首页列表即时刷新显示「测试牌组A」（当前共 ${dbDecks.length} 个牌组: $homeDeckNames）';
      },
    );

    // TC-03: Empty string and whitespace-only names are blocked with feedback
    await _recordCase(
      'TC-03',
      '空名称与纯空格拦截及明确反馈检查',
      () async {
        final decksBefore = await _dbDecks();
        final countBefore = decksBefore.length;

        // Sub-case A: empty string
        final dialogEmpty = await _openCreateDeckDialog();
        final enabledWhenEmpty = _isButtonEnabledForText('创建', scope: dialogEmpty);
        if (enabledWhenEmpty) {
          throw StateError('Expected 创建 button disabled when input is empty');
        }
        final tfEmpty = _findWidget<TextField>(dialogEmpty);
        tfEmpty?.onSubmitted?.call('');
        await _pumpFrames(3);
        if (_findElement<AlertDialog>() == null) {
          throw StateError('Dialog closed on empty submit instead of showing feedback');
        }
        if (!_collectTexts(dialogEmpty).contains('请输入牌组名称')) {
          throw StateError(
            'Expected empty-name error message, got ${_collectTexts(dialogEmpty)}',
          );
        }
        await _tapByText('取消', scope: dialogEmpty);
        await _waitDialogClosed();
        final afterEmpty = await _dbDecks();
        if (afterEmpty.length != countBefore) {
          throw StateError(
            'Empty name created a deck! before=$countBefore, after=${afterEmpty.length}',
          );
        }

        // Sub-case B: whitespace-only string
        final dialogSpaces = await _openCreateDeckDialog();
        await _setDialogInput(dialogSpaces, '   ');
        final enabledWhenSpaces =
            _isButtonEnabledForText('创建', scope: dialogSpaces);
        if (enabledWhenSpaces) {
          throw StateError('Expected 创建 button disabled for whitespace-only input');
        }
        final tfSpaces = _findWidget<TextField>(dialogSpaces);
        tfSpaces?.onSubmitted?.call('   ');
        await _pumpFrames(3);
        if (_findElement<AlertDialog>() == null) {
          throw StateError('Dialog closed on whitespace submit instead of showing feedback');
        }
        if (!_collectTexts(dialogSpaces).contains('请输入牌组名称')) {
          throw StateError(
            'Expected whitespace error message, got ${_collectTexts(dialogSpaces)}',
          );
        }
        await _tapByText('取消', scope: dialogSpaces);
        await _waitDialogClosed();
        final afterSpaces = await _dbDecks();
        if (afterSpaces.length != countBefore) {
          throw StateError(
            'Whitespace-only name created a deck! before=$countBefore, after=${afterSpaces.length}',
          );
        }

        return '空串与纯空格时「创建」按钮均禁用(empty=$enabledWhenEmpty, spaces=$enabledWhenSpaces)，'
            '键盘提交触发明确提示「请输入牌组名称」且不关弹窗、不写库（DB 保持 $countBefore 条）';
      },
    );

    // TC-04: Duplicate deck name is blocked with clear feedback
    await _recordCase(
      'TC-04',
      '重名创建「测试牌组A」拦截与提示验证',
      () async {
        final beforeAll = await _dbDecks();
        final beforeMatching =
            beforeAll.where((d) => d.name == '测试牌组A').toList();
        if (beforeMatching.length != 1) {
          throw StateError(
            'Precondition failed: expected 1 测试牌组A, got $beforeMatching',
          );
        }

        final dialogDup = await _openCreateDeckDialog();
        await _setDialogInput(dialogDup, '测试牌组A');
        await _tapByText('创建', scope: dialogDup);

        const expectedDupMsg = '牌组「测试牌组A」已存在，请换一个名称';
        await _waitUntil(
          () => _collectTexts(dialogDup).contains(expectedDupMsg),
          description: 'duplicate deck name error prompt',
        );
        if (_findElement<AlertDialog>() == null) {
          throw StateError('Dialog should stay open after duplicate rejection');
        }
        await _takeScreenshot('04-after-duplicate-a');

        final afterExact = await _dbDecks();
        if (afterExact.length != beforeAll.length ||
            afterExact.where((d) => d.name == '测试牌组A').length != 1) {
          throw StateError(
            'Duplicate name wrote to DB! before=${beforeAll.length}, after=${afterExact.length}',
          );
        }

        // Also verify trimmed duplicate ("  测试牌组A  ") is blocked.
        await _setDialogInput(dialogDup, '  测试牌组A  ');
        if (_collectTexts(dialogDup).contains(expectedDupMsg)) {
          throw StateError('Expected error text to clear on edit');
        }
        await _tapByText('创建', scope: dialogDup);
        await _waitUntil(
          () => _collectTexts(dialogDup).contains(expectedDupMsg),
          description: 'trimmed duplicate deck name error prompt',
        );

        await _tapByText('取消', scope: dialogDup);
        await _waitDialogClosed();

        final afterAll = await _dbDecks();
        final afterMatching =
            afterAll.where((d) => d.name == '测试牌组A').toList();
        final tab0 = _activeTabRoot(0);
        final uiMatches = _findElementsByText('测试牌组A', start: tab0).length;
        final dh = await _waitForDeckHome(expectEmpty: false);
        final dhMatching =
            dh.decks.where((d) => d.deck.name == '测试牌组A').length;

        if (afterMatching.length != 1 || uiMatches != 1 || dhMatching != 1) {
          throw StateError(
            'Unexpected count after duplicate guard: '
            'db=${afterMatching.length}, uiMatches=$uiMatches, dhMatching=$dhMatching',
          );
        }

        return '重名「测试牌组A」及带空格「  测试牌组A  」均被拦截：弹窗保持打开并提示「$expectedDupMsg」，'
            'SQLite 未新增记录（DB 与首页均为 1 条「测试牌组A」）';
      },
    );

    // TC-05: Subdeck naming "测试父牌组::测试子牌组"
    await _recordCase(
      'TC-05',
      '子牌组命名「测试父牌组::测试子牌组」创建与树状展开检查',
      () async {
        const subdeckFullName = '测试父牌组::测试子牌组';
        final dialogEl = await _openCreateDeckDialog();
        await _setDialogInput(dialogEl, subdeckFullName);
        await _tapByText('创建', scope: dialogEl);
        await _waitDialogClosed();

        await _waitUntil(
          () => _collectTexts(_activeTabRoot(0)).contains('测试父牌组'),
          description: '首页显示父节点「测试父牌组」',
        );
        final dbDecks = await _dbDecks();
        final created =
            dbDecks.where((d) => d.name == subdeckFullName).toList();
        if (created.length != 1) {
          throw StateError(
            'Expected 1 DB row for $subdeckFullName, got $created',
          );
        }

        final tab0BeforeExpand = _activeTabRoot(0);
        final visibleBeforeExpand = _collectTexts(tab0BeforeExpand);
        final collapsedByDefault = !visibleBeforeExpand.contains('测试子牌组');
        if (!collapsedByDefault) {
          throw StateError(
            'Expected 测试子牌组 collapsed by default, texts=$visibleBeforeExpand',
          );
        }

        await _tapByText('测试父牌组', scope: tab0BeforeExpand);
        await _waitUntil(
          () => _collectTexts(_activeTabRoot(0)).contains('测试子牌组'),
          description: '点击父节点后展开显示「测试子牌组」',
        );
        await _takeScreenshot('05-subdeck-expanded');

        return '支持 `::` 子牌组命名：SQLite 落库 "$subdeckFullName"(id=${created.first.id})，'
            '首页按树形聚合默认折叠展示「测试父牌组」，点击后展开显示「测试子牌组」';
      },
    );

    final finalDecks = await _dbDecks();
    final snapshot = <String, dynamic>{
      'decks': finalDecks
          .map((d) => {'id': d.id, 'name': d.name, 'configId': d.configId})
          .toList(),
      'phase1Results': _results.map((r) => r.toJson()).toList(),
      'phase1Bugs': _bugs.map((b) => b.toJson()).toList(),
      'phase1Screenshots': _screenshots,
      'phase1Errors': _capturedErrors.map((e) => e.toJson()).toList(),
    };
    await _snapshotFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(snapshot),
    );
    await _saveReport(completed: false, phase: 1);

    final phase1Done = File('${_docsDir.path}/create_deck_phase1_done.txt');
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
    final phase1Errors =
        (snapshotJson['phase1Errors'] as List<dynamic>).cast<dynamic>();

    // TC-06: Cold restart persistence check
    await _recordCase(
      'TC-06',
      '杀进程冷重启后新建牌组持久化验证',
      () async {
        final dh = await _waitForDeckHome(expectEmpty: false);
        final actualDbDecks = await _dbDecks();
        final expectedDecks =
            (snapshotJson['decks'] as List<dynamic>).cast<Map<String, dynamic>>();

        final actualSerialized = actualDbDecks
            .map((d) => '${d.id}:${d.name}')
            .toList()
          ..sort();
        final expectedSerialized = expectedDecks
            .map((d) => '${d['id']}:${d['name']}')
            .toList()
          ..sort();
        if (actualSerialized.toString() != expectedSerialized.toString()) {
          throw StateError(
            'SQLite decks mismatch after cold restart: '
            'actual=$actualSerialized vs expected=$expectedSerialized',
          );
        }

        final tab0 = _activeTabRoot(0);
        final homeTexts = _collectTexts(tab0);
        if (!homeTexts.contains('初始牌组') ||
            !homeTexts.contains('测试牌组A') ||
            !homeTexts.contains('测试父牌组')) {
          throw StateError(
            'Home UI missing expected decks after restart: texts=$homeTexts',
          );
        }

        await _tapByText('测试父牌组', scope: tab0);
        await _waitUntil(
          () => _collectTexts(_activeTabRoot(0)).contains('测试子牌组'),
          description: '冷重启后展开「测试父牌组」显示「测试子牌组」',
        );
        await _takeScreenshot('06-after-restart');

        if (_bugs.isNotEmpty) {
          throw StateError('Unexpected bugs recorded: ${_bugs.map((b) => b.toJson()).toList()}');
        }
        if (phase1Errors.isNotEmpty || _capturedErrors.isNotEmpty) {
          throw StateError(
            'Captured runtime errors: phase1=$phase1Errors, phase2=${_capturedErrors.map((e) => e.toJson()).toList()}',
          );
        }

        final deckNames = dh.decks.map((d) => d.deck.name).toList();
        return '杀进程冷重启后 SQLite 全部 ${actualDbDecks.length} 条记录完全一致'
            '（$expectedSerialized）；首页正常渲染 $deckNames 且子牌组可展开，无未捕获异常';
      },
    );

    await _saveReport(completed: true, phase: 2);
    final allDone = File('${_docsDir.path}/create_deck_all_done.txt');
    await allDone.writeAsString('all_done');
    _appendLog('[PHASE2] ALL_DONE');
  }

  @override
  Widget build(BuildContext context) {
    return MemoJourneyApp(key: _appKey);
  }
}
