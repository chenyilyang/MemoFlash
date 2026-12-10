import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import '../../audio/audio_service.dart';
import '../../media/media_store.dart';
import '../../theme/app_theme.dart';
import '../../translation/language_catalog.dart';
import '../../translation/translation_service.dart';
import '../../translation/translation_settings.dart';

/// Audio and translation settings page, reached from 我的→设置 and
/// from the review page's settings entry (Task 7's `onAudioSettingsTap`).
/// Native chrome only: it edits [AudioSettingsStore] and
/// [TranslationSettingsStore]; it never touches card templates or adds
/// playback keys.
///
/// When [missingCounts] is given (scoped to the session/deck being
/// reported — Task 4 counts are cumulative per store lifetime, so a
/// shared store's totals must never be shown here as one deck's),
/// a missing-audio summary line is shown above the switches.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settingsStore,
    this.missingCounts,
    this.showAppBar = true,
    this.translationSettingsStore,
    this.translationService,
  });

  final AudioSettingsStore settingsStore;
  final MissingMediaCounts? missingCounts;

  /// Whether this page renders its own AppBar. False when embedded
  /// as an AppShell tab (the shell already renders the
  /// tab bar); true (default) for pushed routes, where back
  /// navigation needs this page's own bar.
  final bool showAppBar;

  final TranslationSettingsStore? translationSettingsStore;
  final TranslationService? translationService;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  @override
  void initState() {
    super.initState();
    final service = widget.translationService;
    if (service != null) {
      if (!service.availabilityChecked) {
        unawaited(service.ensureAvailabilityChecked());
      } else if (service.isAvailable) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(service.refreshDownloadedModels());
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final translationStore = widget.translationSettingsStore;
    final translationService = widget.translationService;
    final listenables = <Listenable>[
      widget.settingsStore,
      ?translationStore,
      ?translationService,
    ];

    return Scaffold(
      backgroundColor: AppTheme.canvas,
      appBar: widget.showAppBar
          // Top-bar exception (2026-11-03): raised above the
          // content below.
          ? AppBar(
              title: const Text('设置'),
              backgroundColor: AppTheme.surface,
              foregroundColor: AppTheme.ink900,
              elevation: 4.0,
            )
          : null,
      body: ListenableBuilder(
        listenable: Listenable.merge(listenables),
        builder: (context, _) {
          final settings = widget.settingsStore.settings;
          final counts = widget.missingCounts;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                '音频',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  color: AppTheme.ink900,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                '问题侧、答案侧自动播放与静音',
                style: TextStyle(fontSize: 14, color: AppTheme.ink500),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppTheme.card,
                  borderRadius: BorderRadius.circular(AppTheme.panelRadius),
                  border: const Border.fromBorderSide(
                    BorderSide(color: AppTheme.hairline),
                  ),
                  boxShadow: AppTheme.raisedMd,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (counts != null) ...[
                      _MissingAudioLine(counts: counts),
                      const SizedBox(height: 14),
                    ],
                    _SettingsToggleRow(
                      toggleKey: const ValueKey('settings-toggle-autoplay-word'),
                      title: '问题侧自动播放',
                      subtitle: '显示卡片时自动播放问题侧音频',
                      value: settings.autoplayWord,
                      onChanged: (value) => widget.settingsStore.update(
                        settings.copyWith(autoplayWord: value),
                      ),
                    ),
                    const _SettingDivider(),
                    _SettingsToggleRow(
                      toggleKey:
                          const ValueKey('settings-toggle-autoplay-example'),
                      title: '答案侧自动播放',
                      subtitle: '显示答案时自动播放答案侧音频',
                      value: settings.autoplayExample,
                      onChanged: (value) => widget.settingsStore.update(
                        settings.copyWith(autoplayExample: value),
                      ),
                    ),
                    const _SettingDivider(),
                    _SettingsToggleRow(
                      toggleKey: const ValueKey('settings-toggle-muted'),
                      title: '静音',
                      subtitle: '关闭自动播放，手动点按仍可播放',
                      value: settings.muted,
                      onChanged: (value) => widget.settingsStore.update(
                        settings.copyWith(muted: value),
                      ),
                    ),
                  ],
                ),
              ),
              if (translationStore != null) ...[
                const SizedBox(height: 22),
                const Text(
                  '翻译',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                    color: AppTheme.ink900,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  '离线端侧翻译目标语言与模型状态',
                  style: TextStyle(fontSize: 14, color: AppTheme.ink500),
                ),
                const SizedBox(height: 12),
                _TranslationSettingsPanel(
                  settingsStore: translationStore,
                  translationService: translationService,
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _TranslationSettingsPanel extends StatelessWidget {
  const _TranslationSettingsPanel({
    required this.settingsStore,
    this.translationService,
  });

  final TranslationSettingsStore settingsStore;
  final TranslationService? translationService;

  String _statusText() {
    final service = translationService;
    if (service == null) {
      return '端侧离线翻译 · 译文缓存在本机';
    }
    if (service.availabilityChecked && !service.isAvailable) {
      return '当前设备暂不支持端侧翻译';
    }
    if (service.isDownloadingTargetModel) {
      return '正在 Wi-Fi 下预下载模型…';
    }
    return service.statusMessage ?? '端侧离线翻译 · 译文缓存在本机';
  }

  Future<void> _pickLanguage(BuildContext context) async {
    final selected = await showModalBottomSheet<TranslateLanguage>(
      context: context,
      backgroundColor: AppTheme.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.cardRadius),
        ),
      ),
      builder: (_) => _TargetLanguagePickerSheet(
        current: settingsStore.settings.targetLanguage,
      ),
    );
    if (selected == null) return;
    final service = translationService;
    if (service != null) {
      await service.selectAndPredownloadTargetLanguage(selected);
    } else {
      await settingsStore.selectTargetLanguage(selected);
    }
  }

  void _openModelsPage(BuildContext context) {
    final service = translationService;
    if (service == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TranslationModelsPage(
          translationService: service,
          settingsStore: settingsStore,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = settingsStore.settings.targetLanguage;
    final note = LanguageCatalog.languageNote(current);
    final unavailable = translationService != null &&
        translationService!.availabilityChecked &&
        !translationService!.isAvailable;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(AppTheme.panelRadius),
        border: const Border.fromBorderSide(
          BorderSide(color: AppTheme.hairline),
        ),
        boxShadow: AppTheme.raisedMd,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _InsetNoticeLine(text: _statusText()),
          const SizedBox(height: 14),
          GestureDetector(
            key: const ValueKey('settings-target-language-row'),
            behavior: HitTestBehavior.opaque,
            onTap: unavailable ? null : () => _pickLanguage(context),
            child: Opacity(
              opacity: unavailable ? 0.55 : 1.0,
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '目标语言',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.ink900,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          note ?? '选定后在 Wi-Fi 下预下载离线模型',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.ink500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.surface,
                      borderRadius:
                          BorderRadius.circular(AppTheme.controlRadius),
                      border: Border.all(color: AppTheme.hairline),
                      boxShadow: AppTheme.raisedSm,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 150),
                          child: Text(
                            LanguageCatalog.displayName(current),
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.ink900,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(
                          Icons.chevron_right,
                          size: 16,
                          color: AppTheme.ink500,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (translationService != null && !unavailable) ...[
            const _SettingDivider(),
            GestureDetector(
              key: const ValueKey('settings-downloaded-models-row'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _openModelsPage(context),
              child: Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '已下载模型',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.ink900,
                          ),
                        ),
                        SizedBox(height: 3),
                        Text(
                          '查看或删除本机离线翻译模型',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.ink500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.surface,
                      borderRadius:
                          BorderRadius.circular(AppTheme.controlRadius),
                      border: Border.all(color: AppTheme.hairline),
                      boxShadow: AppTheme.raisedSm,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${translationService!.downloadedModels.length} 个',
                          style: AppTheme.tabularFigure(fontSize: 12.5)
                              .copyWith(
                            fontWeight: FontWeight.w700,
                            color: AppTheme.ink900,
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(
                          Icons.chevron_right,
                          size: 16,
                          color: AppTheme.ink500,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Model management page (Draft E): lists locally downloaded ML Kit
/// translation models and allows deleting individual language models.
class TranslationModelsPage extends StatefulWidget {
  const TranslationModelsPage({
    super.key,
    required this.translationService,
    required this.settingsStore,
  });

  final TranslationService translationService;
  final TranslationSettingsStore settingsStore;

  @override
  State<TranslationModelsPage> createState() => _TranslationModelsPageState();
}

class _TranslationModelsPageState extends State<TranslationModelsPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
  }

  Future<void> _refresh() async {
    if (!widget.translationService.availabilityChecked) {
      await widget.translationService.ensureAvailabilityChecked();
    } else {
      await widget.translationService.refreshDownloadedModels();
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.translationService;
    return Scaffold(
      backgroundColor: AppTheme.canvas,
      appBar: AppBar(
        title: const Text('已下载模型'),
        backgroundColor: AppTheme.surface,
        foregroundColor: AppTheme.ink900,
        elevation: 4.0,
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([service, widget.settingsStore]),
        builder: (context, _) {
          final models = service.downloadedModels;
          final target = widget.settingsStore.settings.targetLanguage;
          final unavailable =
              service.availabilityChecked && !service.isAvailable;

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppTheme.card,
                  borderRadius: BorderRadius.circular(AppTheme.panelRadius),
                  border: const Border.fromBorderSide(
                    BorderSide(color: AppTheme.hairline),
                  ),
                  boxShadow: AppTheme.raisedMd,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _InsetNoticeLine(
                      text: unavailable
                          ? '当前设备暂不支持端侧翻译'
                          : '单个离线语言模型约 30MB；删除后对应语言的翻译按钮将自动隐藏',
                    ),
                    const SizedBox(height: 14),
                    if (service.isLoadingModels && models.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (models.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          '暂无已下载模型',
                          style: TextStyle(
                            fontSize: 13.5,
                            color: AppTheme.ink500,
                          ),
                        ),
                      )
                    else
                      for (var i = 0; i < models.length; i++) ...[
                        if (i > 0) const _SettingDivider(),
                        _DownloadedModelRow(
                          language: models[i],
                          isTarget: models[i] == target,
                          deleting: service.deletingModels.contains(models[i]),
                          onDelete: () => unawaited(
                            service.deleteDownloadedModel(models[i]),
                          ),
                        ),
                      ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _DownloadedModelRow extends StatelessWidget {
  const _DownloadedModelRow({
    required this.language,
    required this.isTarget,
    required this.deleting,
    required this.onDelete,
  });

  final TranslateLanguage language;
  final bool isTarget;
  final bool deleting;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final note = LanguageCatalog.languageNote(language);
    final subtitleParts = <String>[
      if (isTarget) '当前目标语言',
      ?note,
    ];
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                LanguageCatalog.displayName(language),
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.ink900,
                ),
              ),
              if (subtitleParts.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  subtitleParts.join(' · '),
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.ink500,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 12),
        GestureDetector(
          key: ValueKey('delete-model-${language.bcpCode}'),
          behavior: HitTestBehavior.opaque,
          onTap: deleting ? null : onDelete,
          child: Opacity(
            opacity: deleting ? 0.55 : 1.0,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 7,
              ),
              decoration: BoxDecoration(
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(AppTheme.controlRadius),
                border: Border.all(color: AppTheme.hairline),
                boxShadow: AppTheme.raisedSm,
              ),
              child: Text(
                deleting ? '删除中…' : '删除',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.ink900,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _TargetLanguagePickerSheet extends StatelessWidget {
  const _TargetLanguagePickerSheet({required this.current});

  final TranslateLanguage current;

  @override
  Widget build(BuildContext context) {
    final languages = LanguageCatalog.orderedLanguages();
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '选择目标语言',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: AppTheme.ink900,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              '仅使用 ML Kit 端侧离线模型，文本不上传云端',
              style: TextStyle(fontSize: 12, color: AppTheme.ink500),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: ListView.separated(
                itemCount: languages.length,
                separatorBuilder: (_, _) => Container(
                  height: 1,
                  color: AppTheme.borderSubtle,
                ),
                itemBuilder: (context, index) {
                  final lang = languages[index];
                  final selected = lang == current;
                  final note = LanguageCatalog.languageNote(lang);
                  return ListTile(
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    title: Text(
                      LanguageCatalog.displayName(lang),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight:
                            selected ? FontWeight.w800 : FontWeight.w500,
                        color: AppTheme.ink900,
                      ),
                    ),
                    subtitle: note == null
                        ? null
                        : Text(
                            note,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.ink500,
                            ),
                          ),
                    trailing: selected
                        ? Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.primaryButtonBottom,
                              borderRadius: BorderRadius.circular(
                                AppTheme.controlRadius,
                              ),
                            ),
                            child: const Text(
                              '当前',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.primaryButtonText,
                              ),
                            ),
                          )
                        : null,
                    onTap: () => Navigator.of(context).pop(lang),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InsetNoticeLine extends StatelessWidget {
  const _InsetNoticeLine({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(13),
        boxShadow: AppTheme.insetSm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: AppTheme.ink800,
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: AppTheme.tabularFigure(fontSize: 12).copyWith(
                color: AppTheme.ink700,
                fontWeight: FontWeight.w600,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MissingAudioLine extends StatelessWidget {
  const _MissingAudioLine({required this.counts});

  final MissingMediaCounts counts;

  @override
  Widget build(BuildContext context) {
    return _InsetNoticeLine(
      text: counts.total == 0
          ? '音频齐全'
          : '缺失音频：单词 ${counts.word} · '
              '释义 ${counts.meaning} · '
              '例句 ${counts.example}',
    );
  }
}

class _SettingDivider extends StatelessWidget {
  const _SettingDivider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Container(
        height: 1,
        color: AppTheme.borderSubtle,
      ),
    );
  }
}

class _SettingsToggleRow extends StatelessWidget {
  const _SettingsToggleRow({
    required this.toggleKey,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final Key toggleKey;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onChanged(!value),
      child: Semantics(
        toggled: value,
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.ink900,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.ink500,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),
            _NeumorphicToggle(
              key: toggleKey,
              value: value,
            ),
          ],
        ),
      ),
    );
  }
}

class _NeumorphicToggle extends StatelessWidget {
  const _NeumorphicToggle({
    super.key,
    required this.value,
  });

  final bool value;

  static const List<BoxShadow> _onShadow = <BoxShadow>[
    BoxShadow(
      offset: Offset(2, 2),
      blurRadius: 6,
      color: Color(0x73000000),
      blurStyle: BlurStyle.inner,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      width: 52,
      height: 30,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: value ? AppTheme.ink900 : AppTheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
        boxShadow: value ? _onShadow : AppTheme.insetMd,
      ),
      child: AnimatedAlign(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        alignment: value ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          width: 24,
          height: 24,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[Color(0xFFFFFFFF), Color(0xFFE3E8F0)],
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                offset: Offset(2, 2),
                blurRadius: 5,
                color: Color(0x7378808E),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
