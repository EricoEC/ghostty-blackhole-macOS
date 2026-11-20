# Black Hole for macOS / 黑洞桌面特效与桌宠

[![Version](https://img.shields.io/badge/version-v1.0.0-2ea44f)](https://github.com/EricoEC/ghostty-blackhole-macOS/releases)
[![Platform](https://img.shields.io/badge/platform-macOS%2012.3%2B%20%7C%20Apple%20Silicon%20%26%20Intel-0078d4)](https://github.com/EricoEC/ghostty-blackhole-macOS/releases)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

![Black Hole 演示](demo.gif)

**Black Hole for macOS** 是一款原生轻量级的 macOS 桌面黑洞可视化与桌宠工具。它利用 Apple ScreenCaptureKit 高性能低功耗捕获当前桌面，并基于 OpenGL 实时渲染引力透镜、吸积盘光辉、光子环以及流体级的持续桌面吞噬效果。

既可作为**全天常驻桌宠**漂浮于桌面上，亦可在**系统空闲时自动进入屏保模式**。

---

## ✨ 核心特性

- 🌌 **极致物理渲染**：原汁原味还原黑洞引力透镜（Geodesic ray tracing）、吸积盘流光、光子环及多重扭曲场。
- 🌪️ **两种视觉模式**：
  - **引力透镜**：桌面背景在黑洞周围发生光学弯曲，纯净通透。
  - **持续吞噬（Screen Swallow）**：桌面画面像素被连续对流撕裂吸入吸积盘与事件视界。
- 🍎 **原生 SwiftUI 菜单栏架构**：
  - 仅约 **1.8 MB** 体积，无冗余庞大运行库，超低 CPU/GPU 与内存开销。
  - 常驻顶部菜单栏，随时调节黑洞视界半径、吸积辉光、旋流速度与节能帧率。
- 🎨 **16 种经典预设即时切换**：包括 Gargantua（星际穿越）、Inferno、Azure Spiral、Top-down Galaxy、Quasar 等。
- 🖥️ **双重运行形态**：
  - **常驻桌宠模式**：背景穿透，完全不阻碍常规窗口点击与操作。
  - **空闲屏保模式**：键鼠无操作达到设定时长后自动浮现，恢复活动时自动隐藏。

---

## 🚀 下载与安装

1. 前往 [Releases](https://github.com/EricoEC/ghostty-blackhole-macOS/releases) 下载最新的 `BlackHole-v1.0-macOS.dmg`。
2. 打开 DMG 文件，将 **BlackHole.app** 拖入 **Applications（应用程序）** 文件夹。
3. 打开程序后，点击顶部状态栏的黑洞图标即可展开控制面板。

> **首次运行权限说明**：
> macOS 要求屏幕捕获类工具获得“屏幕与系统音频录制”权限以读取桌面背景画面。
> 首次启动时若弹出权限请求，请在「系统设置」→「隐私与安全性」→「屏幕录制」中勾选允许 **BlackHole**。

---

## 🛠️ 开发者构建

系统要求：macOS 12.3+、Xcode 命令行工具 (`xcode-select --install`)、Homebrew 已安装 `glfw`：

```bash
# 安装 glfw 依赖
brew install glfw

# 一键编译并生成 DMG 安装包
./package_dmg.sh
```

输出的 DMG 文件位于项目根目录：`BlackHole-v1.0-macOS.dmg`。

---

## 📜 开源协议

本项目采用 [MIT License](LICENSE) 开源协议。
灵感与着色器基础来源于 Eric Bruneton's black hole shader (BSD-3-Clause) 与原社区项目。
