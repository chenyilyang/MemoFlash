# MemoJourney 学习卡片翻译功能 Implementation Plan

> **For agentic workers:** Implement task-by-task following strict TDD (write failing test → verify RED → implement minimal clean code → verify GREEN → `flutter analyze`). Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 MemoJourney 复习卡片中实现端侧离线逐句翻译：经 `Harmonization` 协调层在卡片渲染后注入句末翻译按钮与译文容器，通过白名单 JS bridge 回调原生 `google_mlkit_translation` + `google_mlkit_language_id` 完成翻译，并在设置页提供稿 E 新拟态冷灰风的目标语言设置与本地缓存。

**Architecture:**
- **协调层注入（方案 A）**：`Harmonization.applyTokens` 保持纯 CSS（不改模板 DOM 结构，保证与既有测试完全兼容）；`WebViewController` 在 `onPageFinished` 且能力检测通过时，通过 `runJavaScript` 注入 `Harmonization.translationInjectionScript(...)`。脚本用 `Intl.Segmenter`（带特性检测与正则回退）按句切分，仅在句子父节点后追加兄弟节点（按钮 + 译文容器），绝不包裹或改动原句 DOM，排除 `{{type:}}`、`[sound:]`、cloze 未揭示内容与模板交互控件，并以 `MutationObserver` 实现模板重渲染后的幂等重注。
- **JS Bridge 白名单控制**：`Bridge` 仅接受带本次会话随机 `token`、已注册 `sid`、匹配白名单文本、符合长度与频率限制的 `translateRegister` / `translateRequest` 请求，译文通过 `textContent` 安全写回。
- **端侧引擎与语识**：`google_mlkit_translation: ^1.0.3` + `google_mlkit_language_id: ^1.0.3`；源语言优先用卡组/笔记类型/标签元数据推断（含文字脚本冲突校验），缺失或矛盾时使用 ML Kit 语识（阈值 `0.5`，`LanguageIdentifier` 以 `0.01` 阈值返回候选列表）；低于阈值时不猜不译，回推候选供用户确认。
- **设置与缓存**：目标语言以 `TranslateLanguage.values` 为唯一来源，默认设备语言（不支持回退英语），选定后在 Wi-Fi 下预下载模型，首次点击翻译若未就绪则先下载再翻译；译文按 `(sentence, sourceLang, targetLang)` 缓存在独立 SQLite 文件（不碰 `collection.db`）。

**Tech Stack:** Flutter 3.47.8 / Dart ^3.13.7；`google_mlkit_translation: ^1.0.3`、`google_mlkit_language_id: ^1.0.3`；Android minSdk 24 / targetSdk 36 / compileSdk 36；iOS Deployment Target 15.0（SwiftPM）。

**Research Reference:** `/home/hatch/workspace/research_notes/memojourney-card-translation-research-20261210-0453/report.md`（§3、§4 方案 A、§5、§6）。

---

## Global Constraints

- **No local git**: 工作目录为快照同步目录，严禁执行任何 `git` 命令，改动只留本地。
- **Exact plugins only**: 仅引入 `google_mlkit_translation: ^1.0.3` 与 `google_mlkit_language_id: ^1.0.3`；禁止 `google_ml_kit` 总包、`apple_translation`、云端翻译 SDK 或任何客户端 API Key。
- **Do NOT modify**: `lib/scheduling/`（FSRS-6）、`lib/import/`（`.apkg` 导入）、`lib/data/models.dart`、`lib/data/anki_database.dart`（Anki 表结构与 revlog）、`lib/data/repositories.dart`、`lib/render/card_renderer.dart`、以及 `android/app/src/main/res/xml/network_security_config.xml`。
- **Visual tokens (Draft E)**: 严格复用 `AppTheme` token（`canvas`、`surface`、`card`、`ink900`..`ink300`、`primaryButtonBottom`、`primaryButtonText`、`primaryButtonBorder`、`hairline`、`borderSubtle`、`raisedMd`、`raisedSm`、`insetSm`、`panelRadius`、`controlRadius`）；不用 Material `Switch`；`<style data-memojourney-harmonization>` 内不用 `linear-gradient`，不对 `display`/`visibility` 加 `!important`，不针对模板类名或 `span` 设色。
- **Capability gating**: 平台不支持（如 Linux/Windows 桌面、测试环境）、模型管理器或语识不可用时，不注入按钮、不展示原始异常文本、不阻塞正常复习。
- **TMPDIR for tests**: 本机 `/tmp` 为 512MB tmpfs，`top5_test.dart` 解压 `essential.apkg` 时需指定 `TMPDIR` 到大容量目录。

