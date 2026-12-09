# MemoJourney 界面重设计 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把 MemoJourney 原生 chrome 从 KOKI 渐变风格换成 editorial-greeting 方向（白底、tonal 面板、深青数据色），模板视觉强统一，并给交互加上反馈型动画（含卡片左右飞入飞出），行为与模板渲染边界全部不动。

**Architecture:** 先换 tokens（一次改名迁移），再按屏迁移 chrome；harmonization 换 token 并对通用控件加 !important（留意义承载样式口子）；动画只包 Flutter 侧容器，不碰模板 DOM 与 WebView 内部。

**Tech Stack:** Flutter 3.47.8 / Dart 3.13.7，现有 widget 测试体系，无新增依赖。

**Spec:** `MemoJourney/docs/superpowers/specs/2026-10-29-anki-ios-app-design.md`（视觉风格节，本计划实施后同步修订）＋ 2026-11-03 聊天提案（editorial-greeting 方向、tokens、问候主场、队列条、分段式评分）＋原型 artifact（`memojourney-yuan-xing-ux-wen-dang`，仅作视觉参照，不含任何待落地的“我的”新功能）。

## Global Constraints

- No local git: implementers NEVER run git; work in place at `MemoJourney/`; no commits, no pushes (push is a separate user decision per R8).
- Template precedence is unchanged: card bodies stay template-rendered; harmonization is exactly one `<style data-memojourney-harmonization>` block, CSS only, no DOM rewrite, no field reorder/hide, no JS injection, no injected playback keys, no app-added comparison card.
- Strong-unification carve-out: `!important` rules target ONLY generic element selectors (`button`, `input`, `select`, `textarea`) and app-owned classes (`.memo-sound`, `.memo-type`, `.cloze`, `.memo-type-*`); never target template-specific classes, never override colors on template spans (French conjugation coloring keeps its meaning), never touch `display`/`visibility`.
- Animations are feedback-only: press, tab switch affordance, expand/collapse, card flip reveal, card switch slide. No entrance animations. Every animation respects `MediaQuery.disableAnimations` (reduce motion → instant swap, zero duration).
- No new dependencies. No font asset bundling: Instrument Sans has no CJK glyphs, so Chinese UI renders in the system font either way; use the Flutter default font stack and `FontFeature.tabularFigures` for numeric text.
- The five “我的” prototype features (dark mode, Wi-Fi auto-sync, local backup, daily new/review caps, points) are DEFERRED to phase 2 and are NOT in this plan. Sync stays a separate phase-2 plan.
- Linux/Windows overlay WebView cannot be moved by a Flutter transform: the card slide applies to the Flutter card frame; on overlay platforms the native window repositions at animation end (device gate, see Task R8).
- Every task ends with: `flutter test` full suite green (baseline 145/145 at da9ebcc, plus new tests) and `flutter analyze` clean.

## Review Focus

- `!important` unification breaks a French template's conjugation colors or the cloze/type-answer mapping → Task R7 pins it with a French-fixture test (conjugation spans keep their colors; cloze/type mapping unchanged).
- Card slide races the grading guard: a second grade tapped mid-slide must not double-grade or skip a card → Task R8 pins it (grade during transition is ignored by the existing in-flight guard; exactly one card advances).
- Slide transform on Linux/Windows overlay WebView does not move the native window → Task R8 falls back to instant swap on overlay platforms and leaves a device gate for the user.
- Token rename leaves a stale `KokiTheme`/gradient call site → Task R9 pins it (analyze clean + grep for `KokiTheme`, `gradientStart`, `gradientEnd` returns nothing).
- Reduce-motion users still get motion because an animation ignores `disableAnimations` → Task R8 pins it (with `disableAnimations: true`, card switch completes instantly with no transition frames).

## File Structure

- Modify: `lib/theme/koki_theme.dart` → rewritten and renamed in place to `lib/theme/app_theme.dart` with class `AppTheme` (Task R1 migrates every import in the same task).
- Modify: `lib/theme/app_shell.dart` (flat top bar, 5-tab bottom nav kept).
- Modify: `lib/features/decks/deck_home.dart` (greeting, 2×2 tiles, due-queue track, 63px rows, animated expand).
- Modify: `lib/features/review/review_page.dart` (segmented grading, slide transition; card body untouched).
- Modify: `lib/features/stats/stats_page.dart` (regular-weight figures, one main chart hue).
- Modify: `lib/features/import/import_page.dart` (label-above-field, 40px controls).
- Modify: `lib/features/settings/settings_page.dart` (label-above-panel on phone, switches right; audio settings only, no new features).
- Modify: `lib/render/harmonization.dart` (new tokens + `!important` generic-control rules + carve-out).
- Tests: mirror files under `test/theme/`, `test/features/…/`, `test/render/harmonization_test.dart`.
- Docs: `MemoJourney/docs/superpowers/specs/2026-10-29-anki-ios-app-design.md` visual-style section (Task R9).

