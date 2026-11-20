import SwiftUI
import AppKit

@main
struct BlackHoleMainApp {
    static func main() {
        // 将工作目录切换到 App Bundle 的 Resources 目录，确保 Shader 和预设正确读取
        if let resourcePath = Bundle.main.resourcePath {
            FileManager.default.changeCurrentDirectoryPath(resourcePath)
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // 菜单栏桌宠应用，不在 Dock 显示大图标
        app.run()
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem?
    var popover = NSPopover()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "Black Hole")
            button.action = #selector(togglePopover)
            button.target = self
        }

        popover.contentSize = NSSize(width: 320, height: 460)
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: BlackHoleMenuView())

        // 默认自动启动黑洞
        var cfg = BlackHoleConfig()
        BlackHole_GetDefaultConfig(&cfg)
        _ = BlackHole_Start(&cfg)
    }

    @objc func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

struct BlackHoleMenuView: View {
    @State private var isRunning: Bool = true
    @State private var mode: Int = 0 // 0=常驻, 1=空闲屏保
    @State private var effect: Int = 1 // 0=透镜, 1=吞噬, 2=浮现
    @State private var selectedPreset: Int = 1 // Gargantua
    @State private var holeRadius: Double = 0.18
    @State private var diskGain: Double = 2.2
    @State private var speed: Double = 5.0
    @State private var fpsLimit: Int = 30
    @State private var hasPermission: Bool = true

    let presets: [String] = (0..<16).map { String(cString: BlackHole_GetPresetName(Int32($0))) }

    var body: some View {
        VStack(spacing: 14) {
            // 头部标题与开关
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundColor(.purple)
                    Text("黑洞桌宠")
                        .font(.headline)
                        .fontWeight(.bold)
                }
                Spacer()
                Toggle("", isOn: $isRunning)
                    .toggleStyle(SwitchToggleStyle(tint: .purple))
                    .onChange(of: isRunning) { _, running in
                        if running {
                            syncConfigAndStart()
                        } else {
                            BlackHole_Stop()
                        }
                    }
            }
            .padding(.horizontal)
            .padding(.top, 14)

            Divider()

            // 权限警告（若未授权）
            if !hasPermission {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text("需要屏幕录制权限以捕获桌面透镜")
                        .font(.caption)
                    Spacer()
                    Button("授权") {
                        _ = BlackHole_RequestScreenPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.orange.opacity(0.15))
                .cornerRadius(8)
                .padding(.horizontal)
            }

            // 模式选择
            VStack(alignment: .leading, spacing: 6) {
                Text("运行形态")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Picker("", selection: $mode) {
                    Text("常驻桌宠").tag(0)
                    Text("空闲屏保").tag(1)
                }
                .pickerStyle(SegmentedPickerStyle())
                .onChange(of: mode) { _, _ in updateConfig() }
            }
            .padding(.horizontal)

            // 特效选择
            VStack(alignment: .leading, spacing: 6) {
                Text("核心特效")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Picker("", selection: $effect) {
                    Text("引力透镜").tag(0)
                    Text("持续吞噬").tag(1)
                }
                .pickerStyle(SegmentedPickerStyle())
                .onChange(of: effect) { _, _ in updateConfig() }
            }
            .padding(.horizontal)

            // 预设选择
            VStack(alignment: .leading, spacing: 6) {
                Text("黑洞外观预设")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Picker("", selection: $selectedPreset) {
                    ForEach(0..<presets.count, id: \.self) { idx in
                        Text(presets[idx]).tag(idx)
                    }
                }
                .pickerStyle(MenuPickerStyle())
                .onChange(of: selectedPreset) { _, _ in updateConfig() }
            }
            .padding(.horizontal)

            // 参数滑块
            VStack(spacing: 8) {
                HStack {
                    Text("视界半径")
                        .font(.caption)
                    Spacer()
                    Slider(value: $holeRadius, in: 0.05...0.45)
                        .frame(width: 160)
                        .onChange(of: holeRadius) { _, _ in updateConfig() }
                }
                HStack {
                    Text("吸积辉光")
                        .font(.caption)
                    Spacer()
                    Slider(value: $diskGain, in: 0.5...5.0)
                        .frame(width: 160)
                        .onChange(of: diskGain) { _, _ in updateConfig() }
                }
                HStack {
                    Text("旋涡流速")
                        .font(.caption)
                    Spacer()
                    Slider(value: $speed, in: 0.5...10.0)
                        .frame(width: 160)
                        .onChange(of: speed) { _, _ in updateConfig() }
                }
                HStack {
                    Text("帧率限制")
                        .font(.caption)
                    Spacer()
                    Picker("", selection: $fpsLimit) {
                        Text("30 FPS (节能)").tag(30)
                        Text("60 FPS (流畅)").tag(60)
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .frame(width: 160)
                    .onChange(of: fpsLimit) { _, _ in updateConfig() }
                }
            }
            .padding(.horizontal)

            Divider()

            // 底部操作栏
            HStack {
                Button("关于项目") {
                    if let url = URL(string: "https://github.com/EricoEC/ghostty-blackhole-macOS") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundColor(.secondary)

                Spacer()

                Button("退出程序") {
                    BlackHole_Stop()
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal)
            .padding(.bottom, 12)
        }
        .frame(width: 320)
        .onAppear {
            hasPermission = BlackHole_HasScreenPermission()
            isRunning = BlackHole_IsRunning()
        }
    }

    private func updateConfig() {
        var cfg = BlackHoleConfig()
        BlackHole_GetDefaultConfig(&cfg)
        cfg.mode = Int32(mode)
        cfg.effect = Int32(effect)
        cfg.presetIndex = Int32(selectedPreset)
        cfg.holeRadius = Float(holeRadius)
        cfg.diskGain = Float(diskGain)
        cfg.speed = Float(speed)
        cfg.fpsLimit = Int32(fpsLimit)
        BlackHole_UpdateConfig(&cfg)
    }

    private func syncConfigAndStart() {
        var cfg = BlackHoleConfig()
        BlackHole_GetDefaultConfig(&cfg)
        cfg.mode = Int32(mode)
        cfg.effect = Int32(effect)
        cfg.presetIndex = Int32(selectedPreset)
        cfg.holeRadius = Float(holeRadius)
        cfg.diskGain = Float(diskGain)
        cfg.speed = Float(speed)
        cfg.fpsLimit = Int32(fpsLimit)
        _ = BlackHole_Start(&cfg)
    }
}
