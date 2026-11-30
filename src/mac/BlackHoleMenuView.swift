import SwiftUI
import AppKit

struct BlackHoleMenuView: View {
    @ObservedObject var controls: BlackHoleControls
    @State private var section = Section.desktop
    @AppStorage("appearancePreset") private var preset = 3
    @AppStorage("desktopEffect") private var effect = 1
    @AppStorage("appearanceRadius") private var radius = 0.024
    @AppStorage("appearanceGlow") private var glow = 2.2
    @AppStorage("appearanceSpeed") private var speed = 5.0
    @AppStorage("frameLimit") private var fps = 30

    private enum Section { case desktop, appearance }
    private let presets = (0..<16).map { String(cString: BlackHole_GetPresetName(Int32($0))) }
    private var presetIndex: Int { min(max(preset, 0), presets.count - 1) }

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
                    case .desktop: desktop
                    case .appearance: appearance
                    }
                }
                .padding(12)
            }

            Divider().padding(.horizontal, 12)
            footer.padding(.horizontal, 16).padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "circle.circle")
                .font(.system(size: 23, weight: .medium))
                .accessibilityHidden(true)
            Text("Black Hole")
                .font(.system(size: 17, weight: .semibold))
            Spacer(minLength: 8)
            HStack(spacing: 3) {
                tab("桌面", icon: "macwindow", item: .desktop)
                tab("外观", icon: "slider.horizontal.3", item: .appearance)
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
            AccretionIllustration(preset: presetIndex, radius: radius, glow: glow)
                .accessibilityHidden(true)
            LinearGradient(colors: [.black.opacity(0.84), .clear], startPoint: .bottomLeading, endPoint: .topTrailing)
            VStack(alignment: .leading, spacing: 3) {
                Text("外观示意")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                Text(verbatim: presets[presetIndex])
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(14)
        }
        .frame(height: 134)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.15))
        }
    }

    private var desktop: some View {
        VStack(spacing: 10) {
            group {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("桌宠").font(.system(size: 13, weight: .semibold))
                        if controls.status == nil {
                            Text(controls.isRendering ? "漂浮在桌面上" : "已收起")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Toggle("桌宠", isOn: Binding(
                        get: { controls.enabled },
                        set: { value in
                            if value { applyConfiguration() }
                            controls.setEnabled(value)
                        }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
                if let status = controls.status {
                    Text(verbatim: status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                HStack(spacing: 8) {
                    Button("居中", action: controls.centerPet)
                    Button("移回屏幕内") { controls.centerPet() }
                    Spacer()
                }
                .controlSize(.small)
                Text("把文件或文件夹拖到黑洞上，它会把东西吞进废纸篓。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            group {
                Picker("吞噬形态", selection: updating($effect)) {
                    Text("引力透镜").tag(0)
                    Text("持续吞噬").tag(1)
                }
                .pickerStyle(.segmented)
                Text("吞噬模式把壁纸像素沿流面卷进视界；透镜模式只弯曲光线。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            group {
                Label("完全独立渲染", systemImage: "lock.shield")
                    .font(.system(size: 13, weight: .semibold))
                Text("桌宠自己生成星空背景和吸积盘，不读取屏幕内容、不需要辅助功能或录屏权限。拖动它就能换位置，位置会自动记住。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func prominentButton(_ title: String, action: @escaping () -> Void) -> some View {
        if #available(macOS 26.0, *) {
            Button(title, action: action).buttonStyle(.glassProminent)
        } else {
            Button(title, action: action).buttonStyle(.borderedProminent)
        }
    }

    private var appearance: some View {
        group {
            Picker("外观预设", selection: updating($preset)) {
                ForEach(presets.indices, id: \.self) { index in
                    Text(verbatim: presets[index]).tag(index)
                }
            }
            .pickerStyle(.menu)
            Divider()
            dial("视界半径", value: $radius, range: 0.012...0.026, step: 0.001)
            dial("吸积辉光", value: $glow, range: 0.5...5, step: 0.1)
            dial("旋涡流速", value: $speed, range: 0.5...10, step: 0.1)
            Divider()
            Picker("帧率上限", selection: updating($fps)) {
                Text("30 FPS").tag(30)
                Text("60 FPS").tag(60)
            }
            .pickerStyle(.segmented)
        }
    }

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
    }

    private func dial(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 58, alignment: .leading).accessibilityHidden(true)
            Slider(value: updating(value), in: range, step: step) { Text(title) }
                .labelsHidden()
            Text(value.wrappedValue.formatted(.number.precision(.fractionLength(step < 0.1 ? 2 : 1))))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 31, alignment: .trailing)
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
            Link("项目主页", destination: URL(string: "https://github.com/EricoEC/ghostty-blackhole-macOS")!)
            Button("退出") { NSApplication.shared.terminate(nil) }
        }
        .font(.caption)
        .controlSize(.small)
    }

    private func updating<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(get: { binding.wrappedValue }, set: { value in
            binding.wrappedValue = value
            applyConfiguration()
        })
    }

    private func applyConfiguration() {
        var config = BlackHoleConfig()
        BlackHole_GetDefaultConfig(&config)
        config.mode = 0
        config.effect = effect == 1 ? 1 : 0
        config.presetIndex = Int32(presetIndex)
        config.holeRadius = Float(radius)
        config.diskGain = Float(glow)
        config.speed = Float(speed)
        config.fpsLimit = fps == 60 ? 60 : 30
        controls.apply(config)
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
            let tint = Color(hue: Self.hues[preset], saturation: 0.74, brightness: 1)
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
            let inclination: CGFloat = preset == 3 || preset == 12 ? 1.7 : 0.8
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
            context.drawLayer { front in
                front.clip(to: Path(CGRect(x: center.x - edge * 3, y: center.y + 3,
                                           width: edge * 6, height: edge * 1.2)))
                for index in 0..<8 {
                    let track = CGFloat(index)
                    front.stroke(orbit(edge * (2.8 + track * 0.28), edge * inclination + track * 2.2, tilt: -0.22),
                                 with: .linearGradient(Gradient(colors: [.clear, tint, .white.opacity(0.85), .clear]),
                                                       startPoint: CGPoint(x: center.x - edge * 2.5, y: center.y),
                                                       endPoint: CGPoint(x: center.x + edge * 2, y: center.y + edge / 2)),
                                 lineWidth: 0.55 * strength)
                }
            }
        }
    }
}
