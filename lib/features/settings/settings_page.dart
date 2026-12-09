import 'package:flutter/material.dart';

import '../../audio/audio_service.dart';
import '../../media/media_store.dart';
import '../../theme/app_theme.dart';

/// Audio settings page, reached from 我的→设置 and from the review
/// page's audio-settings entry (Task 7's `onAudioSettingsTap`).
/// Native chrome only: it edits [AudioSettingsStore]; it never
/// touches card templates or adds playback keys.
///
/// When [missingCounts] is given (scoped to the session/deck being
/// reported — Task 4 counts are cumulative per store lifetime, so a
/// shared store's totals must never be shown here as one deck's),
/// a missing-audio summary line is shown above the switches.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.settingsStore,
    this.missingCounts,
    this.showAppBar = true,
  });

  final AudioSettingsStore settingsStore;
  final MissingMediaCounts? missingCounts;

  /// Whether this page renders its own AppBar. False when embedded
  /// as an AppShell tab (the shell already renders the
  /// tab bar); true (default) for pushed routes, where back
  /// navigation needs this page's own bar.
  final bool showAppBar;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.canvas,
      appBar: showAppBar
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
        listenable: settingsStore,
        builder: (context, _) {
          final settings = settingsStore.settings;
          final counts = missingCounts;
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
                      onChanged: (value) => settingsStore.update(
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
                      onChanged: (value) => settingsStore.update(
                        settings.copyWith(autoplayExample: value),
                      ),
                    ),
                    const _SettingDivider(),
                    _SettingsToggleRow(
                      toggleKey: const ValueKey('settings-toggle-muted'),
                      title: '静音',
                      subtitle: '关闭自动播放，手动点按仍可播放',
                      value: settings.muted,
                      onChanged: (value) => settingsStore.update(
                        settings.copyWith(muted: value),
                      ),
                    ),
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

class _MissingAudioLine extends StatelessWidget {
  const _MissingAudioLine({required this.counts});

  final MissingMediaCounts counts;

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
              counts.total == 0
                  ? '音频齐全'
                  : '缺失音频：单词 ${counts.word} · '
                      '释义 ${counts.meaning} · '
                      '例句 ${counts.example}',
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
