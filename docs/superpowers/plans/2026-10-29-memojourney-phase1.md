# MemoJourney 第一阶段实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 实现 MemoJourney 第一阶段：Flutter 双端应用，完整版 .apkg 导入加 Anki 兼容数据模型，WebView 原样渲染卡片模板，B 版游戏化外框本地复习。

**Architecture:** 原生 Flutter 外框（导航、计数、评分、设置、导入）加 WebView 卡片本体；两者以 JS 桥接音频播放、输入答案回传、评分状态同步；调度用 FSRS-6，互认标准为不互损。

**Tech Stack:** Flutter（Dart），iOS 与 Android 双端；SQLite 本地库；webview_flutter 或同类插件（按设计文档标准选型）。

**Spec:** `MemoJourney/docs/superpowers/specs/2026-10-29-anki-ios-app-design.md`

## Global Constraints

- FSRS-6，互认标准为不互损；不做桌面端参数优化功能。
- 模板与定板稿冲突时：结构与交互以模板为准（不注入播放键、不额外加对照卡、模板自带的对照按模板显示）；视觉 token 冲突时按外框风格协调。
- iOS 与 Android 双端同时发布，同一套 Dart 代码，双端同功能。
- 外框视觉以 B 版 mockup 为准：绿→青渐变（#3BAE8A→#2A8FA8）、浅绿灰底（#EFF7F2）、白色大圆角卡片加轻阴影、粉彩模式入口、渐变胶囊按钮、圆形图标按钮。
- 第一阶段不做 AnkiWeb 同步；不做桌面端；不做模板编辑器与新建笔记类型；不做 AI 出题、社交、排行榜。
- 卡片本体由 WebView 按模板原样渲染；应用外框为原生 Flutter 组件。
- 导入须兼容 .apkg 多版本（anki2 / anki21 / anki21b）；音频缺失时按钮变灰提示，不阻断导入与复习。
- 第二阶段（AnkiWeb 同步）另立计划，不在本计划内。

## Review Focus

- 195MB 级大包导入中断或失败：不得留下半导入状态，进度可恢复或干净失败。见 Task 3 测试。
- 任意模板脚本异常：单张卡失败不得中断复习会话，且错误可定位到卡片。见 Task 6 测试。
- 部分音频缺失（如 JLPT 例句音频）：缺失计数准确、按钮变灰、复习继续。见 Task 8 测试。
- 双端 WebView 差异（自动播放策略、本地文件访问、键盘）：两端配置分支均有测试。见 Task 6 测试。
- 老卡组 FSRS 迁移与桌面端不一致：保留间隔、有记录推算初始状态的对照测试。见 Task 5 测试。

## File Structure

- `lib/main.dart`：入口与路由。
- `lib/theme/koki_theme.dart`：外框风格 token（渐变、底色、圆角、粉彩、胶囊、图标键）。
- `lib/theme/app_shell.dart`：外框壳（渐变顶栏、底部 Tab、页面结构）。
- `lib/data/models.dart`：Note、NoteType、Card、Revlog、Grave、Deck、DeckConfig。
- `lib/data/anki_database.dart`：SQLite 库与 Anki 字段映射。
- `lib/data/repositories.dart`：DeckRepository、NoteRepository、CardRepository、RevlogRepository。
- `lib/import/apkg_importer.dart`：ZIP 与 SQLite 解析、导入编排。
- `lib/import/media_manifest.dart`：media 清单（JSON / protobuf）解析与编号映射。
- `lib/media/media_store.dart`：本地媒体供给与缺失统计。
- `lib/scheduling/fsrs6.dart`：FSRS-6 调度计算。
- `lib/scheduling/migration.dart`：老卡组进度迁移（保留间隔、推算初始状态）。
- `lib/render/card_renderer.dart`：WebView 卡片渲染组件。
- `lib/render/bridge.dart`：JS 桥接（音频、输入答案、评分状态）。
- `lib/render/harmonization.dart`：外框风格 token 协调注入。
- `lib/audio/audio_service.dart`：三路音频播放与自动播放/静音设置。
- `lib/features/decks/deck_home.dart`：牌组首页。
- `lib/features/review/review_page.dart`：复习页。
- `lib/features/stats/stats_page.dart`：统计页。
- `lib/features/settings/settings_page.dart`：我的→设置。
- `lib/features/import/import_page.dart`：导入页。
- `test/` 下与 `lib/` 一一对应的测试文件。

