import SwiftUI
import AppKit
import Carbon
import Combine
import ServiceManagement

@main
struct BlackHoleMainApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // 菜单栏应用，不在 Dock 显示
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// 原版 Qt 端 BlackHoleCore 的控制部分：applyAndStart / stopAll / checkIdle / syncRippleProcess。
@MainActor
final class BlackHoleControls: ObservableObject {
    let config = ConfigStore()
    let renderer = RendererController()

    @Published private(set) var enabled = false
    @Published private(set) var idleSummary: String?
    @Published private(set) var hasEmergencyShortcut = false
    @Published private(set) var permissionGranted = CGPreflightScreenCaptureAccess()
    @Published private(set) var autoStartStatus: String?

    private var tick = 0
    private var pendingRestart: DispatchWorkItem?
    private var subscriptions = Set<AnyCancellable>()

    init() {
        // 子对象的变化要刷新面板。
        config.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        renderer.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
    }

    var isRendering: Bool { renderer.state == .running }
    var failure: String? { renderer.failure }

    /// 原版“启动”按钮 applyAndStart 与“停止”按钮 stopAll。
    func setEnabled(_ on: Bool) {
        if !on {
            enabled = false
            idleSummary = nil
            renderer.stop()
            return
        }
        config.save()
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        enabled = true
        if config.triggerMode == 0 {
            renderer.start(userInitiated: true)
        } else {
            renderer.stop()
            idleSummary = "等待空闲…"
        }
    }

    /// 原版“预览浮现”：系统未启动时播放一次完整的出现 / 停留 / 消失。
    func previewEmergence() {
        guard !enabled, !renderer.isRunning else { return }
        config.save()
        renderer.start(emergencePreview: true, userInitiated: true)
    }

    /// 设置改动立即写回配置文件。渲染器每 0.25 秒会自行重读波纹、盘面样式与浮现等待时间；
    /// 其它参数只在启动时读取，所以运行中改动时重启渲染器（原版“停止后重启”）。
    func settingsChanged(restart: Bool = true) {
        config.save()
        guard restart, renderer.isRunning else { return }
        pendingRestart?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.renderer.restart() }
        pendingRestart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func setTriggerMode(_ mode: Int) {
        config.triggerMode = mode
        config.save()
        guard enabled else { return }
        setEnabled(true)
    }

    func setAutoStart(_ on: Bool) {
        config.autoStart = on
        config.save()
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            autoStartStatus = nil
        } catch {
            autoStartStatus = "开机自启动更新失败：\(error.localizedDescription)"
        }
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func enableEmergencyShortcut() { hasEmergencyShortcut = true }

    /// 每 0.5 秒：波纹进程同步（原版 500ms 定时器）；每 1 秒：空闲检测（原版 1000ms 定时器）。
    func update() {
        tick += 1
        renderer.syncRipple(allowed: config.rippleMode == 1)
        guard tick % 2 == 0 else { return }
        if tick % 10 == 0 { permissionGranted = CGPreflightScreenCaptureAccess() }
        guard enabled else { return }

        // 锁屏期间不启动渲染器，已有的渲染器也停掉（原版 WTS_SESSION_LOCK 处理）。
        if IdleDetector.screenLocked() {
            if renderer.isRunning { renderer.stop() }
            return
        }
        if config.triggerMode == 0 {
            // 始终显示：渲染器因显示器变化等原因退出后重新拉起（原版 monitor 的 MonitorSpawn）。
            if !renderer.isRunning && renderer.state == .stopped { renderer.start(userInitiated: false) }
            return
        }
        let result = IdleDetector.evaluate(whitelist: config.idleWhitelist, mediaHints: config.idleMediaHints,
                                           forceBlocklist: config.idleForceBlocklist, videoAsIdle: config.videoAsIdle)
        idleSummary = result.summary
        let idle = IdleDetector.idleSeconds() >= Double(config.idleSeconds)
        if idle && !result.blocked {
            if !renderer.isRunning && renderer.state == .stopped { renderer.start(userInitiated: false) }
        } else if renderer.isRunning && renderer.state != .stopping {
            renderer.stop()
        }
    }

