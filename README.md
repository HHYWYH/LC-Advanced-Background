# LC 侧边坞（LCEdgeDock）

打开多任务应用时，让 LiveContainer 官方侧栏（Dock）和顶栏（窗口栏）**自动收起**，只留右下角的蓝色展开按钮，应用直接全屏；再打开下一个多任务应用时会再次自动收起。

点蓝色按钮不再展开官方侧栏，而是弹出**卡片式切换器**（和手机后台一样）：横向滑动浏览运行中的应用卡片，点按切换，上滑卡片或点 ✕ 关闭该应用，顶部可「最小化全部」或「清理全部」（二次确认），点空白处收回。官方侧栏的图标只能切换/最小化、无法关闭应用，这是补上的那块。

官方 LiveContainer 没有这个设置：Dock 的收起状态默认展开且不保存（上游 issue #1785 正在请求这个功能）。本插件不复刻侧栏，只在 LiveContainer 本体进程里驱动官方 Dock 的收起状态。

> 2026-12-23 需求变更：原「三态侧边条菜单」设计已撤销，见 [docs/DESIGN.md](docs/DESIGN.md) 附录 E。

## 安装

1. 下载 Release 里的 `LCEdgeDock.dylib`；
2. LiveContainer「模块」页根目录导入（不要放子文件夹），点 Sign 签名；
3. 设置里开启开发者模式「注入到 LiveContainer 自身」（`LCLoadTweaksToSelf`）；
4. 彻底重启 LiveContainer。

建议同时在 LiveContainer 多任务设置里开启「以最大化启动」，这样打开应用即全屏 + 侧栏顶栏收起。

## 救回

LC 打不开或 Dock 异常时：用「文件」App 进入 LiveContainer 的 `Documents/Tweaks`，把 `LCEdgeDock.dylib` 改名为 `LCEdgeDock.dylib.disabled` 或删除，再打开 LC。

## 说明

- 只在 LiveContainer 本体进程生效，guest 应用内零开销；
- 不联网、不收集数据；
- 依赖 LiveContainer 内部类 `MultitaskDockManager`，LC 大版本更新后可能需要适配。
