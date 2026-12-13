import 'package:flutter/material.dart';

import 'app_theme.dart';

/// Draft E cool-grey neumorphic app shell: flat top bar + gradient bottom tab bar.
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
      backgroundColor: AppTheme.surface,
      appBar: AppBar(
        title: Text(AppShell.tabLabels[_index]),
        toolbarHeight: 42.0,
        backgroundColor: AppTheme.surface,
        foregroundColor: AppTheme.ink900,
        elevation: 0.0,
        scrolledUnderElevation: 0.0,
      ),
      body: IndexedStack(index: _index, children: widget.tabs),
      bottomNavigationBar: Container(
        padding: const EdgeInsets.fromLTRB(8.0, 8.0, 8.0, 0.0),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFFE9EDF3), Color(0xFFE2E7EE)],
          ),
          border: Border(
            top: BorderSide(color: Color(0xCCFFFFFF), width: 1.0),
          ),
          boxShadow: <BoxShadow>[
            BoxShadow(
              offset: Offset(0, -6),
              blurRadius: 18,
              color: Color(0x47A8B0BF),
            ),
          ],
        ),
        child: NavigationBar(
          height: 76.0,
          backgroundColor: Colors.transparent,
          elevation: 0.0,
          indicatorColor: Colors.transparent,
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
                icon: i == _index
                    ? Container(
                        width: 56.0,
                        height: 32.0,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          // Capsule (stadium) base: fully rounded ends
                          // so the button reads as the same horizontal
                          // capsule its neumorphic shadow already draws;
                          // a 36-wide ellipse was barely distinguishable
                          // from the old rounded rect.
                          borderRadius: BorderRadius.circular(16.0),
                          gradient: const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: <Color>[
                              Color(0xFFF7F9FD),
                              Color(0xFFE3E8F0),
                            ],
                          ),
                          boxShadow: AppTheme.raisedSm,
                        ),
                        child: Icon(
                          AppShell.tabIcons[i],
                          color: AppTheme.ink900,
                        ),
                      )
                    : SizedBox(
                        width: 56.0,
                        height: 32.0,
                        child: Center(
                          child: Icon(
                            AppShell.tabIcons[i],
                            color: AppTheme.ink400,
                          ),
                        ),
                      ),
                label: AppShell.tabLabels[i],
              ),
          ],
        ),
      ),
    );
  }
}
