import SwiftUI

struct AudioEffectsView: View {
    @ObservedObject var effects: AudioEffects
    @State private var confirmReset = false

    var body: some View {
        List {
            statusSection
            presetsSection
            customSection
            Section {
                Button(role: .destructive) { confirmReset = true } label: {
                    AnheItemRow(title: "恢复原声曲线", symbol: "arrow.counterclockwise", destructive: true)
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
            }
            .anheSettingsRowInsets()
        }
        .anheSettingsListStyle()
        .navigationTitle("音效").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("恢复原声曲线？", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("恢复", role: .destructive) { effects.reset() }
            Button("取消", role: .cancel) { }
        } message: { Text("将清除当前自定义频段和预增益，保持总开关状态。") }
    }

    private var statusSection: some View {
        Section {
            Toggle("启用音效", isOn: Binding(get: { effects.settings.enabled }, set: { value in effects.update { $0.enabled = value } }))
            AnheItemInfo(
                tone: effects.settings.enabled && effects.availability == .active ? .success : .info,
                text: effects.settings.enabled ? effects.availability.message : "音效已关闭，使用原声播放。",
                symbol: effects.settings.enabled && effects.availability == .active ? "waveform" : "info.circle",
                rounded: false
            )
            if let problem = effects.problem {
                AnheItemInfo(tone: .error, text: problem, rounded: false)
            }
        } footer: {
            AnheItemOuterTip("音效仅作用于本应用的兼容音轨，不修改音频文件。HLS 直播、受保护内容或不支持的格式将保留原声。")
        }
        .anheSettingsRowInsets()
    }

    private var presetsSection: some View {
        Section {
            ForEach(AudioEffectsPreset.all) { preset in
                let selected = effects.settings.presetID == preset.id
                let subtitle = [preset.tag, preset.author].compactMap { $0 }.joined(separator: " · ")
                Button { effects.select(preset) } label: {
                    AnheItemRow(
                        title: preset.title,
                        symbol: "slider.vertical.3",
                        detail: subtitle.isEmpty ? nil : subtitle,
                        emphasized: selected,
                        checked: selected
                    )
                }
                .buttonStyle(AnheButtonStyle(kind: .plain))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        } header: {
            AnheItemOuterTitle("音效预设")
        }
        .anheSettingsRowInsets()
    }

    private var customSection: some View {
        Section {
            gainSlider(
                title: "预增益",
                value: Binding(get: { effects.settings.preamp }, set: { value in effects.update { $0.setPreamp(value) } }),
                range: -24...0,
                leading: "-24 dB",
                center: "-12 dB",
                trailing: "0 dB"
            )
            ForEach(AudioEffectsPreset.frequencies.indices, id: \.self) { index in
                let frequency = AudioEffectsPreset.frequencies[index]
                let title = frequency < 1000 ? "\(Int(frequency)) Hz" : "\(Int(frequency / 1000)) kHz"
                gainSlider(
                    title: title,
                    value: Binding(get: { effects.settings.gains[index] }, set: { value in effects.update { $0.setGain(value, at: index) } }),
                    range: -12...12,
                    leading: "-12 dB",
                    center: "0 dB",
                    trailing: "+12 dB"
                )
            }
        } header: {
            AnheItemOuterTitle("自定义 · \(effects.settings.title)")
        } footer: {
            AnheItemOuterTip("频段增益范围为 −12 至 +12 dB。提升频段后可降低预增益；切换曲线采用短渐变并带峰值保护。关闭音效保留已选曲线，下次可继续使用。")
        }
        .anheSettingsRowInsets()
    }

    private func gainSlider(title: String, value: Binding<Float>, range: ClosedRange<Float>,
                            leading: String, center: String, trailing: String) -> some View {
        let doubleBinding = Binding<Double>(
            get: { Double(value.wrappedValue) },
            set: { value.wrappedValue = Float($0) }
        )
        let formatted = String(format: "%+.1f dB", value.wrappedValue)
        return AnheItemSlider(
            title: title,
            valueText: formatted,
            value: doubleBinding,
            range: Double(range.lowerBound)...Double(range.upperBound),
            step: 0.1,
            leadingLabel: leading,
            centerLabel: center,
            trailingLabel: trailing
        )
    }
}
