<div align="center">

# LC高级后台

**LiveContainer 多任务的 iOS 式卡片后台**

[![Release](https://img.shields.io/github/v/release/HHYWYH/LC-Advanced-Background?style=flat-square)](https://github.com/HHYWYH/LC-Advanced-Background/releases)
[![Downloads](https://img.shields.io/github/downloads/HHYWYH/LC-Advanced-Background/total?style=flat-square)](https://github.com/HHYWYH/LC-Advanced-Background/releases)
[![Stars](https://img.shields.io/github/stars/HHYWYH/LC-Advanced-Background?style=flat-square)](https://github.com/HHYWYH/LC-Advanced-Background/stargazers)
![Platform](https://img.shields.io/badge/platform-iOS-lightgrey?style=flat-square)

[简体中文](#lc高级后台) | [English](#lc-advanced-background-english)

<img src="docs/image.gif" width="320" alt="演示">

</div>

## 功能

LiveContainer 多任务模式的后台切换插件。打开多任务应用时，官方侧栏（Dock）和顶栏（窗口栏）不会出现，应用直接全屏；取而代之的是屏幕边缘一条**透明液态玻璃细条**（可拖动换边、记位置、无数量角标）。

点细条弹出**卡片式切换器**（仿 iOS 系统后台）：横向滑动浏览运行中的应用，居中卡片正对屏幕中央、顶部显示应用图标与名称；点卡片切换，上滑关闭并真终止该应用（未保存状态会丢失）；底部三个独立液态玻璃按钮为「收起 / 清理 / 返回」——收起=最小化全部，清理=关闭全部（需二次确认），返回=收起切换器。关闭动画为上移淡出，没有官方的翻页动画。官方侧栏只能切换/最小化、无法关闭应用，这是补上的那块。

**长按卡片**把应用切换为可拖动、可缩放的窗口模式：立即变成官方默认窗口大小居中显示，顶栏左侧为圆角正方形应用图标，右侧三个独立液态玻璃按钮（最小化 / 最大化 / 关闭），点最大化回全屏无顶部空白，关闭无翻页动画。

**长按细条**打开设置面板：可调细条宽度、高度、透明度、圆角，底部有三个图形预设（圆角正方形 / 圆形 / 长条）；预设行右侧的彩色取色盘是**按钮取色开关**，开启时窗口按钮颜色跟随应用图标背景色（中性色图标回退系统标签色），关闭时为黑色，切换即时刷新已打开的窗口。

卡片缩略图由当前最上层应用内的插件副本在点细条时自截（应用自身画面，不带侧栏顶栏），每应用一个缓存槽；没有返回过的后台应用沿用之前的图，截不到时降级为应用图标。

官方 LiveContainer 没有「启动时收起 Dock」的设置：收起状态默认展开且不保存（上游 issue #1785 正在请求）。本插件不复刻侧栏，只在 LiveContainer 本体进程里驱动官方 Dock 的收起状态，并隐藏其界面。

界面语言跟随系统：中文设备显示中文，其他语言显示英文。

同作者的另一个插件：[源浏览器 LC Source Browser](https://github.com/HHYWYH/LC-Source-Browser)——在 LiveContainer 内浏览 AltStore 风格应用源，含已安装/更新检测、收藏和忽略版本。

## 安装

1. 下载 Release 里的 `LCAdvancedBackground.dylib`；
2. LiveContainer「模块」页**根目录**导入（不要放子文件夹，不要用「文件」App 直接拷贝进去），点 **Sign** 签名——**不签名会报 `code signature invalid` 无法加载**；
3. 设置里开启开发者模式「注入到 LiveContainer 自身」（`LCLoadTweaksToSelf`）；
4. 彻底重启 LiveContainer。

建议同时在 LiveContainer 多任务设置里开启「默认以多任务模式启动」和「以最大化启动」，这样打开应用即全屏、侧栏顶栏不出现。

注意：只在主 LiveContainer 生效。LC2/LC3 只是启动器，没有模块页和注入自身开关，插件无法在那里运行。普通（非多任务）模式启动的应用不受影响，细条不会出现。

## 救回

LC 打不开或 Dock 异常时：用「文件」App 进入 LiveContainer 的 `Documents/Tweaks`，把 `LCAdvancedBackground.dylib` 改名为 `LCAdvancedBackground.dylib.disabled` 或删除，再打开 LC。注意：插件会在 App Group 的 `LiveContainer/Tweaks` 里放一份副本供共享应用加载（用于缩略图自截），停用/救回时这份副本也要一并删除，否则共享应用仍会加载它。另请确认应用设置里没有关闭 TweakLoader（`dontInjectTweakLoader`/`dontLoadTweakLoader`），否则 guest 不会加载插件、卡片无缩略图。

## 说明

- 不联网、不收集数据；
- 依赖 LiveContainer 内部类 `MultitaskDockManager` 等内部结构，LC 大版本更新后可能需要适配；
- 已在 iOS 27.2.1–27.3.1 上测试。

---

# LC Advanced Background (English)

## Features

A multitask switcher plugin for LiveContainer. When you open a multitask app, the official sidebar (Dock) and top window bar never appear — the app opens full-screen. In their place, a **transparent liquid-glass strip** sits at the screen edge (draggable to either side, position remembered, no badge).

Tap the strip to open a **card switcher** modeled on the iOS app switcher: swipe through running apps, the centered card sits in the middle of the screen with the app's icon and name on top. Tap a card to switch; swipe a card up to close and terminate that app (unsaved state is lost). The three bottom liquid-glass buttons are **Minimize / Clear / Back** — Minimize minimizes all windows, Clear closes all (with confirmation), Back dismisses the switcher. Closing animates up and fades out, with no page-flip. The official Dock can only switch/minimize; closing apps is what this plugin adds.

**Long-press a card** to switch that app into a draggable, resizable window: it immediately takes the official default window size, centered, with a rounded-square app icon on the left of the title bar and three independent liquid-glass buttons on the right (minimize / maximize / close). Maximize returns to full screen with no top gap; closing has no page-flip animation.

**Long-press the strip** for settings: strip width, height, opacity and corner radius, plus three shape presets (rounded square / circle / bar). The color wheel at the right of the preset row toggles **icon tint** — window buttons follow the app icon's background color when on (neutral icons fall back to the system label color), black when off, applied instantly to open windows.

Card thumbnails are captured by the plugin copy inside the frontmost app when you tap the strip (the app's own screen, no sidebar or title bar), one cache slot per app; background apps you haven't returned to keep their previous image, and a failed capture falls back to the app icon.

LiveContainer has no "collapse Dock on launch" setting: the Dock starts expanded and its collapsed state is not saved (upstream issue #1785 requests this). This plugin does not reimplement the sidebar; it drives the official Dock's collapsed state from inside the LiveContainer process and hides its UI.

UI language follows the system: Chinese on Chinese devices, English otherwise.

Also by the same author: [LC Source Browser](https://github.com/HHYWYH/LC-Source-Browser) — browse AltStore-style app sources inside LiveContainer, with installed/update detection, favorites and ignore-version.

## Install

1. Download `LCAdvancedBackground.dylib` from the Release;
2. Import it into the **root** of LiveContainer's **Modules** page (not a subfolder, and don't copy it in via the Files app), then tap **Sign** — **without signing it fails to load with `code signature invalid`**;
3. Enable **Inject into LiveContainer itself** (`LCLoadTweaksToSelf`) in developer settings;
4. Fully restart LiveContainer.

Enabling "Launch in multitask mode" and "Launch maximized" in LiveContainer's multitask settings is recommended, so apps open full-screen with the Dock and window bar hidden.

Note: main LiveContainer only. LC2/LC3 are launcher-only and have no Modules page or self-injection switch, so the plugin cannot run there. Classic (non-multitask) launches are unaffected and the strip does not appear.

## Rescue

If LiveContainer won't open or the Dock misbehaves: use the Files app to open LiveContainer's `Documents/Tweaks`, rename `LCAdvancedBackground.dylib` to `LCAdvancedBackground.dylib.disabled` or delete it, then reopen LC. Note: the plugin mirrors a copy into the App Group's `LiveContainer/Tweaks` for shared apps (used for thumbnail capture) — delete that copy too, or shared apps will keep loading it. Also make sure TweakLoader is not disabled in app settings (`dontInjectTweakLoader`/`dontLoadTweakLoader`), otherwise guests won't load the plugin and cards will have no thumbnails.

## Notes

- No network access, no data collection;
- Depends on LiveContainer internals such as `MultitaskDockManager`; a major LC update may require adaptation;
- Tested on iOS 27.2.1–27.3.1.
