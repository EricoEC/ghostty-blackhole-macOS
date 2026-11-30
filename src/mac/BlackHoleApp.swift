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
        app.setActivationPolicy(.accessory) // 菜单栏桌宠应用，不在 Dock 显示
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class BlackHoleControls: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var isRendering = false
    @Published private(set) var status: String?
    @Published private(set) var hasEmergencyShortcut = false

    private var config = BlackHoleConfig()

    init() {
        BlackHole_GetDefaultConfig(&config)
    }

    func setEnabled(_ enabled: Bool) {
        if !enabled {
            stop()
            return
        }
        self.enabled = true
        BlackHole_SetVisible(true)
        update()
    }

    func apply(_ config: BlackHoleConfig) {
        self.config = config
        if enabled { update() }
    }

    func stop(message: String? = nil) {
        enabled = false
        isRendering = false
        BlackHole_Stop()
        setStatus(message)
    }

    func hidePet() {
        BlackHole_SetVisible(false)
        isRendering = false
    }

    func centerPet() {
        BlackHole_CenterPet()
        if enabled { BlackHole_SetVisible(true) }
    }

    func enableEmergencyShortcut() {
        hasEmergencyShortcut = true
    }

    func reportSwallowed(_ count: Int) {
        setStatus(count == 1 ? "吞掉了 1 个文件，已放进废纸篓。" : "吞掉了 \(count) 个文件，已放进废纸篓。")
    }

    func update() {
        guard enabled else { return }
        if let error = BlackHole_GetError() {
            stop(message: String(cString: error))
            return
        }

        let state = BlackHole_GetState()
        switch state {
        case BlackHoleStateStopped:
            if BlackHole_Start(&config) {
                setStatus(nil)
            } else {
                let message = BlackHole_GetError().map { String(cString: $0) }
                stop(message: message ?? "桌宠启动失败。")
            }
        case BlackHoleStateStarting, BlackHoleStateRunning:
            BlackHole_UpdateConfig(&config)
            if isRendering != (state == BlackHoleStateRunning) {
                isRendering = state == BlackHoleStateRunning
            }
            if state == BlackHoleStateRunning { setStatus(nil) }
        default:
            break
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
    private lazy var panel: BlackHolePanel = {
        let panel = BlackHolePanel(contentRect: NSRect(x: 0, y: 0, width: 372, height: 522),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        panel.title = "黑洞桌宠"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .modalPanel
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]

        let contentBounds = NSRect(origin: .zero, size: panel.frame.size)
        let host = NSHostingView(rootView: BlackHoleMenuView(controls: controls))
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
            button.image = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "黑洞桌宠")
            button.action = #selector(togglePanel)
            button.target = self
        }

        installQuitMenu()
        installEmergencyShortcut()
        installStatusMenu()

        NotificationCenter.default.addObserver(self, selector: #selector(petSwallowed(_:)),
                                               name: Notification.Name("BlackHolePetDidSwallow"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)

        let watch = Timer(timeInterval: 0.3, target: self, selector: #selector(update), userInfo: nil, repeats: true)
        RunLoop.main.add(watch, forMode: .common)
        timer = watch

        DispatchQueue.main.async {
            self.showPanel()
            // 调试/自检入口：BLACKHOLE_AUTOSTART=1 直接亮起桌宠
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
        controls.stop()
    }

    @objc private func update() {
        controls.update()
    }

    @objc private func petSwallowed(_ note: Notification) {
        let count = (note.userInfo?["count"] as? NSNumber)?.intValue ?? 0
        controls.reportSwallowed(count)
        // An absorbed file should also make the pet reappear.
        if !controls.enabled {
            controls.setEnabled(true)
        }
    }

    @objc private func screensChanged(_ note: Notification) {
        // Nothing to restart: the pet window is repositioned by the engine and
        // survives display changes. Only make sure it is still owned on screen.
        controls.centerPet()
    }

    @objc private func togglePanel() {
        if panel.isVisible { panel.orderOut(nil) }
        else { showPanel() }
    }

    private func showPanel() {
        if let screen = statusItem?.button?.window?.screen ?? NSScreen.main {
            let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 6)
            let width = min(372, bounds.width)
            let height = min(522, bounds.height)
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

    private func installStatusMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "显示 / 隐藏面板", action: #selector(togglePanel), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "桌宠居中", action: #selector(centerPet), keyEquivalent: "").target = self
        menu.addItem(withTitle: "收起桌宠", action: #selector(hidePet), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApplication.shared
        menu.addItem(quit)
        statusItem?.menu = menu
        if let button = statusItem?.button {
            button.action = nil
            button.target = nil
        }
    }

    @objc private func centerPet() {
        controls.centerPet()
    }

    @objc private func hidePet() {
        controls.hidePet()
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
        if controls.enabled { controls.stop(message: "已通过 ⌘⇧Esc 收起桌宠。") }
    }
}


final class BlackHolePanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        orderOut(sender)
    }
}