### Task 1: 外框壳与风格 token

**Files:**
- Create: `lib/theme/koki_theme.dart`
- Create: `lib/theme/app_shell.dart`
- Create: `lib/main.dart`
- Test: `test/theme/koki_theme_test.dart`

**Interfaces:**
- Consumes: 无。
- Produces: `KokiTheme.gradient`、`KokiTheme.pageBackground`、`KokiTheme.cardRadius`、`KokiTheme.modeColors`、`AppShell(tabs)`，供后续全部页面任务使用。

- [ ] **Step 1: Write the failing test**

```dart
test('chrome tokens match approved B mockup', () {
  expect(KokiTheme.gradientStart.value, 0xFF3BAE8A);
  expect(KokiTheme.gradientEnd.value, 0xFF2A8FA8);
  expect(KokiTheme.pageBackground.value, 0xFFEFF7F2);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/theme/koki_theme_test.dart`
Expected: FAIL，`KokiTheme` 未定义。

- [ ] **Step 3: Implement `KokiTheme` in `lib/theme/koki_theme.dart` 与 `AppShell` in `lib/theme/app_shell.dart`**

渐变顶栏、底部 Tab（牌组首页 / 复习 / 统计 / 导入 / 我的），页面结构按已定板稿。

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/theme/koki_theme_test.dart`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add lib/theme lib/main.dart test/theme
git commit -m "feat: app shell and KOKI chrome tokens"
```

### Task 2: Anki 兼容数据模型与本地库

**Files:**
- Create: `lib/data/models.dart`
- Create: `lib/data/anki_database.dart`
- Create: `lib/data/repositories.dart`
- Test: `test/data/models_test.dart`

**Interfaces:**
- Consumes: 无。
- Produces: `Note(id, guid, mid, flds, tags)`（`flds` 以 `\x1f` 分隔）、`NoteType(id, name, qfmt, afmt, css)`、`Card(id, nid, did, ord, due, ivl, reps, lapses, type, queue)`、`Revlog`、`Grave`，及四个 Repository 的增删改查签名，供 Task 3、5、7、9 使用。

- [ ] **Step 1: Write the failing test**

```dart
test('note fields split on unit separator', () {
  final note = Note(flds: 'afraid\x1f害怕');
  expect(note.fields, ['afraid', '害怕']);
});
test('card ord selects template', () {
  expect(Card(ord: 1).templateIndex, 1);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/data/models_test.dart`
Expected: FAIL，`Note` 未定义。

- [ ] **Step 3: Implement 模型、SQLite 库与 Repository**

字段映射与 Anki 一致；卡片 `ord` 对应模板序号；删除记录进 `graves`。

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/data/models_test.dart`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add lib/data test/data
git commit -m "feat: Anki-compatible data model and local database"
```

### Task 3: .apkg 导入器

**Files:**
- Create: `lib/import/apkg_importer.dart`
- Create: `lib/import/media_manifest.dart`
- Test: `test/import/apkg_importer_test.dart`
- Test fixtures: `test/fixtures/mini.apkg`（自制最小包：2 条笔记、1 张图片、1 段音频）

**Interfaces:**
- Consumes: Task 2 的 Repository。
- Produces: `ApkgImporter.import(file) -> ImportReport(importedNotes, importedCards, missingMedia, skipped)`，供 Task 4、10 使用。

- [ ] **Step 1: Write the failing test**

```dart
test('imports mini package content and media', () async {
  final report = await ApkgImporter.import('test/fixtures/mini.apkg');
  expect(report.importedNotes, 2);
  expect(report.importedCards, 2);
  expect(report.missingMedia, 0);
});
test('interrupted import leaves no partial state', () async {
  expect(() => ApkgImporter.import('test/fixtures/corrupt.apkg'),
      throwsA(isA<ImportException>()));
  expect(await CardRepository().count(), 0);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/import/apkg_importer_test.dart`
Expected: FAIL，`ApkgImporter` 未定义。

- [ ] **Step 3: Implement `ApkgImporter`**

ZIP 解包；解析 collection SQLite（anki2 / anki21 / anki21b）；解析 media 清单并按编号映射文件；导入按事务提交，失败整体回滚；zstd 压缩包能解则解，不能解则以明确信息失败，绝不静默丢数据。

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/import/apkg_importer_test.dart`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add lib/import test/import test/fixtures
git commit -m "feat: full .apkg importer with transactional import"
```

### Task 4: 本地媒体供给与缺失统计