---

## iOS 15.0 / SwiftPM 核查结果与门禁

- **已核查 1.0.3 源码**：`google_mlkit_translation` 1.0.3、`google_mlkit_language_id` 1.0.3、`google_mlkit_commons` 1.0.3 的 `Package.swift` 均声明 `.iOS("15.0")`，依赖 `d-date/google-mlkit-swiftpm` `9.0.3`；本项目 `ios/Runner.xcodeproj/project.pbxproj` 的 `IPHONEOS_DEPLOYMENT_TARGET = 15.0` 与之匹配。
- **Linker Flags**：已按 1.0.3 SwiftPM 要求在 `ios/Flutter/Debug.xcconfig` 与 `ios/Flutter/Release.xcconfig` 追加 `OTHER_LDFLAGS = $(inherited) -ObjC -all_load`。
- **macOS/Xcode 真机门禁（Linux 环境无法直接运行 Xcode）**：在 macOS 上构建 iOS 包前，需从 `d-date/google-mlkit-swiftpm` v9.0.3 下载 `MLKitTranslate_resource.bundle` 并加入 Xcode `Runner` target 的 **Build Phases > Copy Bundle Resources**，且需在 iOS 15.0+ 真机上实测翻译模型下载与离线推理。

---

## 待产品拍板记录（Open Decisions，不替用户擅自决定）

1. **首次点击翻译遇到蜂窝网络时是否弹窗二次确认**：ML Kit 模型单语种约 30MB（一对约 60MB）。设置页选定目标语言时的预下载严格设置 `isWifiRequired: true`；首次点击翻译时当前采用 `isWifiRequired: false` 以满足“首次点翻译时模型未就绪则先下载再翻译”的预期。若需在蜂窝网络下先弹 30MB 流量确认再下载，需接入连接状态检测与产品文案拍板（Android 原生才强制执行 `isWifiRequired`，iOS 不强制）。
2. **语识置信度阈值与中文单码说明**：当前置信度阈值定为 `0.5`（与 ML Kit 默认一致），低于 `0.5` 弹出候选源语言；ML Kit 仅有单一 `zh` 模型不区分简繁，UI 上在选中中文时注明“端侧模型不区分简繁中文”。阈值是否调低/调高及繁简提示文案待产品拍板。
3. **已下载模型管理（查看体积/删除旧模型）**：本次按需求范围只做目标语言选择、Wi-Fi 预下载与按需下载；“模型列表管理与手动清理”是否纳入下一阶段待产品拍板。

---

## File Structure

- Modify: `pubspec.yaml`, `ios/Flutter/Debug.xcconfig`, `ios/Flutter/Release.xcconfig`
- Create: `lib/translation/language_catalog.dart`
- Create: `lib/translation/sentence_sanitizer.dart`
- Create: `lib/translation/translation_backend.dart`
- Create: `lib/translation/source_language_resolver.dart`
- Create: `lib/translation/translation_cache.dart`
- Create: `lib/translation/translation_settings.dart`
- Create: `lib/translation/translation_service.dart`
- Create: `lib/translation/translation_bridge_controller.dart`
- Modify: `lib/render/harmonization.dart`
- Modify: `lib/render/bridge.dart`
- Modify: `lib/features/settings/settings_page.dart`
- Modify: `lib/features/review/review_page.dart`
- Modify: `lib/features/decks/deck_home.dart`
- Modify: `lib/main.dart`
- Tests:
  - `test/translation/language_catalog_test.dart`
  - `test/translation/sentence_sanitizer_test.dart`
  - `test/translation/source_language_resolver_test.dart`
  - `test/translation/translation_cache_test.dart`
  - `test/translation/translation_service_test.dart`
  - `test/translation/translation_bridge_controller_test.dart`
  - Update: `test/render/harmonization_test.dart`, `test/render/bridge_test.dart`, `test/features/settings/settings_page_test.dart`, `test/features/review/review_page_test.dart`

---

## Tasks (TDD)

### Task T1: 依赖与平台配置
- [x] 在 `pubspec.yaml` 添加 `google_mlkit_translation: ^1.0.3` 与 `google_mlkit_language_id: ^1.0.3`
- [x] 运行 `flutter pub get`，核对 `pubspec.lock` 中插件及 `google_mlkit_commons` 均为 `1.0.3`
- [x] 在 `ios/Flutter/Debug.xcconfig` 与 `ios/Flutter/Release.xcconfig` 追加 `OTHER_LDFLAGS = $(inherited) -ObjC -all_load`
- [x] 核查 `android/app/build.gradle.kts`（minSdk 24 / targetSdk 36 / compileSdk 36 满足要求）

