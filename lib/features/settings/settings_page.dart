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
      backgroundColor: AppTheme.ground,
      appBar: showAppBar
          // Top-bar exception (2026-11-03): raised above the
          // content below; the settings panel below stays flat.
          ? AppBar(
              title: const Text('设置'),
              backgroundColor: AppTheme.tonalPanel,
              foregroundColor: AppTheme.ink,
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
                  color: AppTheme.ink,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                '问题侧、答案侧自动播放与静音',
                style: TextStyle(fontSize: 14, color: AppTheme.muted),
              ),
              const SizedBox(height: 8),
              // Material (not a plain Container): SwitchListTile
              // ink splashes paint on the nearest Material
              // ancestor, so a plain Container would hide them
              // and trip a framework assertion. Flat here:
              // tonal fill, 16 radius, no border, no shadow.
              Material(
                color: AppTheme.tonalPanel,
                borderRadius: BorderRadius.circular(16),
                elevation: 0,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (counts != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            counts.total == 0
                                ? '音频齐全'
                                : '缺失音频：单词 ${counts.word} · '
                                    '释义 ${counts.meaning} · '
                                    '例句 ${counts.example}',
                            style: AppTheme.tabularFigure(),
                          ),
                        ),
                      SwitchListTile(
                        title: const Text('问题侧自动播放'),
                        subtitle:
                            const Text('显示卡片时自动播放问题侧音频'),
                        contentPadding: EdgeInsets.zero,
                        value: settings.autoplayWord,
                        onChanged: (value) => settingsStore.update(
                          settings.copyWith(autoplayWord: value),
                        ),
                      ),
                      SwitchListTile(
                        title: const Text('答案侧自动播放'),
                        subtitle:
                            const Text('显示答案时自动播放答案侧音频'),
                        contentPadding: EdgeInsets.zero,
                        value: settings.autoplayExample,
                        onChanged: (value) => settingsStore.update(
                          settings.copyWith(autoplayExample: value),
                        ),
                      ),
                      SwitchListTile(
                        title: const Text('静音'),
                        subtitle:
                            const Text('关闭自动播放，手动点按仍可播放'),
                        contentPadding: EdgeInsets.zero,
                        value: settings.muted,
                        onChanged: (value) => settingsStore.update(
                          settings.copyWith(muted: value),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
