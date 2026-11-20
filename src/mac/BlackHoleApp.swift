import SwiftUI
import AppKit
import Carbon

@main
struct BlackHoleMainApp {
    @MainActor static func main() {
        // 将工作目录切换到 App Bundle 的 Resources 目录，确保 Shader 和预设正确读取
        if let resourcePath = Bundle.main.resourcePath {
            FileManager.default.changeCurrentDirectoryPath(resourcePath)
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // 菜单栏桌宠应用，不在 Dock 显示大图标
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class BlackHoleControls: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var hasPermission = false
    @Published private(set) var status: String?
    @Published private(set) var hasEmergencyShortcut = false

    private var config = BlackHoleConfig()
    private var waitingForPermission = false

    init() {
        BlackHole_GetDefaultConfig(&config)
        refreshPermission()
    }

    func setEnabled(_ enabled: Bool) {
        if !enabled {
            stop()
            return
        }
        refreshPermission()
        guard hasPermission else {
            setStatus("授权后再开启黑洞。")
            return
        }
        self.enabled = true
        update()
    }

    func apply(_ config: BlackHoleConfig) {
        self.config = config
        if enabled { update() }
    }

    func stop(message: String? = nil) {
        enabled = false
        BlackHole_Stop()
        setStatus(message)
    }

    func requestPermission() {
        waitingForPermission = true
        let allowed = BlackHole_RequestScreenPermission()
        refreshPermission()
        if !allowed && !hasPermission {
            setStatus("在系统设置中允许 Black Hole。若系统提示重新打开，请先退出程序。")
        }
    }

    func refreshPermission() {
        let granted = BlackHole_HasScreenPermission()
        guard hasPermission != granted else { return }
        hasPermission = granted
        if granted && waitingForPermission {
            waitingForPermission = false
            setStatus("已获得屏幕录制权限。")
        }
    }

    func enableEmergencyShortcut() {
        hasEmergencyShortcut = true
    }

    func update() {
        guard enabled else { return }
        if let error = BlackHole_GetError() {
            let message = String(cString: error)
            refreshPermission()
            stop(message: message)
            return
        }

        let state = BlackHole_GetState()
        if config.mode == 1 && BlackHole_GetIdleSeconds() < Double(config.idleSec) {
            if state == BlackHoleStateStarting || state == BlackHoleStateRunning {
                BlackHole_Stop()
            }
            setStatus("等待系统空闲")
            return
        }

        switch state {
        case BlackHoleStateStopped:
            if BlackHole_Start(&config) {
                setStatus("正在准备屏幕画面…")
            } else {
                refreshPermission()
                let message = BlackHole_GetError().map { String(cString: $0) }
                stop(message: message ?? "黑洞启动失败。")
            }
        case BlackHoleStateStarting, BlackHoleStateRunning:
            BlackHole_UpdateConfig(&config)
            setStatus(state == BlackHoleStateRunning ? nil : "正在准备屏幕画面…")
        default:
            setStatus("正在停止上一次渲染…")
        }
    }
    private func setStatus(_ message: String?) {
        if status != message { status = message }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controls = BlackHoleControls()
    private var statusItem: NSStatusItem?
    private lazy var panel: NSPanel = {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 460),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "黑洞桌宠"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // The controls stay above the effect, below system menus and prompts.
        panel.level = .modalPanel
        panel.contentViewController = NSHostingController(rootView: BlackHoleMenuView(controls: controls))
        panel.center()
        return panel
    }()
    private var timer: Timer?
    private var hotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "Black Hole")
            button.action = #selector(togglePanel)
            button.target = self
        }

        installQuitMenu()
        installEmergencyShortcut()