### Task T2: 语言目录（`LanguageCatalog`）
- [x] 先写测试 `test/translation/language_catalog_test.dart`（唯一来源 `TranslateLanguage.values`、常用排序、`zh-Hans`/`zh-Hant` 归一化、`resolveDefaultTargetLanguage` 回退英语、显示名完备）
- [x] 运行测试确认 RED
- [x] 实现 `lib/translation/language_catalog.dart`
- [x] 运行测试确认 GREEN

### Task T3: 句子清洗与切分（`SentenceSanitizer`）
- [x] 先写测试 `test/translation/sentence_sanitizer_test.dart`（去 `[sound:]`、HTML 标签与实体、`<input>`/`<button>`/`<script>`/`<style>`、未揭示 cloze 防泄题、已揭示 cloze 展开、长度上限、中英日分句与缩写保护）
- [x] 运行测试确认 RED
- [x] 实现 `lib/translation/sentence_sanitizer.dart`
- [x] 运行测试确认 GREEN

### Task T4: 源语言推断与端侧后端抽象（`SourceLanguageResolver` & `TranslationBackend`）
- [x] 先写测试 `test/translation/source_language_resolver_test.dart`（覆盖 > 元数据 > 语识优先级、脚本冲突校验、`<0.5` 阈值返回候选、`und` 处理）
- [x] 运行测试确认 RED
- [x] 实现 `lib/translation/translation_backend.dart`（懒初始化 `LanguageIdentifier(confidenceThreshold: 0.01)`、`OnDeviceTranslator` LRU 缓存、`OnDeviceTranslatorModelManager`、平台守卫）与 `lib/translation/source_language_resolver.dart`
- [x] 运行测试确认 GREEN

### Task T5: 本地译文缓存（`TranslationCache`）
- [x] 先写测试 `test/translation/translation_cache_test.dart`（命中/未命中、按目标语言和源语言隔离、SQLite 持久化跨关闭重载、不修改 `collection.db`）
- [x] 运行测试确认 RED
- [x] 实现 `lib/translation/translation_cache.dart`
- [x] 运行测试确认 GREEN

### Task T6: 设置存储与翻译服务（`TranslationSettingsStore` & `TranslationService`）
- [x] 先写测试 `test/translation/translation_service_test.dart`（设备语言默认与回退、JSON 持久化、选定后 Wi-Fi 预下载、能力检测降级隐藏、缓存命中免重译、首次按需下载再翻译、同源同目标跳过、低置信度候选确认、未揭示 cloze 防泄题）
- [x] 运行测试确认 RED
- [x] 实现 `lib/translation/translation_settings.dart` 与 `lib/translation/translation_service.dart`
- [x] 运行测试确认 GREEN

### Task T7: Harmonization 注入、JS Bridge 与白名单控制器
- [x] 先在 `test/render/harmonization_test.dart`、`test/render/bridge_test.dart`、`test/translation/translation_bridge_controller_test.dart` 写失败测试
- [x] 运行测试确认 RED
- [x] 更新 `lib/render/harmonization.dart`（加入 `.memo-translate-btn`、`.memo-translation`、`.memo-translate-choice` Draft E CSS tokens；提供 `translationInjectionScript` 与 `applyTranslationPayloadScript`）
- [x] 更新 `lib/render/bridge.dart`（新增 `onTranslateRegister` 与 `onTranslateRequest`）
- [x] 实现 `lib/translation/translation_bridge_controller.dart`（token 校验、sid 白名单、文本核对、限流、过期丢弃）
- [x] 运行测试确认 GREEN

### Task T8: 设置页目标语言 UI（Draft E）
- [x] 先在 `test/features/settings/settings_page_test.dart` 添加 Draft E 翻译设置测试
- [x] 运行测试确认 RED
- [x] 更新 `lib/features/settings/settings_page.dart`（新增“翻译”分组、目标语言行、模型状态提示、`TranslateLanguage.values` 选择弹窗）
- [x] 运行测试确认 GREEN

### Task T9: ReviewPage、Loader 与 MemoJourneyApp 接线
- [x] 先在 `test/features/review/review_page_test.dart` 添加注入、bridge 闭环、切换/翻面/评分清理、无原生底部翻译按钮、不可用隐藏测试
- [x] 运行测试确认 RED
- [x] 更新 `lib/features/review/review_page.dart`、`lib/features/decks/deck_home.dart`、`lib/main.dart`
- [x] 运行全量 `flutter test`（带独立 `TMPDIR`）与 `flutter analyze` 确认全绿
