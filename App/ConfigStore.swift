import Foundation

/// 原版 Qt 端 BlackHoleCore 的配置部分：读写渲染器使用的同一批文本文件，
/// 字段顺序、数字精度与原版 saveConfig / saveAdvancedConfig / saveIdleListConfig 逐项一致。
@MainActor
final class ConfigStore: ObservableObject {
    /// 渲染器工作目录：配置可写，着色器由渲染器以符号链接接入。
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("BlackHole", isDirectory: true)
    }()

    struct Preset {
        var name: String
        var values: String   // 14 个参数，原样保存
    }

    // ---- blackhole_presets.txt 第 2 行 ----
    @Published var triggerMode = 0          // 0 始终显示，1 空闲触发（原版 m_displayMode）
    @Published var idleSeconds = 60
    @Published var slotSeconds = 5.3
    @Published var playMode = 1             // 0 顺序，1 循环，2 随机
    @Published var videoAsIdle = false
    @Published var autoStart = false
    @Published var fixedSize = false
    @Published var fixedLevel = 1.0
    var captureMode = -1
    @Published var screenTarget = 0         // 0 主屏，1 副屏，3 一屏一黑洞
    @Published private(set) var presets: [Preset] = []

    // ---- blackhole_advanced.txt ----
    @Published var rippleMode = 0           // 0 关闭，1 常驻，2 仅黑洞显示时
    @Published var rippleAmplitude = 1.0
    @Published var rippleOscillations = 1
    @Published var rippleSpread = 1         // 0 弹性按压，1 向外扩散，2 向内收拢
    @Published var emergenceEnabled = false
    @Published var emergenceWaitMin = 10
    @Published var emergenceWaitMax = 25
    @Published var diskRenderMode = 0       // 0 柔化，1 线条化，2 边缘柔滑
    @Published var followMouse = false
    @Published var mouseInertia = 0.30
    @Published var limitMouseOvershoot = true
    @Published var spawnPosition = 0
    @Published var movementSpeed = 0.3
    @Published var animationSpeed = 1
    @Published var lightingEffect = false
    @Published var consumptionFormula = true
    @Published var distortion = 1.0
    @Published var allowRecordingCapture = false
    @Published var holeSize = 1.0
    @Published var growEnabled = true
    @Published var initialSize = 0.05
    @Published var frameRateLimit = 0
    var overrideDiskGain = -1.0
    var overrideDiskTemp = -1.0
    var overrideExposure = -1.0
    var overrideStarGain = -1.0
    var overrideDiskIncl = -1.0

    // ---- blackhole_idlelist.txt ----
    @Published var idleWhitelist: [String] = []
    @Published var idleMediaHints: [String] = ConfigStore.defaultMediaHints
    @Published var idleForceBlocklist: [String] = []

    /// 原版 DefaultMediaHints，加上 macOS 上对应的播放器与浏览器。
    static let defaultMediaHints = [
        "vlc", "mpv", "potplayer", "mpc", "wmplayer",
        "bilibili", "bili", "iqiyi", "youku", "mgtv", "douyin", "kuaishou",
        "哔哩哔哩", "爱奇艺", "优酷", "芒果", "抖音", "快手", "腾讯视频",
        "qqlive", "nvidia", "chrome", "msedge", "firefox", "opera", "brave",
        "steam", "epic", "ubisoft", "ubiconnect", "eaapp", "origin",
        "battlenet", "riot", "gog", "xbox", "gamebar",
        "iina", "quicktime", "infuse", "movist", "elmedia", "com.apple.tv", "netflix",
        "safari", "com.microsoft.edgemac", "company.thebrowser", "vivaldi"
    ]

    /// 效果模式：原版 effectMode = 常规 / 持续吞噬 / 随机浮现。
    var effectMode: Int {
        get { lightingEffect ? 1 : (emergenceEnabled ? 2 : 0) }
        set {
            lightingEffect = newValue == 1
            emergenceEnabled = newValue == 2
        }
    }

    init() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        load()
    }

    private func url(_ name: String) -> URL { Self.directory.appendingPathComponent(name) }

    private func readText(_ name: String) -> String? {
        if let text = try? String(contentsOf: url(name), encoding: .utf8) { return text }
        // 首次运行：使用随 App 分发的原版默认配置。
        if let bundled = Bundle.main.url(forResource: (name as NSString).deletingPathExtension, withExtension: "txt") {
            return try? String(contentsOf: bundled, encoding: .utf8)
        }
        return nil
    }

    // MARK: - Load

    func load() {
        loadPresets()
        loadAdvanced()
        loadIdleLists()
    }

    private func loadPresets() {
        guard let text = readText("blackhole_presets.txt") else { return }
        let lines = text.components(separatedBy: .newlines)
        guard lines.count >= 3, lines[0].contains("v4") else { return }
        let fields = lines[1].split(separator: " ").map(String.init)
        func int(_ i: Int, _ fallback: Int) -> Int { i < fields.count ? Int(fields[i]) ?? fallback : fallback }
        func dbl(_ i: Int, _ fallback: Double) -> Double { i < fields.count ? Double(fields[i]) ?? fallback : fallback }
        triggerMode = int(0, 0) == 1 ? 1 : 0
        idleSeconds = max(1, int(1, 60))
        slotSeconds = dbl(2, 5.3)
        playMode = int(3, 1)
        videoAsIdle = int(4, 0) != 0
        autoStart = int(5, 0) != 0
        fixedSize = int(6, 0) != 0
        fixedLevel = dbl(7, 1.0)
        captureMode = int(8, -1)
        screenTarget = int(9, 0)
        let count = Int(lines[2].trimmingCharacters(in: .whitespaces)) ?? 0
        var loaded: [Preset] = []
        var index = 3
        while loaded.count < count, index + 1 < lines.count {
            loaded.append(Preset(name: lines[index], values: lines[index + 1]))
            index += 2
        }
        if !loaded.isEmpty { presets = loaded }
    }

    private func loadAdvanced() {
        guard let text = readText("blackhole_advanced.txt") else { return }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq])
            let value = String(line[line.index(after: eq)...])
            let number = Double(value) ?? 0
            switch key {
            case "rippleMode": rippleMode = Int(number)
            case "rippleAmplitude": rippleAmplitude = min(max(number, 0), 2)
            case "rippleOscillations": rippleOscillations = min(max(Int(number), 1), 6)
            case "rippleSpread": rippleSpread = min(max(Int(number), 0), 2)
            case "emergenceEnabled": emergenceEnabled = number != 0
            case "emergenceWaitMin": emergenceWaitMin = Int(number)
            case "emergenceWaitMax": emergenceWaitMax = Int(number)
            case "diskRenderMode": diskRenderMode = min(max(Int(number), 0), 2)
            case "followMouse": followMouse = number != 0
            case "mouseInertia": mouseInertia = min(max(number, 0), 1)
            case "limitMouseOvershoot": limitMouseOvershoot = number != 0
            case "videoAsIdle": videoAsIdle = number != 0
            case "spawnPosition": spawnPosition = min(max(Int(number), 0), 4)
            case "movementSpeed": movementSpeed = min(max(number, 0), 3)
            case "animationSpeed": animationSpeed = max(Int(number), 1)
            case "lightingEffect": lightingEffect = number != 0
            case "consumptionFormula": consumptionFormula = number != 0
            case "distortion": distortion = max(number, 0)
            case "allowRecordingCapture": allowRecordingCapture = number != 0
            case "holeSize": holeSize = number > 0 ? number : 1.0
            case "growEnabled": growEnabled = number != 0
            case "initialSize": initialSize = min(max(number, 0.01), 1)
            case "frameRateLimit": frameRateLimit = Int(number)
            case "diskGain": overrideDiskGain = number
            case "diskTemp": overrideDiskTemp = number
            case "exposure": overrideExposure = number
            case "starGain": overrideStarGain = number
            case "diskIncl": overrideDiskIncl = number
            default: break
            }
        }
        if lightingEffect { emergenceEnabled = false }
    }

    private func loadIdleLists() {
        guard let text = readText("blackhole_idlelist.txt") else { return }
        enum Section { case white, hints, force }
        var white: [String] = [], hints: [String] = [], force: [String] = []
        var current: Section?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            switch line {
            case "[whitelist]": current = .white
            case "[mediaHints]", "[blacklist]": current = .hints
            case "[forceBlocklist]": current = .force
            case "[/whitelist]", "[/mediaHints]", "[/blacklist]", "[/forceBlocklist]": current = nil
            default:
                switch current {
                case .white: white.append(line)
                case .hints: hints.append(line)
                case .force: force.append(line)
                case nil: break
                }
            }
        }
        idleWhitelist = white
        idleMediaHints = hints.isEmpty ? Self.defaultMediaHints : hints
        idleForceBlocklist = force
    }

    // MARK: - Save

    func save() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        savePresets()
        saveAdvanced()
        saveIdleLists()
    }

    private func write(_ text: String, to name: String) {
        try? text.write(to: url(name), atomically: true, encoding: .utf8)
    }

    private func savePresets() {
        var out = "# Blackhole Presets v4\n"
        out += String(format: "%ld %ld %.3f %ld %ld %ld %ld %.3f %ld %ld\n",
                      triggerMode, idleSeconds, slotSeconds, playMode, videoAsIdle ? 1 : 0, autoStart ? 1 : 0,
                      fixedSize ? 1 : 0, fixedLevel, captureMode, screenTarget)
        out += "\(presets.count)\n"
        for preset in presets { out += "\(preset.name)\n\(preset.values)\n" }
        write(out, to: "blackhole_presets.txt")
    }

    private func saveAdvanced() {
        func f(_ value: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", value) }
        var out = "# Blackhole Advanced Settings v1\n"
        out += "rippleMode=\(rippleMode)\n"
        out += "rippleAmplitude=\(f(rippleAmplitude, 3))\n"
        out += "rippleOscillations=\(rippleOscillations)\n"
        out += "rippleSpread=\(rippleSpread)\n"
        out += "emergenceEnabled=\(emergenceEnabled ? 1 : 0)\n"
        out += "emergenceWaitMin=\(emergenceWaitMin)\n"
        out += "emergenceWaitMax=\(emergenceWaitMax)\n"
        out += "diskRenderMode=\(diskRenderMode)\n"
        out += "followMouse=\(followMouse ? 1 : 0)\n"
        out += "mouseInertia=\(f(mouseInertia, 2))\n"
        out += "limitMouseOvershoot=\(limitMouseOvershoot ? 1 : 0)\n"
        out += "videoAsIdle=\(videoAsIdle ? 1 : 0)\n"
        out += "spawnPosition=\(spawnPosition)\n"
        out += "movementSpeed=\(f(movementSpeed, 1))\n"
        out += "animationSpeed=\(animationSpeed)\n"
        out += "lightingEffect=\(lightingEffect ? 1 : 0)\n"
        out += "consumptionFormula=\(consumptionFormula ? 1 : 0)\n"
        out += "distortion=\(f(distortion, 2))\n"
        out += "allowRecordingCapture=\(allowRecordingCapture ? 1 : 0)\n"
        out += "holeSize=\(f(holeSize, 2))\n"
        out += "growEnabled=\(growEnabled ? 1 : 0)\n"
        out += "initialSize=\(f(initialSize, 2))\n"
        out += "frameRateLimit=\(frameRateLimit)\n"
        out += "holeRadius=\(abs(holeSize - 1.0) < 0.0001 ? "-1.0" : f(0.08 * holeSize, 3))\n"
        out += "diskGain=\(f(overrideDiskGain, 3))\n"
        out += "diskTemp=\(f(overrideDiskTemp, 1))\n"
        out += "exposure=\(f(overrideExposure, 3))\n"
        out += "spd=\(animationSpeed == 1 ? "-1.0" : f(Double(animationSpeed), 3))\n"
        out += "starGain=\(f(overrideStarGain, 3))\n"
        out += "diskIncl=\(f(overrideDiskIncl, 3))\n"
        write(out, to: "blackhole_advanced.txt")
    }

    private func saveIdleLists() {
        var out = "# Blackhole Idle Lists v2\n[whitelist]\n"
        idleWhitelist.forEach { out += "\($0)\n" }
        out += "[/whitelist]\n[mediaHints]\n"
        idleMediaHints.forEach { out += "\($0)\n" }
        out += "[/mediaHints]\n[forceBlocklist]\n"
        idleForceBlocklist.forEach { out += "\($0)\n" }
        out += "[/forceBlocklist]\n"
        write(out, to: "blackhole_idlelist.txt")
    }
}