        let watch = Timer(timeInterval: 0.2, target: self, selector: #selector(update), userInfo: nil, repeats: true)
        RunLoop.main.add(watch, forMode: .common)
        timer = watch

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspace.addObserver(self, selector: #selector(environmentChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        DispatchQueue.main.async { self.showPanel() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showPanel()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        controls.stop()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
    }

    @objc private func update() {
        controls.update()
        if panel.isVisible { controls.refreshPermission() }
    }

    @objc nonisolated private func environmentChanged(_ notification: Notification) {
        DispatchQueue.main.async {
            if self.controls.enabled {
                self.controls.stop(message: "桌面环境已改变，黑洞已停止。")
            }
        }
    }

    @objc private func togglePanel() {
        if panel.isKeyWindow { panel.orderOut(nil) }
        else { showPanel() }
    }

    private func showPanel() {
        controls.refreshPermission()
        if #available(macOS 14.0, *) {
            NSApplication.shared.activate()
        } else {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func installQuitMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let quitItem = appMenu.addItem(withTitle: "退出 Black Hole",
                                       action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApplication.shared
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApplication.shared.mainMenu = menu
    }

    private func installEmergencyShortcut() {
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(target, { _, event, reference in
            guard let event, let reference else { return OSStatus(eventNotHandledErr) }
            var keyID = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &keyID)
            guard result == noErr && keyID.signature == 0x42484F4C && keyID.id == 1
            else { return OSStatus(eventNotHandledErr) }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(reference).takeUnretainedValue()
            DispatchQueue.main.async { delegate.stopFromShortcut() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)
        guard result == noErr else { return }

        let keyID = EventHotKeyID(signature: 0x42484F4C, id: 1)
        if RegisterEventHotKey(UInt32(kVK_Escape), UInt32(cmdKey | shiftKey), keyID, target, 0, &hotKey) == noErr {
            controls.enableEmergencyShortcut()
        } else if let handler = hotKeyHandler {
            RemoveEventHandler(handler)
            hotKeyHandler = nil
        }
    }

    private func stopFromShortcut() {
        if controls.enabled { controls.stop(message: "已通过快捷键停止黑洞。") }
    }
}

struct BlackHoleMenuView: View {
    @ObservedObject var controls: BlackHoleControls
    @State private var mode: Int = 0 // 0=常驻, 1=空闲屏保
    @State private var effect: Int = 0 // 0=透镜, 1=吞噬
    @State private var selectedPreset: Int = 1 // Gargantua
    @State private var holeRadius: Double = 0.18
    @State private var diskGain: Double = 2.2
    @State private var speed: Double = 5.0
    @State private var fpsLimit: Int = 30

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
                Toggle("开启黑洞", isOn: Binding(
                    get: { controls.enabled },
                    set: { enabled in
                        if enabled { updateConfig() }
                        controls.setEnabled(enabled)
                    }
                ))
                .labelsHidden()
                .toggleStyle(SwitchToggleStyle(tint: .purple))
            }
            .padding(.horizontal)
            .padding(.top, 14)

            Divider()

            if !controls.hasPermission {
                VStack(alignment: .leading, spacing: 8) {
                    Label("需要屏幕录制权限才能开启黑洞", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(.orange)
                    HStack {
                        Button("请求授权", action: controls.requestPermission)
                        Button("打开系统设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal)
            }

            if let status = controls.status {
                Text(status)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                .onChange(of: mode) { _ in updateConfig() }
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
                .onChange(of: effect) { _ in updateConfig() }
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
                .onChange(of: selectedPreset) { _ in updateConfig() }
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
                        .onChange(of: holeRadius) { _ in updateConfig() }
                }
                HStack {
                    Text("吸积辉光")
                        .font(.caption)
                    Spacer()
                    Slider(value: $diskGain, in: 0.5...5.0)
                        .frame(width: 160)
                        .onChange(of: diskGain) { _ in updateConfig() }
                }
                HStack {
                    Text("旋涡流速")
                        .font(.caption)
                    Spacer()
                    Slider(value: $speed, in: 0.5...10.0)
                        .frame(width: 160)
                        .onChange(of: speed) { _ in updateConfig() }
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
                    .onChange(of: fpsLimit) { _ in updateConfig() }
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
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal)
            if controls.hasEmergencyShortcut {
                Text("⌘⇧Esc 立即停止黑洞")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.bottom, 12)
        .frame(width: 320)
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
        controls.apply(cfg)
    }
}
