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
            pendingRestart?.cancel()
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
        let window = BlackHolePanel(contentRect: NSRect(x: 0, y: 0, width: 490, height: 530),
                                    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Black Hole 设置"
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = false
        window.level = .normal
        window.hidesOnDeactivate = false
        window.contentView = NSHostingView(rootView: BlackHoleMenuView(controls: controls, config: controls.config))
        window.contentMinSize = NSSize(width: 430, height: 360)
        window.center()
        window.setFrameAutosaveName("BlackHoleSettings")
        return window
    }()
    private let symbol = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
        NSColor.black.setStroke()
        let ring = NSBezierPath()
        ring.lineWidth = 2
        for angle in [20.0, 200.0] {
            ring.appendArc(withCenter: NSPoint(x: 11, y: 9), radius: 6.6, startAngle: angle, endAngle: angle + 140)
            ring.stroke()
            ring.removeAllPoints()
        }
        let disk = NSBezierPath()
        disk.move(to: NSPoint(x: 0, y: 3))
        disk.curve(to: NSPoint(x: 22, y: 15), controlPoint1: NSPoint(x: 6, y: 11), controlPoint2: NSPoint(x: 16, y: 7))
        disk.curve(to: NSPoint(x: 0, y: 3), controlPoint1: NSPoint(x: 16, y: 7), controlPoint2: NSPoint(x: 6, y: 11))
        disk.lineWidth = 2.1
        disk.stroke()
        return true
    }
    private var timer: Timer?
    private var hotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            symbol.isTemplate = true
            button.image = symbol
            button.setAccessibilityLabel("Black Hole")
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
            }
            if ProcessInfo.processInfo.environment["BLACKHOLE_AUTOSTART"] != nil {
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

    @objc private func toggleSystem() {
        controls.setEnabled(!controls.enabled)
    }

    @objc private func showPanel() {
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
        menu.addItem(withTitle: "Black Hole", action: nil, keyEquivalent: "")
        let system = menu.addItem(withTitle: "启动黑洞", action: #selector(toggleSystem), keyEquivalent: "")
        system.target = self
        systemItem = system
        menu.addItem(withTitle: "设置…", action: #selector(showPanel), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "屏幕录制权限…", action: #selector(openPrivacy), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 Black Hole", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApplication.shared
        menu.addItem(quit)
        statusItem?.menu = menu
    }

    private func refreshStatusMenu() {
        systemItem?.title = controls.enabled ? "停止黑洞" : "启动黑洞"
        let state = controls.failure != nil ? "启动异常" : controls.isRendering ? "运行中" : controls.enabled ? "等待中" : "已停止"
        statusItem?.menu?.items.first?.title = "Black Hole · " + state
        statusItem?.button?.toolTip = "Black Hole · " + state
    }

    @objc private func openPrivacy() { controls.openScreenRecordingSettings() }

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
        controls.setEnabled(false)
    }
}

final class BlackHolePanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}
