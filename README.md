<div align="center">

# LC高级后台

**LiveContainer 多任务的 iOS 式卡片后台**

[![Release](https://img.shields.io/github/v/release/HHYWYH/LC-Advanced-Background?style=flat-square)](https://github.com/HHYWYH/LC-Advanced-Background/releases)
[![Downloads](https://img.shields.io/github/downloads/HHYWYH/LC-Advanced-Background/total?style=flat-square)](https://github.com/HHYWYH/LC-Advanced-Background/releases)
[![Stars](https://img.shields.io/github/stars/HHYWYH/LC-Advanced-Background?style=flat-square)](https://github.com/HHYWYH/LC-Advanced-Background/stargazers)
![Platform](https://img.shields.io/badge/platform-iOS-lightgrey?style=flat-square)

[简体中文](#lc高级后台) | [English](#lc-advanced-background-english)

<img src="docs/lock-clear.gif" width="300" alt="卡片切换器演示">

</div>

## 功能

- 打开多任务应用时官方侧栏和顶栏不出现，应用直接全屏。入口二选一：屏幕边缘的透明液态玻璃细条（可拖动换边、横竖屏独立记位置），或从客体应用底部上滑呼出；新装默认边缘细条 + iOS 堆叠。
- iOS 堆叠卡片按系统原生几何重做：点卡片切换，上滑关闭并自动补位，下滑卡片进设置，点空白最小化；也可切换平铺卡片（下滑锁定、底部「清理」长按进设置）。关闭无翻页动画。
- 长按卡片切换为可拖动、可缩放的小窗，小窗常驻顶层，手动最小化才收起；标题栏左侧图标弹出官方菜单（含画中画），右侧三个独立液态玻璃按钮，颜色可按应用图标取色（设置中开关）。
- 长按细条调宽度、高度、不透明度、圆角和形状预设，并可开启自动隐藏（延时与隐藏触摸区可调，隐藏后点触摸区直接呼出）；上滑模式有「自动优化」微调触发灵敏度。卡片缩略图为应用自身画面。
- 界面语言跟随系统（中文 / English）；不联网、不收集数据；已在 iOS 27.2.1–27.3.1 测试。

版本更新内容见 [Releases](https://github.com/HHYWYH/LC-Advanced-Background/releases)。

同作者的另一个插件：[源+ Sources+](https://github.com/HHYWYH/LC-SourcesPlus)。

## 演示

| 卡片切换器 | 小窗 |
| --- | --- |
| <img src="docs/lock-clear.gif" width="240" alt="卡片切换器"> | <img src="docs/window.gif" width="240" alt="小窗拖动吸附与缩放"> |
| **锁定与清理** | **细条设置** |
| <img src="docs/switcher.gif" width="240" alt="下拉锁定与清理全部"> | <img src="docs/strip-settings.gif" width="240" alt="细条设置面板"> |

## 安装

1. 下载 Release 里的 `LCAdvancedBackground.dylib`；
2. 推荐使用最新版 LiveContainer：从 Add-ons 管理导入（放进 `Tweaks/UIAddOns`），点 **Sign** 签名（不签名会报 `code signature invalid`），不需要开「注入到 LiveContainer 自身」开关；
   旧版稳定版（3.8.0 等，已被官方标记为过时）：「模块」页**根目录**导入并 Sign，开启开发者模式「注入到 LiveContainer 自身」；
3. 彻底重启 LiveContainer（更新后第一次启动可能仍运行旧副本，再重启一次生效）；
4. 建议开启多任务设置「默认以多任务模式启动」和「以最大化启动」。

只在主 LiveContainer 生效（LC2/LC3 是启动器，无模块页）；普通模式启动的应用不受影响。

## 救回

LC 打不开或卸载时：用「文件」App 删除 `Documents/Tweaks`（含 `UIAddOns`、`global` 子文件夹）里的 dylib，并一并删除 App Group `LiveContainer/Tweaks`（含 `global`）里的副本，再打开 LC。

## 社区变体

- [EnderMinecraft 的 iPadOS 风格变体](https://github.com/EnderMinecraft/LC-Advanced-Background)：小窗顶栏改为 iPadOS 式红黄绿三色点 + 居中标题，由作者自行维护。基于较早版本，可能不含主线最新修复；主线不提供支持。

> ⭐ 如果这个插件对你有帮助，欢迎点个 Star，这是我持续更新和优化的动力。

---

# LC Advanced Background (English)

## Features

- The official Dock and window bar never appear in multitask; apps open full-screen. Two entry modes: a transparent liquid-glass strip at the screen edge (draggable, position remembered per orientation), or swipe up from the guest app's bottom. Fresh installs default to edge strip + iOS stack.
- iOS stack cards rebuilt to measured native geometry: tap to switch, swipe up to close with automatic refill, swipe down on a card for settings, tap blank to minimize; flat cards are also available (swipe down to lock, Clear button long-press for settings). No page-flip on close.
- Long-press a card for a draggable, resizable floating window that stays on top until minimized manually; the title-bar icon opens the official menu (including Picture in Picture), and the three glass buttons can tint to the app icon (toggleable in settings).
- Long-press the strip to adjust width, height, opacity, corner radius and shape presets, with optional auto-hide (delay and hidden touch area configurable; tapping the hidden area opens cards directly); swipe-up mode has Auto-optimize for trigger sensitivity. Card thumbnails show the app's own screen.
- UI language follows the system (Chinese / English); no network, no data collection; tested on iOS 27.2.1–27.3.1.

See [Releases](https://github.com/HHYWYH/LC-Advanced-Background/releases) for what's new in each version.

Also by the same author: [Sources+](https://github.com/HHYWYH/LC-SourcesPlus).

## Demo

| Card switcher | Floating window |
| --- | --- |
| <img src="docs/lock-clear.gif" width="240" alt="Card switcher"> | <img src="docs/window.gif" width="240" alt="Floating window drag, snap and resize"> |
| **Lock & clear** | **Strip settings** |
| <img src="docs/switcher.gif" width="240" alt="Pull-down lock and clear all"> | <img src="docs/strip-settings.gif" width="240" alt="Strip settings panel"> |

## Install

1. Download `LCAdvancedBackground.dylib` from the Release;
2. Latest LiveContainer recommended: import it from the Add-ons manager (into `Tweaks/UIAddOns`) and tap **Sign** (without signing it fails with `code signature invalid`); the **Inject into LiveContainer itself** toggle is not needed;
   Older stable builds (3.8.0 etc., marked outdated upstream): import it into the **root** of the **Modules** page, Sign it, and enable **Inject into LiveContainer itself** in developer settings;
3. Fully restart LiveContainer (the first launch after updating may still run the old copy; restart once more);
4. Enabling "Launch in multitask mode" and "Launch maximized" is recommended.

Main LiveContainer only (LC2/LC3 are launcher-only); classic launches are unaffected.

## Rescue

If LiveContainer won't open, or to uninstall: delete the dylib from `Documents/Tweaks` (including the `UIAddOns` and `global` subfolders) via the Files app, delete the mirrored copies in the App Group's `LiveContainer/Tweaks` (including `global`) too, then reopen LC.

## Community Variants

- [EnderMinecraft's iPadOS-style variant](https://github.com/EnderMinecraft/LC-Advanced-Background): floating-window bar with iPadOS-style traffic-light controls and a centered title, maintained by its author. Based on an earlier version and may not include the latest mainline fixes; not supported by the mainline.

> ⭐ If this plugin helps you, a Star would be much appreciated — it's what keeps me updating and improving it.

## Star History

<a href="https://star-history.com/#HHYWYH/LC-Advanced-Background&Date">
 <picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=HHYWYH/LC-Advanced-Background&type=Date&theme=dark" />
  <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=HHYWYH/LC-Advanced-Background&type=Date" />
  <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=HHYWYH/LC-Advanced-Background&type=Date" />
 </picture>
</a>