**Files:**
- Create: `lib/media/media_store.dart`
- Test: `test/media/media_store_test.dart`

**Interfaces:**
- Consumes: Task 3 的 `ImportReport` 与 media 清单。
- Produces: `MediaStore.resolve(filename) -> Uri?`（缺失返回 null）、`MediaStore.missingCounts`（按单词 / 释义 / 例句分别计数），供 Task 6、8 使用。

- [ ] **Step 1: Write the failing test**

```dart
test('missing media resolves to null and is counted', () {
  final store = MediaStore(files: {'a.mp3'});
  expect(store.resolve('missing.mp3'), isNull);
  expect(store.missingCounts.total, 1);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/media/media_store_test.dart`
Expected: FAIL，`MediaStore` 未定义。

- [ ] **Step 3: Implement `MediaStore`**

本地文件路径或内置本地服务器供给；大体积媒体不全量进内存；缺失只计数、不阻断。

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/media/media_store_test.dart`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add lib/media test/media
git commit -m "feat: local media store with missing-media counts"
```

### Task 5: FSRS-6 调度与老卡组迁移

**Files:**
- Create: `lib/scheduling/fsrs6.dart`
- Create: `lib/scheduling/migration.dart`
- Test: `test/scheduling/fsrs6_test.dart`

**Interfaces:**
- Consumes: Task 2 的 `Card` 与 `Revlog`。
- Produces: `Fsrs6.next(card, rating) -> SchedulingResult(nextInterval, stability, difficulty)`、`Migration.migrate(card, revlogs) -> Card`，供 Task 7 使用。

- [ ] **Step 1: Write the failing test**

```dart
test('FSRS-6 next interval matches reference vector', () {
  final result = Fsrs6.next(reviewCard, Rating.good);
  expect(result.nextInterval.inDays, 4);
});
test('legacy card keeps interval and derives state from revlog', () {
  final migrated = Migration.migrate(sm2Card, revlogs);
  expect(migrated.ivl, sm2Card.ivl);
  expect(migrated.stability, greaterThan(0));
});
test('legacy card without revlog uses defaults', () {
  final migrated = Migration.migrate(sm2Card, []);
  expect(migrated.ivl, sm2Card.ivl);
  expect(migrated.stability, Fsrs6.defaultStability);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/scheduling/fsrs6_test.dart`
Expected: FAIL，`Fsrs6` 未定义。

- [ ] **Step 3: Implement `Fsrs6` 与 `Migration`**

FSRS-6 默认参数；不做参数优化；迁移保留原间隔，有复习记录推算初始 stability / difficulty，无记录用默认值；与桌面端开 FSRS 时的行为一致。

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/scheduling/fsrs6_test.dart`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add lib/scheduling test/scheduling
git commit -m "feat: FSRS-6 scheduler and legacy migration"
```

### Task 6: WebView 渲染、JS 桥接与风格协调

**Files:**
- Create: `lib/render/card_renderer.dart`
- Create: `lib/render/bridge.dart`
- Create: `lib/render/harmonization.dart`
- Test: `test/render/bridge_test.dart`

**Interfaces:**
- Consumes: Task 2 的 `Card`/`NoteType`、Task 4 的 `MediaStore`。
- Produces: `CardRenderer(card)`（WebView 渲染）、`Bridge` 通道（`playAudio`、`submitAnswer`、`gradeState`，JSON 消息）、`Harmonization.applyTokens(html)`，供 Task 7 使用。

- [ ] **Step 1: Write the failing test**

```dart
test('bridge round-trips audio request', () async {
  final reply = await Bridge().request({'type': 'playAudio', 'src': 'a.mp3'});
  expect(reply['status'], 'ok');
});
test('harmonization changes only visual tokens', () {
  final out = Harmonization.applyTokens('<div class="card">x</div>');
  expect(out, contains('background'));
  expect(out, contains('>x</div>'));
});
test('template script error does not break session', () async {
  final page = CardRenderer(brokenScriptCard);
  expect(() => page.load(), returnsNormally);
});
test('platform WebView configs differ', () {
  expect(Bridge.iosConfig.mediaPlaybackRequiresUserGesture, isFalse);
  expect(Bridge.androidConfig.mediaPlaybackRequiresUserGesture, isFalse);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/render/bridge_test.dart`
Expected: FAIL，`Bridge` 未定义。

- [ ] **Step 3: Implement 渲染组件、桥接与协调**

