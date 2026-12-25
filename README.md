# LC高级后台

![演示](docs/image.gif)

打开多任务应用时，让 LiveContainer 官方侧栏（Dock）和顶栏（窗口栏）**自动收起**，只留右下角的蓝色展开按钮，应用直接全屏；再打开下一个多任务应用时会再次自动收起。

官方侧栏保持收起并隐藏，取而代之的是屏幕边缘一条**透明液态玻璃圆角细条**（可拖动换边、记位置）。点它弹出**卡片式切换器**（仿 iOS 系统后台）：横向滑动浏览运行中的应用卡片，居中卡片放大、两侧缩小变淡，顶部显示当前应用图标与名称；点按切换，上滑卡片或点 ✕ 关闭该应用；底部液态玻璃栏提供「最小化 / 收起 / 清理」（清理需二次确认），点空白处收回。官方侧栏的图标只能切换/最小化、无法关闭应用，这是补上的那块。

**长按卡片**可把应用切换为可拖动、可缩放的窗口模式（顶栏左侧应用图标，右侧三个独立液态玻璃按钮，点最大化回全屏，关闭无翻页动画）。长按细条打开设置面板，可调细条宽高、透明度、圆角和预设形状；预设行右侧的彩色取色盘是**按钮取色开关**，开启时窗口按钮颜色跟随应用图标背景色，关闭时为黑色，切换即时生效。

卡片缩略图在点细条的瞬间由当前应用内的插件副本自截（不带侧栏的应用自身画面），每个应用一个缓存槽、每次进入覆盖更新；截不到时降级为应用图标卡面。

官方 LiveContainer 没有这个设置：Dock 的收起状态默认展开且不保存（上游 issue #1785 正在请求这个功能）。本插件不复刻侧栏，只在 LiveContainer 本体进程里驱动官方 Dock 的收起状态。

> 2026-12-23 需求变更：原「三态侧边条菜单」设计已撤销，见 [docs/DESIGN.md](docs/DESIGN.md) 附录 E。

## 安装

1. 下载 Release 里的 `LCAdvancedBackground.dylib`；
2. LiveContainer「模块」页根目录导入（不要放子文件夹），点 Sign 签名；
3. 设置里开启开发者模式「注入到 LiveContainer 自身」（`LCLoadTweaksToSelf`）；
4. 彻底重启 LiveContainer。

建议同时在 LiveContainer 多任务设置里开启「以最大化启动」，这样打开应用即全屏 + 侧栏顶栏收起。

## 救回

LC 打不开或 Dock 异常时：用「文件」App 进入 LiveContainer 的 `Documents/Tweaks`，把 `LCAdvancedBackground.dylib` 改名为 `LCAdvancedBackground.dylib.disabled` 或删除，再打开 LC。注意：插件会在 App Group 的 `LiveContainer/Tweaks` 里放一份副本供共享应用加载，停用/救回时这份副本也要一并删除，否则共享应用仍会加载它。另请确认应用设置里没有关闭 TweakLoader（`dontInjectTweakLoader`/`dontLoadTweakLoader`），否则 guest 不会加载插件、卡片无缩略图。

## 说明

- 只在 LiveContainer 本体进程生效，guest 应用内零开销；
- 不联网、不收集数据；
- 依赖 LiveContainer 内部类 `MultitaskDockManager` 等内部结构，LC 大版本更新后可能需要适配；
- 已在 iOS 27.2.1 上测试。

---

# LC Advanced Background (English)

When you open a multitask app in LiveContainer, the official sidebar (Dock) and top window bar **never appear** — the app opens full-screen right away.

In their place, a **transparent liquid-glass strip** sits at the screen edge (draggable to either side, position remembered). Tap it to open a **card switcher** modeled on the iOS app switcher: swipe horizontally through running apps, the centered card is highlighted, with the current app's icon and name on top. Tap a card to switch, swipe a card up to close that app, and use the bottom liquid-glass buttons — **Minimize / Clear / Back** (Clear asks for confirmation). The official Dock can only switch/minimize; closing apps is what this plugin adds.

**Long-press a card** to switch that app into a draggable, resizable window (app icon on the left of the title bar, three independent liquid-glass buttons on the right, maximize returns to full screen, closing has no page-flip animation). Long-press the strip for settings: strip width/height/opacity/corner radius and shape presets. The color wheel at the right of the preset row toggles **icon tint** — window buttons follow the app icon's background color when on, black when off, applied instantly.

Card thumbnails are captured by the plugin copy inside the frontmost app the instant you tap the strip (the app's own screen, no sidebar), one cache slot per app, refreshed on each entry; if capture fails, the card falls back to the app icon.

LiveContainer has no such setting: the Dock starts expanded and its collapsed state is not saved (upstream issue #1785 requests this). This plugin does not reimplement the sidebar; it drives the official Dock's collapsed state from inside the LiveContainer process.

## Install

1. Download `LCAdvancedBackground.dylib` from the Release;
2. Import it into the root of LiveContainer's **Modules** page (not a subfolder) and tap **Sign**;
3. Enable **Inject into LiveContainer itself** (`LCLoadTweaksToSelf`) in developer settings;
4. Fully restart LiveContainer.

Enabling "Launch maximized" in LiveContainer's multitask settings is recommended, so apps open full-screen with the Dock and window bar hidden.

Note: the plugin only takes effect in the main LiveContainer instance. LC2/LC3 are launcher-only and have no Modules page or self-injection switch, so it cannot run there. Classic (non-multitask) launches are unaffected.

## Rescue

If LiveContainer won't open or the Dock misbehaves: use the Files app to open LiveContainer's `Documents/Tweaks`, rename `LCAdvancedBackground.dylib` to `LCAdvancedBackground.dylib.disabled` or delete it, then reopen LC. Note: the plugin mirrors a copy into the App Group's `LiveContainer/Tweaks` for shared apps — delete that copy too, or shared apps will keep loading it. Also make sure TweakLoader is not disabled in app settings (`dontInjectTweakLoader`/`dontLoadTweakLoader`), otherwise guests won't load the plugin and cards will have no thumbnails.

## Notes

- UI language follows the system: Chinese on Chinese devices, English otherwise;
- No network access, no data collection;
- Depends on LiveContainer internals such as `MultitaskDockManager`; a major LC update may require adaptation;
- Tested on iOS 27.2.1.
