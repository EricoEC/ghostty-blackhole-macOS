# 功能对照：Windows v3.1.0 → macOS v3.2.0

对照本地 Windows README、Blakhole_UI 和渲染代码的静态检查，不是实机逐项验收。

| 功能 | macOS 状态与代码位置 |
|---|---|
| 引力透镜、吸积盘、辉光、持续吞噬、公式流、随机浮现 | 有对应实现：Resources、App/common、App/renderer/main_mac.mm。没有逐帧比对。 |
| 波纹、跟随、惯性、出生位置、大小与帧率 | 有对应控制：App/BlackHoleMenuView.swift。 |
| 始终显示、空闲触发、登录启动 | 有对应实现：App/BlackHoleApp.swift。登录启动使用 SMAppService。 |
| 多屏 | 主屏、副屏、一屏一黑洞；不支持同一黑洞跨屏游走，displayMode 2 回退主屏。 |
| 游戏、视频、三类名单 | IdleDetector.swift 使用 macOS 规则，不等价于 Windows 媒体会话；ConfigStore.swift 读写 blackhole_idlelist.txt，没有进程选择和图形名单编辑。 |
| 预设 | 支持预设文件、顺序/循环/随机和时长；没有原版完整编辑器及实时预览。浮现预览是独立功能。 |
| 诊断与更新 | RendererController.swift 提供启动错误和日志；没有 Windows 版完整诊断操作或自动检查更新。 |
| 捕获后端 | ScreenCaptureKit + OpenGL，不提供 DXGI/WGC/D3D 切换。截图排除受系统限制。 |
| 定时显示、倒计时 | Windows 的 ScheduleConfig.qml 在当前 macOS 设置中没有对应入口。 |