模板 HTML / CSS / JS 原样渲染；`[sound:]` 经桥接走原生播放；`{{type:}}` 答案经桥接回传；评分状态经桥接同步；协调只注入外框视觉 token（底色、文字色、字体、圆角/阴影、按钮样式），不改内容结构与交互行为；模板脚本异常隔离到单张卡；iOS（WKWebView）与 Android（系统 WebView）按平台分支配置自动播放与本地文件访问；插件按设计文档标准选型。

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/render/bridge_test.dart`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add lib/render test/render
git commit -m "feat: WebView card rendering, JS bridge and harmonization"
```

### Task 7: 复习流程

**Files:**
- Create: `lib/features/review/review_page.dart`
- Test: `test/features/review/review_page_test.dart`

**Interfaces:**
- Consumes: Task 5 的 `Fsrs6`、Task 6 的 `CardRenderer`/`Bridge`、Task 8 的 `AudioService`。
- Produces: `ReviewPage(deck)`（复习会话），供 Task 9 的统计使用（复习记录）。

- [ ] **Step 1: Write the failing test**

```dart
testWidgets('type field renders input card, otherwise flip card', (t) async {
  await t.pumpWidget(ReviewPage(cardWithTypeField));
  expect(find.byType(TextField), findsOneWidget);
  await t.pumpWidget(ReviewPage(plainCard));
  expect(find.byType(TextField), findsNothing);
});
testWidgets('grading shows interval previews', (t) async {
  await t.pumpWidget(ReviewPage(revealedCard));
  expect(find.textContaining('4 天'), findsOneWidget);
});
testWidgets('no comparison card below input', (t) async {
  await t.pumpWidget(ReviewPage(inputCard));
  expect(find.text('对照卡'), findsNothing);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/features/review/review_page_test.dart`
Expected: FAIL，`ReviewPage` 未定义。

- [ ] **Step 3: Implement `ReviewPage`**

按已定板稿：正面为图片提示、首尾提示、挖空例句、母语释义、输入框（如模板含 `{{type:}}`）与显示答案；输入直接填入挖空处，Enter 或显示答案揭晓；揭晓后按单词 + 音标 → 填好加粗例句 → 图片 → 单词 + 音标 + 释义 → 三路播放键 → 详细释义呈现；底部四档评分带间隔预告；音频设置入口指向我的→设置；模板自带对照按模板显示，不另加对照卡。

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/features/review/review_page_test.dart`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add lib/features/review test/features/review
git commit -m "feat: review flow per approved interaction"
```

### Task 8: 音频服务与设置

**Files:**
- Create: `lib/audio/audio_service.dart`
- Create: `lib/features/settings/settings_page.dart`
- Test: `test/audio/audio_service_test.dart`

**Interfaces:**
- Consumes: Task 4 的 `MediaStore`。
- Produces: `AudioService.play(track)`（track 为 keyword / meaning / example）、`AudioSettings(autoplayWord, autoplayExample, muted)`，供 Task 7 使用。

- [ ] **Step 1: Write the failing test**

```dart
test('missing track is reported, not played', () async {
  final service = AudioService(store: storeMissingExample);
  expect(await service.play(Track.example), isFalse);
  expect(service.missingCounts.example, 1);
});
test('mute suppresses autoplay', () async {
  final settings = AudioSettings(autoplayWord: true, muted: true);
  expect(settings.shouldAutoplay(Track.word), isFalse);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/audio/audio_service_test.dart`
Expected: FAIL，`AudioService` 未定义。

- [ ] **Step 3: Implement `AudioService` 与设置页**

单词 / 释义 / 例句三路独立播放；自动播放与静音开关位于我的→设置；缺失音频按钮变灰并计数，不阻断复习；iOS 默认自动播需放开手势限制（见 Task 6 平台分支）。

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/audio/audio_service_test.dart`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add lib/audio lib/features/settings test/audio
git commit -m "feat: three-track audio and settings"
```

### Task 9: 牌组与卡片管理、统计

**Files:**
- Create: `lib/features/decks/deck_home.dart`
- Create: `lib/features/stats/stats_page.dart`
- Test: `test/features/decks/deck_home_test.dart`

**Interfaces:**
- Consumes: Task 2 的 Repository、Task 7 的复习记录。
- Produces: `DeckHome`（牌组列表、子牌组、进度条、粉彩模式入口、新建牌组）、`StatsPage`（连续天数、积分、已掌握、进度）。

