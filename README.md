# LC 侧边坞（LCEdgeDock）

LiveContainer 全局侧边条插件：小把手吸附屏幕边缘，滑开菜单返回 LC 本体、切换多任务全屏、图标任务列表快速切换。完整设计见 [docs/DESIGN.md](docs/DESIGN.md)。

当前状态：**Phase 0 技术验证探针**，还不是可用产品。探针在三种状态下都画把手并标明角色（蓝 A = LC 本体、绿 B = 普通 guest、橙 C = 多任务 guest），点开面板可看角色判定信号与 LC 内部 API 探测结果。

## 安装（探针）

1. 下载 Release 里的 `LCEdgeDock.dylib`；
2. LiveContainer「模块」页根目录导入（不要放子文件夹），点 Sign 签名；
3. 设置里开启开发者模式「注入到 LiveContainer 自身」（`LCLoadTweaksToSelf`）；
4. 彻底重启 LiveContainer。

## 救回

LC 打不开或把手异常时：用「文件」App 进入 LiveContainer 的 `Documents/Tweaks`，把 `LCEdgeDock.dylib` 改名为 `LCEdgeDock.dylib.disabled` 或删除，再打开 LC。

## 说明

- 只在 LiveContainer 内部工作，不覆盖其他 App；
- 不联网、不收集数据；
- 全局插件会进入每个 guest 应用，带反作弊检测的应用请谨慎。
