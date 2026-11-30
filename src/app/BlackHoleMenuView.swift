import SwiftUI
import AppKit

/// 菜单栏面板：沿用原 macOS 版的视觉设计（标签页胶囊、分组卡片、开关），
/// 设置项与原版 Qt 界面一一对应，写入同一批配置文件。
struct BlackHoleMenuView: View {
    @ObservedObject var controls: BlackHoleControls
    @ObservedObject var config: ConfigStore
    @State private var section = Section.run

    private enum Section { case run, appearance, movement }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            Divider().padding(.horizontal, 12)

            ScrollView {
                VStack(spacing: 12) {
                    preview
                    switch section {
                    case .run: run
                    case .appearance: appearance
                    case .movement: movement
                    }
                }
                .padding(12)
            }

            Divider().padding(.horizontal, 12)
            footer.padding(.horizontal, 16).padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "circle.circle")
                .font(.system(size: 23, weight: .medium))
                .accessibilityHidden(true)
            Text("Black Hole")
                .font(.system(size: 17, weight: .semibold))
            Spacer(minLength: 8)
            HStack(spacing: 3) {
                tab("运行", icon: "power", item: .run)
                tab("外观", icon: "slider.horizontal.3", item: .appearance)
                tab("移动", icon: "arrow.up.and.down.and.arrow.left.and.right", item: .movement)
            }
            .padding(3)
            .background(.primary.opacity(0.07), in: Capsule())
        }
    }

    private func tab(_ title: String, icon: String, item: Section) -> some View {
        Button {
            section = item
        } label: {
            Label(title, systemImage: icon)
                .labelStyle(.titleOnly)
                .font(.system(size: 11, weight: section == item ? .semibold : .medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .contentShape(Capsule())
                .background {
                    if section == item {
                        Capsule().fill(.regularMaterial)
                        Capsule().strokeBorder(.primary.opacity(0.09))
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(section == item ? .isSelected : [])
    }

    private var preview: some View {
        ZStack(alignment: .bottomLeading) {
            AccretionIllustration(preset: 0, radius: 0.02 * config.holeSize, glow: 2.2)
                .accessibilityHidden(true)
            LinearGradient(colors: [.black.opacity(0.84), .clear], startPoint: .bottomLeading, endPoint: .topTrailing)
            VStack(alignment: .leading, spacing: 3) {
                Text(statusLine)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                Text(verbatim: ["常规", "持续吞噬", "随机浮现"][config.effectMode])
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(14)
        }
        .frame(height: 112)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.15))
        }
    }

    private var statusLine: String {
        if controls.isRendering { return "运行中 · \(config.presets.count) 个预设轮播" }
        if controls.enabled { return config.triggerMode == 1 ? "等待空闲触发" : "正在启动" }
        return "已停止"
    }

    // MARK: - 运行

    private var run: some View {
        VStack(spacing: 10) {
            group {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("黑洞").font(.system(size: 13, weight: .semibold))
                        Text(statusLine).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("黑洞", isOn: Binding(get: { controls.enabled }, set: { controls.setEnabled($0) }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                if let failure = controls.failure {
                    Text(verbatim: failure)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !controls.permissionGranted {
                    Divider()
                    Text("黑洞需要读取屏幕画面才能扭曲窗口里的内容，请允许“屏幕与系统音频录制”。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("打开系统设置", action: controls.openScreenRecordingSettings)
                        .controlSize(.small)
                }
            }

            group {
                Picker("触发方式", selection: Binding(get: { config.triggerMode }, set: { controls.setTriggerMode($0) })) {
                    Text("始终显示").tag(0)
                    Text("空闲触发").tag(1)
                }
                .pickerStyle(.segmented)
                if config.triggerMode == 1 {
                    Stepper(value: bind(\.idleSeconds, restart: false), in: 5...3600, step: 5) {
                        Text("空闲 \(config.idleSeconds) 秒后出现").font(.caption)
                    }
                    Toggle("播放视频时视为空闲", isOn: bind(\.videoAsIdle, restart: false))
                        .font(.caption)
                    if let summary = controls.idleSummary {
                        Text(verbatim: summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker("显示器", selection: bind(\.screenTarget)) {
                    Text("主屏").tag(0)
                    Text("副屏").tag(1)
                    Text("一屏一黑洞").tag(3)
                }
                .font(.caption)
            }

            group {
                Picker("特效", selection: bind(\.effectMode)) {
                    Text("常规").tag(0)
                    Text("持续吞噬").tag(1)
                    Text("随机浮现").tag(2)
                }
                .pickerStyle(.segmented)
                switch config.effectMode {
                case 1:
                    Toggle("吞噬完成后显示公式流带", isOn: bind(\.consumptionFormula)).font(.caption)
                    Text("冻结当前桌面，黑洞把整块屏幕一点点吸进视界。").font(.caption).foregroundStyle(.secondary)
                case 2:
                    Stepper(value: bind(\.emergenceWaitMin, restart: false), in: 1...300) {
                        Text("最短等待 \(config.emergenceWaitMin) 秒").font(.caption)
                    }
                    Stepper(value: bind(\.emergenceWaitMax, restart: false), in: 1...300) {
                        Text("最长等待 \(config.emergenceWaitMax) 秒").font(.caption)
                    }
                    Button("预览一次浮现", action: controls.previewEmergence)
                        .controlSize(.small)
                        .disabled(controls.enabled)
                default:
                    Text("引力透镜扭曲桌面，吸积盘随预设轮播。").font(.caption).foregroundStyle(.secondary)
                }
            }

            group {
                Picker("鼠标波纹", selection: bind(\.rippleMode, restart: false)) {
                    Text("关闭").tag(0)
                    Text("常驻").tag(1)
                    Text("仅黑洞显示时").tag(2)
                }
                .font(.caption)
                if config.rippleMode != 0 {
                    dial("振幅", value: bind(\.rippleAmplitude, restart: false), range: 0...2, step: 0.05)
                    Stepper(value: bind(\.rippleOscillations, restart: false), in: 1...6) {
                        Text("振荡 \(config.rippleOscillations) 次").font(.caption)
                    }
                    Picker("波形", selection: bind(\.rippleSpread, restart: false)) {
                        Text("弹性按压").tag(0)
                        Text("向外扩散").tag(1)
                        Text("向内收拢").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
            }

            group {
                Toggle("开机自启动", isOn: Binding(get: { config.autoStart }, set: { controls.setAutoStart($0) }))
                    .font(.caption)
                if let status = controls.autoStartStatus {
                    Text(verbatim: status).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 外观

    private var appearance: some View {
        VStack(spacing: 10) {
            group {
                Picker("预设播放", selection: bind(\.playMode)) {
                    Text("顺序").tag(0)
                    Text("循环").tag(1)
                    Text("随机").tag(2)
                }
                .pickerStyle(.segmented)
                dial("每个预设", value: bind(\.slotSeconds), range: 1...30, step: 0.1, unit: "秒")
                Text(config.presets.map(\.name).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            group {
                dial("黑洞大小", value: bind(\.holeSize), range: 0.3...3, step: 0.05, unit: "×")
                Toggle("从小逐渐长大", isOn: bind(\.growEnabled)).font(.caption)
                if config.growEnabled {
                    dial("初始大小", value: bind(\.initialSize), range: 0.01...1, step: 0.01, percent: true)
                }
                Toggle("固定大小", isOn: bind(\.fixedSize)).font(.caption)
                if config.fixedSize {
                    dial("固定为", value: bind(\.fixedLevel), range: 0.01...1, step: 0.01, percent: true)
                }
            }
            group {
                dial("扭曲强度", value: bind(\.distortion), range: 0...3, step: 0.05, unit: "×")
                Picker("吸积盘", selection: bind(\.diskRenderMode, restart: false)) {
                    Text("柔化").tag(0)
                    Text("线条化").tag(1)
                    Text("边缘柔滑").tag(2)
                }
                .pickerStyle(.segmented)
                Picker("帧率上限", selection: bind(\.frameRateLimit)) {
                    Text("不限").tag(0)
                    Text("30").tag(30)
                    Text("60").tag(60)
                    Text("120").tag(120)
                }
                .pickerStyle(.segmented)
                Toggle("允许截图 / 录屏拍到黑洞", isOn: bind(\.allowRecordingCapture)).font(.caption)
            }
        }
    }

    // MARK: - 移动

    private var movement: some View {
        VStack(spacing: 10) {
            group {
                dial("移动速度", value: bind(\.movementSpeed), range: 0...3, step: 0.1, unit: "×")
                Picker("出现位置", selection: bind(\.spawnPosition)) {
                    Text("随机").tag(0)
                    Text("左上").tag(1)
                    Text("右上").tag(2)
                    Text("左下").tag(3)
                    Text("右下").tag(4)
                }
                .font(.caption)
            }
            group {
                Toggle("跟随鼠标", isOn: bind(\.followMouse)).font(.caption)
                if config.followMouse {
                    dial("惯性", value: bind(\.mouseInertia), range: 0...1, step: 0.01, percent: true)
                    Toggle("限制过冲范围", isOn: bind(\.limitMouseOvershoot)).font(.caption)
                }
                Text("持续吞噬模式下不跟随鼠标，黑洞会慢慢移向屏幕中央。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Pieces

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
    }

    private func dial(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double,
                      unit: String = "", percent: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 58, alignment: .leading).accessibilityHidden(true)
            Slider(value: value, in: range, step: step) { Text(title) }
                .labelsHidden()
            Text(percent ? "\(Int((value.wrappedValue * 100).rounded()))%"
                         : value.wrappedValue.formatted(.number.precision(.fractionLength(step < 0.1 ? 2 : 1))) + unit)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .font(.caption)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if controls.hasEmergencyShortcut {
                Label("⌘⇧Esc 停止特效", systemImage: "keyboard")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("退出") { NSApplication.shared.terminate(nil) }
        }
        .font(.caption)
        .controlSize(.small)
    }

    /// 改动立即写回配置文件；restart=false 的项渲染器会在运行中自行重读。
    private func bind<Value>(_ keyPath: ReferenceWritableKeyPath<ConfigStore, Value>,
                             restart: Bool = true) -> Binding<Value> {
        Binding(get: { config[keyPath: keyPath] }, set: { value in
            config[keyPath: keyPath] = value
            controls.settingsChanged(restart: restart)
        })
    }
}

private struct AccretionIllustration: View {
    let preset: Int
    let radius: Double
    let glow: Double

    private static let hues: [Double] = [0.042, 0.092, 0.069, 0.020, 0.60, 0.69, 0.56, 0.038,
                                         0.985, 0.55, 0.94, 0.51, 0.82, 0.58, 0.085, 0.73]

    var body: some View {
        Canvas { context, size in
            let ink = Color(red: 0.034, green: 0.036, blue: 0.067)
            let tint = Color(hue: Self.hues[preset % Self.hues.count], saturation: 0.74, brightness: 1)
            let center = CGPoint(x: size.width * 0.72, y: size.height * 0.47)
            let edge = 25 + radius * 46
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(rect), with: .radialGradient(
                Gradient(colors: [tint.opacity(0.40), ink, .black]),
                center: center, startRadius: 0, endRadius: size.width * 0.84
            ))

            for index in 0..<96 {
                let x = Double((index * 149 + 29) % 359) / 359 * size.width
                let y = Double((index * 107 + 13) % 137) / 137 * size.height
                let diameter = index.isMultiple(of: 13) ? 1.5 : 0.65
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: diameter, height: diameter)),
                             with: .color(.white.opacity(index.isMultiple(of: 5) ? 0.6 : 0.21)))
            }

            func orbit(_ width: CGFloat, _ height: CGFloat, tilt: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
                    .applying(CGAffineTransform(rotationAngle: tilt))
                    .applying(CGAffineTransform(translationX: center.x, y: center.y))
            }

            let strength = min(max(glow / 3, 0.2), 1)
            let inclination: CGFloat = 0.8
            context.drawLayer { bloom in
                bloom.addFilter(.blur(radius: 9))
                bloom.stroke(orbit(edge * 5.2, edge * inclination, tilt: -0.22),
                             with: .color(tint.opacity(strength)), lineWidth: 13)
                bloom.stroke(orbit(edge * 2.1, edge * 2.15, tilt: 0.1),
                             with: .color(tint), lineWidth: 5)
            }
            for index in 0..<19 {
                let track = CGFloat(index)
                context.stroke(orbit(edge * (2.7 + track * 0.17), edge * inclination + track * 1.17, tilt: -0.22),
                               with: .linearGradient(Gradient(colors: [.clear, tint.opacity(0.46 * strength),
                                                                      .white.opacity(0.7 * strength), .clear]),
                                                     startPoint: CGPoint(x: center.x - edge * 2.5, y: center.y + edge),
                                                     endPoint: CGPoint(x: center.x + edge * 2, y: center.y - edge)),
                               lineWidth: index.isMultiple(of: 4) ? 1.25 : 0.55)
            }
            let shadow = orbit(edge * 1.83, edge * 1.83, tilt: 0)
            context.fill(shadow, with: .color(.black))
            context.stroke(shadow, with: .conicGradient(
                Gradient(colors: [tint, .white.opacity(0.95), tint, tint.opacity(0.24), tint]),
                center: center, angle: .degrees(155)), lineWidth: 1.3)
        }
    }
}
