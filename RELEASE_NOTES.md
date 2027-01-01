## 更新内容

2027 新年快乐🎉 新的一年，给大家带来新版本 v0.10.1，希望你们喜欢。

LC高级后台：液态玻璃细条或上滑手势呼出 iOS 式卡片切换器，支持小窗、锁定清理与中英文界面。

自 v0.9.10 以来：

- **入口二选一**：边缘细条 / 上滑手势纯模式切换；上滑触发更稳定，不再误触客体底栏，底栏点按保持响应（底部区域点按约有轻微延迟）；新增「自动优化」，根据使用情况自动微调触发灵敏度，默认开启；新装默认边缘细条 + iOS 堆叠
- **iOS 堆叠卡片**：按系统原生卡片实测几何重做；从全屏进入时主动避让露出上一应用，上滑清卡自动补位，下滑卡片进入设置页，重新进入的应用自动置顶
- **平铺卡片**：底部仅保留「清理」（长按进设置），点空白最小化，下滑锁定，清理不再二次确认且逐卡错峰飞出
- **细条自动隐藏**：可设隐藏延时（0 为始终隐藏）与隐藏触摸区大小，隐藏后点触摸区直接呼出卡片；细条位置横竖屏独立记录
- **窗口按钮取色**：三按钮按应用图标主色染色，可在设置中开关，关闭时为低饱和色
- **修复**：屏幕上有小窗时上滑手势失效；隐藏细条点击后解除隐藏并重新计时，全部最小化时细条保持显示

安装：推荐最新版 LiveContainer，将 dylib 放进 `Tweaks/UIAddOns` 文件夹并 Sign，不要开「注入到 LiveContainer 自身」开关；旧版稳定版（3.8.0 等，已被官方标记为过时）仍用模块根目录 + 注入开关。更新后重启一次 LiveContainer 即可，客体截图会自动同步，无需手动复制第二份。

## What's New

Happy New Year 2027 🎉 A new year, and a new version for everyone: v0.10.1. Hope you enjoy it!

LC Advanced Background: a liquid-glass strip or swipe-up gesture opens an iOS-style card switcher, with floating windows, lock-and-clear, and zh/en UI.

Since v0.9.10:

- **Two entry modes**: edge strip or swipe-up gesture, pure modes; swipe-up triggering is more stable and no longer triggers the guest app's bottom tab bar, while tab-bar taps stay responsive (slight delay in the bottom area); new Auto-optimize fine-tunes trigger sensitivity from usage, on by default; fresh installs default to edge strip + iOS stack
- **iOS stack cards**: rebuilt to measured native geometry; entering from fullscreen yields to reveal the previous app, swipe-up close refills automatically, swipe down on a card opens settings, re-entered apps move to front
- **Flat cards**: bottom keeps only Clear (long-press for settings), tap blank to minimize, swipe down to lock, clearing needs no confirmation and flies out staggered
- **Strip auto-hide**: configurable hide delay (0 = always hidden) and hidden touch area; tapping the hidden area opens cards directly; strip position is remembered per orientation
- **Window button tint**: the three buttons take the app icon's main colour, toggleable in settings, low-saturation when off
- **Fixes**: swipe-up no longer stops working while a floating window is on screen; tapping the hidden strip unhides it and restarts the hide timer, and the strip stays visible when everything is minimized

Install: latest LiveContainer recommended — place the dylib in `Tweaks/UIAddOns` and Sign it, without the "Inject into LiveContainer itself" toggle; older stable builds (3.8.0 etc., marked outdated upstream) still use the Modules root plus the inject toggle. Restart LiveContainer once after updating — guest capture syncs automatically, no second copy to maintain.