## Tokens (single source of truth, from the dealt editorial-greeting sheet)

- Ground `#FFFFFF`, tonal panel `#F9F9F9` tinted one step toward sage (`#F3F7F4`), ink `#1F201D`, muted `#636361`, accent deep teal `#1B6E66` (data only), positive `#2E7D32`, negative `#B42318`, border `#EAEAEA`, card radius 22, controls full pill, gap 16, card padding 20, no shadow at rest, no gradient anywhere.
- Type scale: 12 / 14 / 16 / 24 / 32; figures regular weight, tabular figures; greeting 24–28px on phone; sentence case; no tracked uppercase labels.

---

### Task R1: Theme tokens + shell

**Files:**
- Modify: `lib/theme/koki_theme.dart` → `lib/theme/app_theme.dart` (class `AppTheme`, tokens above; delete the old file in the same task)
- Modify: every file importing `koki_theme.dart` (shell, deck home, review, stats, import, settings, harmonization, and their tests)
- Modify: `lib/theme/app_shell.dart` (AppBar: flat chrome tint, no gradient, title = tab label; NavigationBar kept white, 5 destinations unchanged)
- Test: `test/theme/app_theme_test.dart`, `test/theme/app_shell_test.dart`

**Interfaces:**
- Consumes: nothing (first task).
- Produces: `AppTheme` with static consts `ground`, `tonalPanel`, `ink`, `muted`, `accent`, `positive`, `negative`, `border`, `cardRadius` (22.0), `controlRadius` (pill), `gap`, `cardPadding`; `AppShell` with the same 5-tab API (`tabs`, `reviewHostVisible`).

- [ ] **Step 1: Write the failing test**

```dart
// test/theme/app_theme_test.dart
test('tokens match the dealt sheet', () {
  expect(AppTheme.ground, const Color(0xFFFFFFFF));
  expect(AppTheme.accent, const Color(0xFF1B6E66));
  expect(AppTheme.cardRadius, 22.0);
});
test('no gradient survives in the shell', () {
  await tester.pumpWidget(const AppShell(tabs: [...]));
  expect(find.byType(Gradient), findsNothing);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/theme/app_theme_test.dart test/theme/app_shell_test.dart`
Expected: FAIL (AppTheme undefined, gradient still present)

- [ ] **Step 3: Implement `AppTheme` in `lib/theme/app_theme.dart`, migrate all imports, flatten the AppBar**

