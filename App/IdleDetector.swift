import AppKit
import CoreGraphics
import IOKit.pwr_mgt

/// 原版 BlackHoleCore::checkIdle 的视频 / 游戏检测，按同样的层级翻译到 macOS：
///   GetLastInputInfo                    -> CGEventSource 空闲秒数
///   排除桌面 / 系统外壳 / 黑洞自身       -> Finder、本 App
///   D3D 独占全屏 / 无边框全屏            -> 前台应用有覆盖整块屏幕的窗口
///   Steam / Xbox 游戏记录               -> 应用类别为游戏，或位于 steamapps 中
///   进程名分类 + 名单                   -> 可执行文件名与 Bundle ID 的子串匹配（同原版）
///   浏览器窗口标题关键词                 -> 窗口标题（录屏权限下可读）
///   媒体会话 / 应用音频峰值              -> 该应用（或 coreaudiod 代其）持有的防休眠断言
struct IdleDetector {
    struct Result {
        var blocked: Bool
        var summary: String
    }

    static func idleSeconds() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState,
                                                eventType: CGEventType(rawValue: ~0)!)
    }

    static func screenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    static func evaluate(whitelist: [String], mediaHints: [String], forceBlocklist: [String],
                         videoAsIdle: Bool) -> Result {
        var watchingVideo = false
        var forceBlocked = false
        var reason = "未发现可靠媒体或游戏信号"
        var foreground = ""

        check: do {
            guard let app = NSWorkspace.shared.frontmostApplication else {
                reason = "未检测到前台窗口"
                break check
            }
            // 第1层: 排除桌面、系统外壳和黑洞自己。
            if app.processIdentifier == getpid() || app.bundleIdentifier == "com.apple.finder" {
                reason = "桌面，允许触发"
                break check
            }
            let name = processName(app)
            foreground = app.localizedName ?? name

            // 白名单：前台时忽略媒体与游戏检测。
            if matches(whitelist, name) {
                reason = "命中始终允许触发名单"
                break check
            }
            if matches(forceBlocklist, name) {
                forceBlocked = true
                reason = "命中前台强制不触发名单"
                break check
            }
            // 第2、3层: 全屏应用（含原生全屏空间与无边框全屏）。
            if hasFullscreenWindow(pid: app.processIdentifier) {
                watchingVideo = true
                reason = "全屏应用"
                break check
            }
            if isGame(app) {
                watchingVideo = true
                reason = "游戏应用"
                break check
            }
            // 第4层: 进程名分类。
            let isDedicatedVideoPlayer = matches(mediaHints, name)
            let isBrowser = ["chrome", "msedge", "firefox", "opera", "brave", "safari",
                             "com.microsoft.edgemac", "company.thebrowser", "vivaldi"].contains { name.contains($0) }
            if !isDedicatedVideoPlayer && !isBrowser { break check }

            // 浏览器: 需要窗口标题含视频关键词（与原版关键词表相同）。
            if isBrowser {
                let title = frontWindowTitle(pid: app.processIdentifier)
                let keywords = ["YouTube", "Youtube", "youtube", "Bilibili", "bilibili", "哔哩", "视频", "Video",
                                "播放", "Netflix", "爱奇艺", "优酷", "腾讯", "抖音", "电影", "Movie", "直播", "Live"]
                if !keywords.contains(where: { title.contains($0) }) { break check }
            }

            // 第5、6层: 媒体确实在播放。
            if appIsPlayingMedia(app) {
                watchingVideo = true
                reason = "媒体应用正在播放"
            }
        }

        // videoAsIdle: 视频播放时不阻止黑洞触发
        let blocked = forceBlocked || (watchingVideo && !videoAsIdle)
        if watchingVideo && videoAsIdle && !forceBlocked { reason += "，已按设置允许触发" }
        return Result(blocked: blocked, summary: foreground.isEmpty ? reason : "\(foreground) · \(reason)")
    }

    // MARK: - Helpers

    /// 原版用小写的进程可执行文件名做子串匹配；这里再拼上 Bundle ID，便于用 ID 精确命中。
    private static func processName(_ app: NSRunningApplication) -> String {
        let executable = app.executableURL?.lastPathComponent ?? app.localizedName ?? ""
        return "\(executable) \(app.bundleIdentifier ?? "")".lowercased()
    }

    private static func matches(_ list: [String], _ name: String) -> Bool {
        list.contains { !$0.isEmpty && name.localizedCaseInsensitiveContains($0) }
    }

    private static func windows(pid: pid_t) -> [[String: Any]] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.filter {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }
    }

    private static func hasFullscreenWindow(pid: pid_t) -> Bool {
        guard let primary = NSScreen.screens.first else { return false }
        // CGWindow 的边界使用左上原点坐标。
        let screens = NSScreen.screens.map { screen -> CGRect in
            CGRect(x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY,
                   width: screen.frame.width, height: screen.frame.height)
        }
        for window in windows(pid: pid) {
            guard let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { continue }
            if screens.contains(where: { bounds.insetBy(dx: -1, dy: -1).contains($0) }) { return true }
        }
        return false
    }

    private static func isGame(_ app: NSRunningApplication) -> Bool {
        if let path = app.bundleURL?.path.lowercased(), path.contains("/steamapps/") { return true }
        guard let url = app.bundleURL, let info = Bundle(url: url)?.infoDictionary,
              let category = info["LSApplicationCategoryType"] as? String else { return false }
        return category.contains("games")
    }

    private static func frontWindowTitle(pid: pid_t) -> String {
        windows(pid: pid).compactMap { $0[kCGWindowName as String] as? String }.first ?? ""
    }

    /// 媒体在播放的进程：显式持有防显示器休眠断言（视频播放），
    /// 或 coreaudiod 代其持有的防系统休眠断言（音频输出）。
    private static func mediaProcessIDs() -> Set<pid_t> {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let byProcess = unmanaged?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        var pids = Set<pid_t>()
        for (owner, assertions) in byProcess {
            for assertion in assertions {
                let type = assertion["AssertType"] as? String ?? ""
                guard type == "PreventUserIdleDisplaySleep" || type == "NoDisplaySleepAssertion"
                        || type == "PreventUserIdleSystemSleep" || type == "NoIdleSleepAssertion" else { continue }
                if let onBehalf = assertion["AssertionOnBehalfOfPID"] as? NSNumber {
                    pids.insert(onBehalf.int32Value)
                } else if type == "PreventUserIdleDisplaySleep" || type == "NoDisplaySleepAssertion" {
                    pids.insert(owner.int32Value)
                }
            }
        }
        return pids
    }

    private static func appIsPlayingMedia(_ app: NSRunningApplication) -> Bool {
        let bundlePath = app.bundleURL?.path
        let isSafari = app.bundleIdentifier == "com.apple.Safari"
        for pid in mediaProcessIDs() where pid != getpid() {
            if pid == app.processIdentifier { return true }
            // 浏览器与 Electron 应用由子进程播放：按可执行文件所在的 App 归属匹配（原版按进程名匹配）。
            guard let path = executablePath(pid: pid) else { continue }
            if let bundlePath, path.hasPrefix(bundlePath + "/") { return true }
            if isSafari && path.contains("/WebKit.framework/") { return true }
        }
        return false
    }

    private static func executablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }
}
