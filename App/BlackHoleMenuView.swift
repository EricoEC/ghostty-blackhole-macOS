import SwiftUI
import AppKit

struct BlackHoleMenuView: View {
    @ObservedObject var controls: BlackHoleControls
    @ObservedObject var config: ConfigStore
    @State private var section = Section.run

    private enum Section { case run, appearance, movement }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Black Hole").font(.title2.bold())
                    Text(statusLine).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("启用黑洞", isOn: Binding(get: { controls.enabled }, set: controls.setEnabled))
                    .toggleStyle(.switch).labelsHidden()
            }.padding(18)
            Picker("设置分类", selection: $section) {
                Label("运行", systemImage: "power").tag(Section.run)
                Label("外观", systemImage: "circle.lefthalf.filled").tag(Section.appearance)
                Label("移动", systemImage: "cursorarrow.motionlines").tag(Section.movement)
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 20).padding(.bottom, 12)
            Divider()
            Form {
                switch section {
                case .run: run
                case .appearance: appearance
                case .movement: movement
                }
            }.formStyle(.grouped).id(section)
            Divider()
            footer.padding(.horizontal, 20).padding(.vertical, 12)
        }
    }

    private var statusLine: String {
        if controls.isRendering { return "运行中 · \(config.presets.count) 个预设轮播" }
        if controls.enabled { return config.triggerMode == 1 ? "等待空闲触发" : "正在启动" }
        return "已停止"
    }

    // MARK: - 运行

    private var run: some View {
        Group {
            if controls.failure != nil || !controls.permissionGranted {
                if let failure = controls.failure {
                    Text(verbatim: failure)

                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !controls.permissionGranted {
                    Divider()
                    Text("黑洞需要读取屏幕画面才能扭曲窗口里的内容，请允许“屏幕与系统音频录制”。")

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
                        Text("空闲 \(config.idleSeconds) 秒后出现")
                    }
                    Toggle("播放视频时视为空闲", isOn: bind(\.videoAsIdle, restart: false))

                    if let summary = controls.idleSummary {
                        Text(verbatim: summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker("显示器", selection: bind(\.screenTarget)) {
                    Text("主屏").tag(0)
                    Text("副屏").tag(1)
                    Text("一屏一黑洞").tag(3)
                }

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
                    Toggle("吞噬完成后显示公式流带", isOn: bind(\.consumptionFormula))
                    Text("冻结当前桌面，黑洞把整块屏幕一点点吸进视界。").font(.caption).foregroundStyle(.secondary)
                case 2:
                    Stepper(value: bind(\.emergenceWaitMin, restart: false), in: 1...300) {
                        Text("最短等待 \(config.emergenceWaitMin) 秒")
                    }
                    Stepper(value: bind(\.emergenceWaitMax, restart: false), in: 1...300) {
                        Text("最长等待 \(config.emergenceWaitMax) 秒")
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

                if config.rippleMode != 0 {
                    dial("振幅", value: bind(\.rippleAmplitude, restart: false), range: 0...2, step: 0.05)
                    Stepper(value: bind(\.rippleOscillations, restart: false), in: 1...6) {
                        Text("振荡 \(config.rippleOscillations) 次")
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

                if let status = controls.autoStartStatus {
                    Text(verbatim: status).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 外观

    private var appearance: some View {
        Group {
            group {
                Picker("预设播放", selection: bind(\.playMode)) {
                    Text("顺序").tag(0)
                    Text("循环").tag(1)
                    Text("随机").tag(2)
                }
                .pickerStyle(.segmented)
                dial("每个预设", value: bind(\.slotSeconds), range: 1...30, step: 0.1, unit: "秒")
                Text(config.presets.map(\.name).joined(separator: " · "))

                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            group {
                dial("黑洞大小", value: bind(\.holeSize), range: 0.3...3, step: 0.05, unit: "×")
                Toggle("从小逐渐长大", isOn: bind(\.growEnabled))
                if config.growEnabled {
                    dial("初始大小", value: bind(\.initialSize), range: 0.01...1, step: 0.01, percent: true)
                }
                Toggle("固定大小", isOn: bind(\.fixedSize))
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
                Toggle("允许截图 / 录屏拍到黑洞", isOn: bind(\.allowRecordingCapture))
            }
        }
    }

    // MARK: - 移动

    private var movement: some View {
        Group {
            group {
                dial("移动速度", value: bind(\.movementSpeed), range: 0...3, step: 0.1, unit: "×")
                Picker("出现位置", selection: bind(\.spawnPosition)) {
                    Text("随机").tag(0)
                    Text("左上").tag(1)
                    Text("右上").tag(2)
                    Text("左下").tag(3)
                    Text("右下").tag(4)
                }

            }
            group {
                Toggle("跟随鼠标", isOn: bind(\.followMouse))
                if config.followMouse {
                    dial("惯性", value: bind(\.mouseInertia), range: 0...1, step: 0.01, percent: true)
                    Toggle("限制过冲范围", isOn: bind(\.limitMouseOvershoot))
                }
                Text("持续吞噬模式下不跟随鼠标，黑洞会慢慢移向屏幕中央。")

                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Pieces

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        SwiftUI.Section { content() }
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

    }

    private var footer: some View {
        HStack(spacing: 10) {
            if controls.hasEmergencyShortcut {
                Label("⌘⇧Esc 停止特效", systemImage: "keyboard")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("完成") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut(.defaultAction)
        }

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
