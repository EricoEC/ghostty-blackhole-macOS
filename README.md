# Black Hole for macOS

Windows 桌面黑洞特效与桌宠（v3.1.0）的原生 macOS 逐模块完整移植：全屏、置顶、鼠标穿透的透明渲染窗口，配合 ScreenCaptureKit 高性能低功耗捕获当前桌面（始终排除黑洞自身），以原版测地线光线追踪（Geodesic ray tracing）Shader 逐像素重绘桌面，还原引力透镜弯曲与流体级持续桌面吞噬（Screen Swallow）。

既可作为**全天常驻桌宠**（鼠标完全穿透不影响办公），亦可作为**系统空闲时的全屏屏保**自动浮现。

---

## 📦 下载与安装

1. 打开打包生成的 `BlackHole-v3.1.0-macOS.dmg`。
2. 将 **BlackHole.app** 拖入 **Applications（应用程序）** 文件夹。
3. 从 Launchpad 或「应用程序」启动 `BlackHole`，它会在顶部菜单栏显示黑洞状态图标（`◎`）。
4. 点击菜单栏图标展开控制面板，根据需要配置预设、吞噬模式与触发方式，点击“启动黑洞”即可开启。

---

## 🛡️ 权限与安全说明

- **首次运行屏幕录制权限**：
  macOS 要求捕获桌面的应用具备“屏幕与系统音频录制”权限。首次在菜单栏打开黑洞开关时，系统会自动弹出授权对话框；前往「系统设置」→「隐私与安全性」→「屏幕录制」允许 **BlackHole**，随后再次开启开关即可正常工作。
- **防止全屏卡死与紧急停止快捷键**：
  程序全局注册了紧急停止热键：**`⌘ ⇧ Esc`（Command + Shift + Escape）**。无论当前黑洞处于何种渲染或浮现状态，按下该组合键会强制立即停止渲染器，确保绝无黑屏卡死桌面的风险。
- **免重复授权（可选代码签名）**：
  默认采用 ad-hoc 临时签名。若希望重新编译后系统仍保留权限，可在“钥匙串访问 › 证书助理 › 创建证书”中创建一张“代码签名”自签名证书，随后以环境变量指定签名：
  ```bash
  BLACKHOLE_SIGN_IDENTITY="你的证书名" ./build_macos.sh
  ```

---

## 🛠️ 开发者构建与打包

系统要求：macOS 13.0+，已安装 Xcode 命令行工具（`xcode-select --install`）。构建输出为 Apple Silicon (arm64) 与 Intel (x86_64) 通用二进制（Universal Binary）。

```bash
# 1. 编译生成 Universal Binary App (build_mac/BlackHole.app)
./build_macos.sh

# 2. 一键编译并安装到 /Applications
./build_macos.sh --install

# 3. 打包生成 DMG 安装镜像 (BlackHole-v3.1.0-macOS.dmg)
./package_dmg.sh
```

---

## 🧩 架构与原版（v3.1.0）对应关系

| 原版模块 | macOS 原生实现 | 说明 |
|---|---|---|
| `blackhole.glsl`、`shaders/*` | `Resources/`、`src/common/` | 原样保留原版数学模型与核心着色器 |
| `fragment_shader_builder.cpp` | `src/common/fragment_shader_builder.cpp` | 运行时着色器动态拼装注入 |
| `desktop_transport.cpp` | `src/common/desktop_transport.cpp` | 流体持续吞噬网格与 RGBA32F 对流管线 |
| `bloom_renderer.cpp` | `src/common/bloom_renderer.cpp` | 辉光与高光过滤（经 compat 头适配） |
| `main.cpp`（`--render` 渲染进程） | `src/renderer/main_mac.mm` | 渲染器主循环、惯性移动、出生/浮现与波纹 |
| `win32_gl.cpp` | `src/renderer/mac_gl.mm` | NSWindow 置顶、全 Spaces、穿透与 OpenGL 4.1 Core |
| `capture_wgc.cpp` | `src/renderer/capture_sck.mm` | Apple ScreenCaptureKit（排除自身窗口，无自捕获递归） |
| `gl_texture.cpp` | `src/renderer/gl_texture_mac.mm` | IOSurface 零拷贝硬件级纹理映射 |
| `formula_texture.cpp` | `src/renderer/formula_texture_mac.mm` | CoreText 原生高精度公式字形流带渲染 |
| Qt 6 GUI（进程管理、名单规则） | `src/app/`（SwiftUI 菜单栏） | 菜单栏极轻量面板、电源断言媒体检测、空闲判定 |

- **配置文件与日志路径**：`~/Library/Application Support/BlackHole/`，格式与 Windows 版配置文本完全互通；运行时详情记录于 `blackhole_debug.txt`。

---

## 📄 开源协议

本项目采用 [MIT License](LICENSE) 授权。
核心着色器引力透镜物理模型来源于 Eric Bruneton's black hole shader (BSD-3-Clause)。
