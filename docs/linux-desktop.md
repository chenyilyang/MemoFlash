# Linux 桌面版说明

## 复习页 WebView：webkit2gtk 实现

Linux 复习卡片由 `webview_win_floating`（Windows / Linux
桌面插件，Linux 走 webkit2gtk-4.1，原生窗口覆盖层）提供，
与 Android / iOS 走同一套 webview_flutter API：
`loadHtmlString`（含 loopback baseUrl，图片解析有落点）、
`MemoBridgeChannel` JS 桥接、`JavaScriptMode.unrestricted`。
此前任务 15 接入的 `webview_flutter_linux`（WPE WebKit）
已在任务 16 移除——双 Linux 实现并存会造成注册冲突，
绝不能两家都留。

## 宿主前提

- 构建：`libwebkit2gtk-4.1-dev`，另需常规 Linux 桌面
  工具链（`libgtk-3-dev git pkg-config cmake ninja-build
  clang libstdc++-dev`）及已启用的 Linux 桌面支持
  （`flutter config --enable-linux-desktop`）。
- 运行：`libwebkit2gtk-4.1-0`。Ubuntu 24.04 的 apt
  同时提供构建包与运行库（候选 2.52.6）。
- Flutter 安装方式：不要用 apt / snap 装的 Flutter——
  插件 README_Linux 明确警告，apt/snap Flutter 链接的
  glibc 版本与系统 webkit2gtk 对不上，pkg-config 会报
  glib 版本错。请用官网 tarball 的 Flutter。

## Overlay 限制与本次处理

插件是原生窗口覆盖层（非纹理），README 限制：Flutter
控件不能盖在 WebView 上方；不能在 WebView 上方推新
路由；不能裁剪；滚出父区域仍可能可见。本应用命中两处，
任务 16 已处理（机制为可见性信号 + 条件挂载，不用插件
专属的 setVisibility，插件换了也成立）：

- W1 Tab 切换：AppShell 在 tab 切换时设置复习 tab 的
  可见性信号；信号为 false 时复习页卡片区渲染占位、
  不建 WebViewHost，WebView 原生窗口不会盖在新 tab
  上面；切回后重新挂载（会话状态在 ReviewSession 内，
  仅 WebView 内未提交的输入会丢失）。
- W2 设置页：deck-tap 与 loader 两条路径的音量图标
  push 前把信号置 false（隐藏 host），pop 后置 true
  （恢复 host）。Tab 内流程无此问题
  （showAppBar=false，没有这个图标）。
- 不命中的限制：复习页 WebView 在 Expanded 固定区域，
  不在滚动容器内，滚动/裁剪两条限制不触发；按钮在
  下方、标题栏在上方不重叠。Tab 键焦点在 Flutter 与
  WebView 间切换有限制，复习主要靠点按，影响小。

信号仅在 Linux/Windows 生效：纹理平台（Android/iOS/
macOS）保持 host 常驻（现有行为，含未提交的 WebView
内输入）。

## WebView 不可用时的行为

若目标机缺 webkit2gtk 运行时库，或平台实现无法创建，
复习页不会红屏：卡片区域显示一张友好卡片——

> 当前平台暂不支持卡片预览
> 此平台没有可用的 WebView 实现，卡片内容无法加载。

无重试按钮：缺实现不是瞬时故障，重试无意义；原始异常
文本不会出现在界面上。标题栏与显示答案等原生外框照常
渲染（本题面的卡片内容缺失不影响外框）。

## Android / iOS 不受影响

Android 仍用官方 Android 实现，iOS 仍用 WKWebView 实现；
本次改动只换 Linux 实现并加可见性信号，不改两端的
创建参数与行为。

## 未验证项（设备门禁）

本机无 webkit2gtk、无完整 Linux 构建工具链，故未做
`flutter build linux`，Linux 运行时表现留待在目标 Linux
机器上构建验证：① Linux 复习正常显示；② tab 切换时
WebView 不盖住新 tab；③ deck-tap 设置页 push/pop 时
host 隐藏与恢复。