Keep `AppShell`'s constructor, tab order, and `reviewHostVisible` behavior byte-identical; only the AppBar decoration changes (flat tint, no gradient).

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/theme/`
Expected: PASS; then `flutter test` full suite green, `flutter analyze` clean.

---

### Task R2: Deck home (greeting + tiles + queue track + rows)

**Files:**
- Modify: `lib/features/decks/deck_home.dart`
- Test: `test/features/decks/deck_home_test.dart`

**Interfaces:**
- Consumes: `AppTheme` from Task R1.
- Produces: deck home widget with unchanged hierarchy behavior (parents collapsed by default, chevron toggle, parent 复习 button only when own cards > 0, empty Default hidden).

- [ ] **Step 1: Write the failing test**

```dart
testWidgets('greeting names today\'s due count', (tester) async {
  await tester.pumpWidget(deckHomeWithDue(42));
  expect(find.textContaining('42'), findsWidgets);
  expect(find.text('早上好'), findsOneWidget);
});
testWidgets('queue track shows reviewed and remaining', (tester) async {
  await tester.pumpWidget(deckHomeWithQueue(reviewed: 26, total: 68));
  expect(find.text('26'), findsOneWidget);
  expect(find.text('42'), findsOneWidget);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/features/decks/deck_home_test.dart`
Expected: FAIL (no greeting, no queue track)

- [ ] **Step 3: Implement the home layout in `deck_home.dart`**

Greeting h1 (24–28px, regular weight) with today's due count from the store and the date in a grey line below (no emoji, no tracked eyebrow); 2×2 count tiles (regular-weight tabular figures, no deltas, no icon circles); due-queue track (true ratio, both ends labelled: reviewed / remaining); deck rows 63px with 8px gaps; hierarchy, folding, and the create-deck entry keep their behavior, restyled flat (no gradient capsule, no shadow).

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/features/decks/deck_home_test.dart`
Expected: PASS; then full suite green, analyze clean.

---

### Task R3: Review screen chrome (segmented grading; card body untouched)

**Files:**
- Modify: `lib/features/review/review_page.dart` (grading bar + surrounding chrome only)
- Test: `test/features/review/review_page_test.dart`

**Interfaces:**
- Consumes: `AppTheme` from Task R1.
- Produces: grading bar as one segmented control (4 equal segments, one height, selected = near-black fill); the card-body widget and `session.grade` flow unchanged.

- [ ] **Step 1: Write the failing test**

```dart
testWidgets('grading is one segmented control', (tester) async {
  await tester.pumpWidget(reviewPageWithAnswerShown());
  final segments = find.byType(SegmentedButton<Rating>);
  expect(segments, findsOneWidget);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/features/review/review_page_test.dart`
Expected: FAIL (grading is still separate buttons)

- [ ] **Step 3: Implement the segmented grading bar in `review_page.dart`**

Replace the grading buttons with one `SegmentedButton` (or an equivalent equal-segment row): 4 segments （重来/困难/良好/容易）, selected segment near-black fill with white label, unselected neutral; disabled while a grade is in flight (existing guard untouched); the double-grade guard, Again contract, and session advance path are unchanged; do not touch the `_WebViewHost` card body or the renderer.

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/features/review/review_page_test.dart`
Expected: PASS; then full suite green, analyze clean.

---

### Task R4: Stats screen

**Files:**
- Modify: `lib/features/stats/stats_page.dart`
- Test: `test/features/stats/stats_page_test.dart`

**Interfaces:**
- Consumes: `AppTheme` from Task R1.
- Produces: stats screen with regular-weight tabular figures and at most one chart carrying the accent hue.

- [ ] **Step 1: Write the failing test**

```dart
testWidgets('figures are regular weight, zero prints as zero', (tester) async {
  await tester.pumpWidget(statsPageWithZeroWeek());
  expect(find.text('0'), findsWidgets);
  final style = tester.widget<Text>(find.text('0').first).style!;
  expect(style.fontWeight, FontWeight.w400);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/features/stats/stats_page_test.dart`
Expected: FAIL (tiles/bold figures still present)

- [ ] **Step 3: Implement the stats layout in `stats_page.dart`**

Streak/points/mastered become bare figures (no icon-circle tiles, no gradient); missing values print as a grey dash, real zeros print as zeros; at most one chart, single series, accent `#1B6E66` on the main data element only, no rainbow, no sparkline tiles.

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/features/stats/stats_page_test.dart`
Expected: PASS; then full suite green, analyze clean.

---

### Task R5: Import screen

**Files:**
- Modify: `lib/features/import/import_page.dart`
- Test: `test/features/import/import_page_test.dart`

**Interfaces:**
- Consumes: `AppTheme` from Task R1.
- Produces: import form with label-above-field layout and one control height per context; importer behavior unchanged.

- [ ] **Step 1: Write the failing test**

```dart
testWidgets('controls share one height', (tester) async {
  await tester.pumpWidget(importPage());
  final heights = findControls().map((e) => e.size.height).toSet();
  expect(heights, hasLength(1));
  expect(heights.single, 40.0);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/features/import/import_page_test.dart`
Expected: FAIL (mixed control heights)

- [ ] **Step 3: Implement the import form layout in `import_page.dart`**

Labels above fields (14px, 500 weight, 8–10px gap), inputs 40px with 1px border and 10px radius, 16px between fields; file-pick, deck-select, and submit keep their behavior and copy; no new import options.

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/features/import/import_page_test.dart`
Expected: PASS; then full suite green, analyze clean.

---

### Task R6: Settings screen (audio only)

**Files:**
- Modify: `lib/features/settings/settings_page.dart`
- Test: `test/features/settings/settings_page_test.dart`

**Interfaces:**
- Consumes: `AppTheme` from Task R1.
- Produces: settings screen with label-above-panel stacking on phone and toggles right-aligned; the three audio switches and the missing-audio line unchanged.

- [ ] **Step 1: Write the failing test**

```dart
testWidgets('audio switches still present, no new settings', (tester) async {
  await tester.pumpWidget(settingsPage());
  expect(find.text('问题侧自动播放'), findsOneWidget);
  expect(find.text('答案侧自动播放'), findsOneWidget);
  expect(find.text('静音'), findsOneWidget);
  expect(find.text('深色模式'), findsNothing);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/features/settings/settings_page_test.dart`
Expected: FAIL (gradient card + old layout still present)

- [ ] **Step 3: Implement the settings layout in `settings_page.dart`**

Section label (16/500 title + 14px grey description) above a flat `#FAFAFA`-family panel (16px radius, 16px padding, no border, no shadow); switch rows with the toggle right-aligned; keep `showAppBar`, `missingCounts`, and the store wiring identical; add NO new settings (no dark mode, no sync, no backup, no caps, no points).

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/features/settings/settings_page_test.dart`
Expected: PASS; then full suite green, analyze clean.

---

### Task R7: Harmonization re-token + strong unification (carve-out)

**Files:**
- Modify: `lib/render/harmonization.dart`
- Test: `test/render/harmonization_test.dart`

**Interfaces:**
- Consumes: `AppTheme` from Task R1.
- Produces: `Harmonization.applyTokens` output with exactly one `<style data-memojourney-harmonization>` block, new tokens, and `!important` generic-control rules inside the carve-out.

- [ ] **Step 1: Write the failing test**

```dart
test('new tokens and important generic controls', () {
  final out = Harmonization.applyTokens('<html><head></head><body class="card">x</body></html>');
  expect(out, contains('#1b6e66'));
  expect(out, contains('button{'));
  expect(out, contains('!important'));
  expect(out, contains('linear-gradient('), isFalse);
});
test('french conjugation spans keep their colors', () {
  const html = '<html><head><style>.conj{color:#c00000;}</style></head>'
      '<body class="card"><span class="conj">parle</span></body></html>';
  final out = Harmonization.applyTokens(html);
  expect(out, contains('.conj{color:#c00000;}'));
});
test('structure untouched', () {
  final out = Harmonization.applyTokens(inputHtml);
  expect(out.replaceAll(harmonizationBlock(out), ''), inputHtml);
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/render/harmonization_test.dart`
Expected: FAIL (old gradient tokens, no `!important`)

- [ ] **Step 3: Implement the new harmonization block in `harmonization.dart`**

Body background = tonal panel, card white, ink `#1F201D`, font stack unchanged (system + CJK), radius 22, no shadow; generic rules `button, input, select, textarea` get background/border/radius/color with `!important` (flat near-black primary for buttons, 1px border + white fill for inputs); app-owned classes (`.memo-sound` 36px round, `.memo-type` full-width input, `.cloze` bold + accent) keep their Task 14 layout rules, re-tokened; do NOT add selectors for template classes, do NOT override span colors, do NOT touch `display`/`visibility`; injection point logic (after `</head>`, else after `<body>`, else prepend) unchanged; Task 14's layout rules (640px column, image rules, comparison stacking) preserved.

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/render/harmonization_test.dart`
Expected: PASS; then French top-5 acceptance (existing fixture test) green, full suite green, analyze clean.

---

### Task R8: Feedback animations + card fly-in/fly-out

**Files:**
- Modify: `lib/features/review/review_page.dart` (card switch transition)
- Modify: `lib/features/decks/deck_home.dart` (expand/collapse animation)
- Test: `test/features/review/review_page_test.dart`, `test/features/decks/deck_home_test.dart`

**Interfaces:**
- Consumes: segmented grading from Task R3, deck rows from Task R2.
- Produces: card switch = slide out left + slide in from right (~300ms, `Curves.easeOut`); deck expand = animated size + chevron rotation; all motion gated by `MediaQuery.disableAnimations`.

- [ ] **Step 1: Write the failing test**

```dart
testWidgets('card switch slides left-right', (tester) async {
  await tester.pumpWidget(reviewPageTwoCards());
  await tester.tap(find.text('良好'));
  await tester.pump(const Duration(milliseconds: 150));
  expect(find.byType(SlideTransition), findsWidgets);
  await tester.pumpAndSettle();
  expect(find.text('card-2'), findsOneWidget);
});
testWidgets('reduce motion swaps instantly', (tester) async {
  await tester.pumpWidget(MediaQuery(
    data: const MediaQueryData(disableAnimations: true),
    child: reviewPageTwoCards(),
  ));
  await tester.tap(find.text('良好'));
  await tester.pump();
  expect(find.text('card-2'), findsOneWidget);
});
testWidgets('grade mid-slide does not double-grade', (tester) async {
  await tester.pumpWidget(reviewPageTwoCards());
  await tester.tap(find.text('良好'));
  await tester.tap(find.text('良好'));
  await tester.pumpAndSettle();
  expect(sessionGrades, hasLength(1));
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/features/review/review_page_test.dart test/features/decks/deck_home_test.dart`
Expected: FAIL (no SlideTransition, no instant-swap path)

- [ ] **Step 3: Implement the transitions**

Review: wrap the card area in an `AnimatedSwitcher` keyed by the current card id, transition = `SlideTransition` (outgoing slides left out, incoming slides in from right, ~300ms); when `MediaQuery.disableAnimations` is true, use a zero-duration transition (instant swap); on Linux/Windows overlay platforms, use the instant swap as well (the native window cannot follow a Flutter transform — it repositions at animation end); the grade in-flight guard stays the single protection against double-grading, and the transition never advances the session by itself (advance still comes only from `session.grade`).
Deck home: parent expand/collapse uses `AnimatedSize` (or `SizeTransition`) + a rotating chevron (`AnimatedRotation`, ~200ms); the fold state logic itself is unchanged.
No entrance animations anywhere; no animation on tab switch beyond the native NavigationBar ink; no new animation controllers that outlive their widget (dispose in `dispose()`).

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/features/review/ test/features/decks/`
Expected: PASS; then full suite green, analyze clean. Device gate (user, Android): card slide looks smooth on a real device and the next card renders fully after the slide; Linux review stays broken for the known webkit2gtk reason, unrelated to this task.

---

### Task R9: Spec update + leftover sweep + final review

**Files:**
- Modify: `MemoJourney/docs/superpowers/specs/2026-10-29-anki-ios-app-design.md` (visual-style section → editorial-greeting tokens, greeting home, segmented grading, harmonization carve-out, feedback animations; KOKI/version-B language retired)
- Modify: none in code unless the sweep finds leftovers
- Test: none new; full suite + analyze

**Interfaces:**
- Consumes: all of Tasks R1–R8.
- Produces: spec matching the shipped UI; zero references to `KokiTheme`, `gradientStart`, `gradientEnd`, or `linear-gradient` in `lib/` and `test/`.

- [ ] **Step 1: Sweep for leftovers**

Run: `grep -rn "KokiTheme\|gradientStart\|gradientEnd\|linear-gradient" MemoJourney/lib MemoJourney/test`
Expected: no matches (before the sweep, matches exist only if a task missed a site — fix in the owning task's style, not here).

- [ ] **Step 2: Update the spec's visual-style section**

Record: tokens table, per-screen changes, the harmonization carve-out rule, the animation rules (feedback-only, reduce-motion, overlay-platform fallback), and the explicit non-goals (the five deferred phase-2 features; no dark mode; no sync; no backup; no caps; no points).

- [ ] **Step 3: Full verification**

Run: `flutter test` (expect all green), `flutter analyze` (expect clean).
Expected: PASS. Then a whole-branch final review (fresh reviewer: spec compliance + code quality) per SDD; push only on the user's separate decision.

---

## Self-Review

- **Spec coverage:** tokens (R1), home (R2), review chrome (R3), stats (R4), import (R5), settings (R6), harmonization + strong unification (R7), animations + card slide (R8), spec + sweep (R9). The five deferred features are explicitly excluded in Global Constraints and Task R6's test. Fonts: no bundling, justified by the CJK-glyph fact in Global Constraints.
- **Step scan:** each step names one test or one code change with exact values; no step says "handle edge cases".
- **Type consistency:** `AppTheme` static consts are named once in R1 and reused by later tasks by name; `session.grade` and the in-flight guard are referenced, never redefined.
- **Review Focus:** all five lines have owning-task tests (R7 French test, R8 race + reduce-motion + overlay fallback, R9 grep sweep, R8 reduce-motion test).
- **Proportion:** the plan is shorter than the code it changes (9 tasks, no function bodies transcribed).
