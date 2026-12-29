# Black Hole for macOS

[Windows 桌面黑洞](https://github.com/XboxNahida/ghostty-blackhole-main) 的原生菜单栏移植。用 ScreenCaptureKit 读取实时桌面，再由 OpenGL 着色器绘制引力透镜和吸积盘。支持 macOS 13 及以上、Apple Silicon 和 Intel。

## 使用

从 [Releases](https://github.com/EricoEC/ghostty-blackhole-macOS/releases) 下载 DMG，拖入「应用程序」。本地构建默认临时签名，未经 Apple 公证。

- 启动后找顶部菜单栏的黑洞图标。没有 Dock 图标，默认不弹窗。选择「启动黑洞」；首次使用需在系统设置允许屏幕录制，必要时完全退出再打开。
- 「设置…」分运行、外观、移动三个页面。设置自动保存，点红色关闭按钮或「完成」只关设置，不退出应用。
- 边工作边运行建议选「常规」，关闭跟随鼠标，减小黑洞大小。画面会变形，实际点击位置不变。「持续吞噬」会冻结显示的画面，不适合办公，不会删除文件。
- 不想被干扰可以用「空闲触发」。菜单可停止黑洞；⌘⇧Esc 在注册成功时请求停止主特效。常驻波纹独立运行，退出 Black Hole 才会一并停止。

## 从源码构建

需要完整 Xcode 26（含 actool 和 macOS SDK）。在仓库根目录执行：

```sh
./Scripts/build_macos.sh            # .build/BlackHole.app
./Scripts/build_macos.sh --install  # 重新构建、覆盖安装并启动
./Scripts/package_dmg.sh            # 用最近一次构建生成 release/ 下的 DMG
```

可通过 `BLACKHOLE_SIGN_IDENTITY` 指定签名身份。应用和菜单在 `App/`，原生图标源文件 `App/AppIcon.icon` 可用 Icon Composer 编辑；渲染器在 `App/renderer`，共享算法在 `App/common`，着色器和默认预设在 `Resources/`。

[功能对照](PARITY_AUDIT.md) · [隐私与权限](SECURITY.md) · [MIT 许可](LICENSE)。保留上游版权和着色器内的许可声明。