    func shutdown() {
        renderer.terminateAllSynchronously()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controls = BlackHoleControls()
    private var statusItem: NSStatusItem?
    private lazy var panel: BlackHolePanel = {
        let panel = BlackHolePanel(contentRect: NSRect(x: 0, y: 0, width: 372, height: 560),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        panel.title = "Black Hole"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .modalPanel
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]

        let contentBounds = NSRect(origin: .zero, size: panel.frame.size)
        let host = NSHostingView(rootView: BlackHoleMenuView(controls: controls, config: controls.config))
        host.frame = contentBounds
        host.autoresizingMask = [.width, .height]
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: contentBounds)
            glass.cornerRadius = 24
            glass.contentView = host
            panel.contentView = glass
        } else {
            let material = NSVisualEffectView(frame: contentBounds)
            material.material = .popover
            material.blendingMode = .behindWindow
            material.state = .active
            material.wantsLayer = true
            material.layer?.cornerRadius = 24
            material.layer?.masksToBounds = true
            host.frame = material.bounds
            material.addSubview(host)
            panel.contentView = material
        }
        return panel
    }()
    private var timer: Timer?
    private var hotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "Black Hole")
        }

        installQuitMenu()
        installEmergencyShortcut()
        installStatusMenu()

        let watch = Timer(timeInterval: 0.5, target: self, selector: #selector(update), userInfo: nil, repeats: true)
        RunLoop.main.add(watch, forMode: .common)
        timer = watch

        DispatchQueue.main.async {
            // 开机自启时直接进入上次的运行状态，不弹出面板（原版 launchMinimized）。
            if self.controls.config.autoStart {
                self.controls.setEnabled(true)
            } else {
                self.showPanel()
            }
            if ProcessInfo.processInfo.environment["BLACKHOLE_AUTOSTART"] != nil {
                self.panel.orderOut(nil)
                self.controls.setEnabled(true)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showPanel()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
        controls.shutdown()
    }

    @objc private func update() {
        controls.update()
        refreshStatusMenu()
    }

    @objc private func togglePanel() {
        if panel.isVisible { panel.orderOut(nil) }
        else { showPanel() }
    }

    @objc private func toggleSystem() {
        controls.setEnabled(!controls.enabled)
    }

    private func showPanel() {
        if let screen = statusItem?.button?.window?.screen ?? NSScreen.main {
            let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 6)
            let width = min(372, bounds.width)
            let height = min(560, bounds.height)
            var left = bounds.maxX - width
            var top = bounds.maxY
            if let button = statusItem?.button, let window = button.window {
                let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
                // Before the status item joins Control Center it can report a placeholder frame.
                if anchor.midY >= bounds.maxY - 20, screen.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) {
                    left = max(bounds.minX, min(anchor.midX - width / 2, bounds.maxX - width))
                    top = min(anchor.minY - 5, bounds.maxY)
                }
            }
            panel.setFrame(NSRect(x: left, y: max(bounds.minY, top - height), width: width, height: height),
                           display: false)
        } else {
            panel.center()
        }
        if #available(macOS 14.0, *) {
            NSApplication.shared.activate()
        } else {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        panel.makeKeyAndOrderFront(nil)
        if !panel.isVisible { panel.orderFrontRegardless() }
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

    private var systemItem: NSMenuItem?

    private func installStatusMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "显示 / 隐藏面板", action: #selector(togglePanel), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let system = menu.addItem(withTitle: "启动黑洞", action: #selector(toggleSystem), keyEquivalent: "")
        system.target = self
        systemItem = system
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApplication.shared
        menu.addItem(quit)
        statusItem?.menu = menu
    }

    private func refreshStatusMenu() {
        systemItem?.title = controls.enabled ? "停止黑洞" : "启动黑洞"
        statusItem?.button?.image = NSImage(systemSymbolName: controls.isRendering ? "circle.circle.fill" : "circle.circle",
                                            accessibilityDescription: "Black Hole")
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
        if controls.enabled { controls.setEnabled(false) }
    }
}

final class BlackHolePanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        orderOut(sender)
    }
}
