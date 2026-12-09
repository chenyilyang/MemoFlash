import 'package:flutter/material.dart';

import 'app_theme.dart';

/// Native app shell: flat top bar + bottom tab bar.
/// [tabs] holds exactly one page widget per tab, in tab order:
/// 牌组首页, 复习, 统计, 导入, 我的.
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.tabs, this.reviewHostVisible});

  final List<Widget> tabs;

  /// Visibility signal for the 复习 tab's WebView host (Task 16):
  /// index 1 is the review tab by the documented tab order below.
  /// The shell sets it on every tab switch (and in initState);
  /// null means no one listens. The host itself honors it only
  /// on overlay platforms (Linux/Windows); see ReviewPage.
  final ValueNotifier<bool>? reviewHostVisible;

  static const List<String> tabLabels = <String>[
    '牌组首页',
    '复习',
    '统计',
    '导入',
    '我的',
  ];

  static const List<IconData> tabIcons = <IconData>[
    Icons.layers,
    Icons.school,
    Icons.bar_chart,
    Icons.download,
    Icons.person,
  ];

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    // The tab bar has exactly five destinations; pages must match it.
    assert(widget.tabs.length == 5);
    // Task 16 (W1): the initial tab is 牌组首页, so the review
    // host starts hidden; onDestinationSelected keeps it in sync.
    widget.reviewHostVisible?.value = (_index == 1);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.ground,
      // Top-bar exception (2026-11-03): the top bar alone
      // carries elevation, so it reads as raised above the
      // card below; all other native chrome stays flat.
      appBar: AppBar(
        title: Text(AppShell.tabLabels[_index]),
        backgroundColor: AppTheme.tonalPanel,
        foregroundColor: AppTheme.ink,
        elevation: 4.0,
      ),
      body: IndexedStack(index: _index, children: widget.tabs),
      bottomNavigationBar: NavigationBar(
        backgroundColor: AppTheme.ground,
        selectedIndex: _index,
        onDestinationSelected: (int i) {
          setState(() => _index = i);
          // Task 16 (W1): tell the review tab's host whether it
          // is visible; an overlay WebView window cannot hide
          // itself when its tab is left.
          widget.reviewHostVisible?.value = (i == 1);
        },
        destinations: <NavigationDestination>[
          for (int i = 0; i < AppShell.tabLabels.length; i++)
            NavigationDestination(
              icon: Icon(AppShell.tabIcons[i]),
              label: AppShell.tabLabels[i],
            ),
        ],
      ),
    );
  }
}
