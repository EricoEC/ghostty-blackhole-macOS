import Foundation

/// 原版 BlackHoleCore 的进程管理部分：启动 / 停止 `--render` 渲染器与 `--ripple-only` 波纹进程，
/// 并按原版 RendererStartupDiagnostics 的方式读渲染器日志判断启动是否成功。
@MainActor
final class RendererController: ObservableObject {
    enum State: Equatable { case stopped, starting, running, stopping }

    @Published private(set) var state: State = .stopped
    @Published private(set) var failure: String?

    private var process: Process?
    private var rippleProcess: Process?
    private var startupTimer: Timer?
    private var startupBegan = Date()
    private var afterStop: [() -> Void] = []
    private(set) var failureLatched = false

    private let executable: URL = Bundle.main.bundleURL
        .appendingPathComponent("Contents/MacOS/blackhole-renderer")
    private var logURL: URL { ConfigStore.directory.appendingPathComponent("blackhole_debug.txt") }

    var isRunning: Bool { process?.isRunning == true }

    // MARK: - Renderer

    func start(emergencePreview: Bool = false, userInitiated: Bool) {
        stopRipple()
        if !userInitiated && failureLatched { return }
        if isRunning || state == .stopping { return }
        if userInitiated { failureLatched = false; failure = nil }

        // 先删除上一次的日志，避免把旧的 "[OK] Ready" 误判为本次启动成功。
        try? FileManager.default.removeItem(at: logURL)
        let process = Process()
        process.executableURL = executable
        process.arguments = emergencePreview ? ["--render", "--emergence-preview"] : ["--render"]
        process.currentDirectoryURL = ConfigStore.directory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            let code = finished.terminationStatus
            let reason = finished.terminationReason
            Task { @MainActor in self?.rendererExited(finished, code: code, crashed: reason == .uncaughtSignal) }
        }
        do {
            try process.run()
        } catch {
            fail("渲染器无法启动：\(error.localizedDescription)")
            return
        }
        self.process = process
        state = .starting
        startupBegan = Date()
        startupTimer?.invalidate()
        startupTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollStartup() }
        }
    }

    /// 原版 terminateRendererProcess：先请求关闭（渲染器播放湮灭动画），3 秒后仍未退出则强制结束。
    func stop(then completion: (() -> Void)? = nil) {
        startupTimer?.invalidate()
        startupTimer = nil
        guard let process, process.isRunning else {
            state = .stopped
            completion?()
            return
        }
        if let completion { afterStop.append(completion) }
        if state == .stopping { return }
        state = .stopping
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    func restart() {
        stop { [weak self] in self?.start(userInitiated: true) }
    }

    private func rendererExited(_ finished: Process, code: Int32, crashed: Bool) {
        guard finished === process else { return }
        process = nil
        startupTimer?.invalidate()
        startupTimer = nil
        let wasStarting = state == .starting
        state = .stopped
        if wasStarting {
            // 启动阶段退出：读日志给出具体原因（原版 consumeRendererStartupLog / processFinished）。
            fail(startupDiagnostic() ?? (crashed ? "渲染器启动时崩溃。" : "渲染器启动后立即退出（退出码 \(code)）。"))
        } else if crashed {
            fail("渲染器异常结束。")
        }
        let callbacks = afterStop
        afterStop.removeAll()
        callbacks.forEach { $0() }
    }

    private func pollStartup() {
        guard state == .starting else { startupTimer?.invalidate(); return }
        let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        if log.contains("[OK] Ready") {
            state = .running
            startupTimer?.invalidate()
            startupTimer = nil
        } else if let diagnostic = startupDiagnostic(from: log) {
            fail(diagnostic)
            stop()
        } else if Date().timeIntervalSince(startupBegan) >= 8 {
            fail("渲染器启动超时（8 秒内未就绪）。日志：\(logURL.path)")
            stop()
        }
    }

    private func startupDiagnostic(from text: String? = nil) -> String? {
        let log = text ?? (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        guard let line = log.components(separatedBy: .newlines)
            .first(where: { $0.hasPrefix("[FAIL]") || $0.hasPrefix("[CRITICAL]") }) else { return nil }
        if line.contains("ScreenCaptureKit") || line.contains("No desktop frame") {
            return "需要“屏幕与系统音频录制”权限：在系统设置 › 隐私与安全性中允许 Black Hole，然后重新打开开关。"
        }
        return "\(line)\n日志：\(logURL.path)"
    }

    private func fail(_ message: String) {
        failureLatched = true
        failure = message
    }

    // MARK: - Ripple-only process（原版 syncRippleProcess）

    func syncRipple(allowed: Bool) {
        guard allowed, !isRunning, state != .starting, state != .stopping else {
            stopRipple()
            return
        }
        if rippleProcess?.isRunning == true { return }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--render", "--ripple-only", "--parent-pid", String(getpid())]
        process.currentDirectoryURL = ConfigStore.directory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil { rippleProcess = process }
    }

    func stopRipple() {
        guard let rippleProcess, rippleProcess.isRunning else { self.rippleProcess = nil; return }
        rippleProcess.terminate()
        // 与原版一样同步等待（最多 1.5 秒），保证随后启动的主渲染器拿到单实例锁。
        let deadline = Date().addingTimeInterval(1.5)
        while rippleProcess.isRunning && Date() < deadline { usleep(10_000) }
        if rippleProcess.isRunning { kill(rippleProcess.processIdentifier, SIGKILL); rippleProcess.waitUntilExit() }
        self.rippleProcess = nil
    }

    func terminateAllSynchronously() {
        stopRipple()
        guard let process, process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning && Date() < deadline { usleep(10_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}