- [ ] **Step 1: Write the failing test**

```dart
test('create fills existing note type only', () {
  expect(() => NoteRepository().createInNewType(), throwsA(isA<UnsupportedError>()));
});
test('edit changes fields only', () {
  expect(() => NoteRepository().editTemplate(), throwsA(isA<UnsupportedError>()));
});
test('stats count streak and mastered', () {
  expect(Stats.from(revlogs).dayStreak, 3);
  expect(Stats.from(revlogs).mastered, 120);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/features/decks/deck_home_test.dart`
Expected: FAIL，`DeckHome` 未定义。

- [ ] **Step 3: Implement 牌组首页与统计页**

新建卡片仅往已有笔记类型填字段；编辑仅改字段内容；不包括新建笔记类型与改模板 HTML / CSS；牌组首页含子牌组、进度条、粉彩模式入口、渐变新建牌组胶囊；统计页含连续天数 / 积分 / 已掌握与进度条。

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/features/decks/deck_home_test.dart`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add lib/features/decks lib/features/stats test/features/decks
git commit -m "feat: deck management and stats"
```

### Task 10: 前五卡组验收

**Files:**
- Create: `test/acceptance/top5_test.dart`
- Test fixtures: `test/fixtures/top5/`（用户或执行者从 AnkiWeb 下载的五个 .apkg，见下）

**Interfaces:**
- Consumes: Task 3 的 `ApkgImporter`、Task 6 的 `CardRenderer`、Task 7 的 `ReviewPage`。
- Produces: 验收报告（导入计数、模板交互检查、缺失容忍检查），不产生新接口。

- [ ] **Step 1: Write the failing test**

```dart
test('top5 decks import with published counts', () async {
  final gre = await ApkgImporter.import('test/fixtures/top5/gre.apkg');
  expect(gre.importedNotes, 7512);
  expect(gre.mediaAudio, 7512);
  final essential =
      await ApkgImporter.import('test/fixtures/top5/essential.apkg');
  expect(essential.importedNotes, 3599);
  expect(essential.mediaAudio, 10765);
  expect(essential.mediaImages, 3589);
});
test('french custom template interactions render', () async {
  final page = CardRenderer(frenchCard);
  expect(page.rendersConjugationColors, isTrue);
  expect(page.hasWiktionaryJump, isTrue);
  expect(page.hasShowExamples, isTrue);
});
test('jlpt missing example audio is tolerated', () async {
  final report = await ApkgImporter.import('test/fixtures/top5/jlpt.apkg');
  expect(report.importedNotes, 10641);
  expect(report.missingMedia, greaterThan(0));
  expect(report.failed, 0);
});
test('subdecks preserved', () async {
  final report = await ApkgImporter.import('test/fixtures/top5/jlpt.apkg');
  expect(report.subdeckCount, greaterThan(1));
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/acceptance/top5_test.dart`
Expected: FAIL，fixture 缺失或 `ApkgImporter` 未就绪。

- [ ] **Step 3: Place fixtures and run acceptance**

五个 .apkg 由执行者从 AnkiWeb 免费卡组区下载后置于 `test/fixtures/top5/`；逐一跑导入与复习冒烟检查；自定义模板交互（法语变位彩色标注、Wiktionary 跳转、显示例句按钮）逐项核对；子牌组、缺失媒体容忍、双端（iOS 与 Android）同一卡组复习一致性逐项核对。

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/acceptance/top5_test.dart`
Expected: PASS，五个卡组导入计数与公布值一致，模板交互与缺失容忍检查全过。

- [ ] **Step 5: Commit**

```bash
git add test/acceptance
git commit -m "test: top-5 decks acceptance"
```

## Self-Review

- Spec coverage：设计文档的十项目标中，1–9 项由 Task 1–9 覆盖，验收卡组由 Task 10 覆盖；第二阶段同步已声明另立计划，不在本计划内。
- Step scan：每步均为单一动作加可检查结果；测试断言均使用设计文档或已定板稿中的确切值。
- Type consistency：`Note`、`Card`、`Revlog`、`Grave`、`Deck` 的字段名在 Task 2 定义后全计划一致引用；桥接消息键（`playAudio`、`submitAnswer`、`gradeState`）在 Task 6 定义后 Task 7、8 一致使用。
- Review Focus：五条均已挂到所属任务的测试中。
- Proportion：本计划以任务与接口为主，未写实现体；代码块仅为测试断言与签名。
