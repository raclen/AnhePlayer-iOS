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
                Button("恢复原声曲线", role: .destructive) { confirmReset = true }
            }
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
                Label(effects.settings.enabled ? effects.availability.message : "音效已关闭，使用原声播放。",
                      systemImage: effects.settings.enabled && effects.availability == .active ? "waveform" : "info.circle")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let problem = effects.problem { Text(problem).font(.caption).foregroundStyle(.red) }
            } footer: {
                Text("音效仅作用于本应用的兼容音轨，不修改音频文件。HLS 直播、受保护内容或不支持的格式将保留原声。")
            }
    }

    private var presetsSection: some View {
        Section("音效预设") {
                ForEach(AudioEffectsPreset.all) { preset in
                    Button { effects.select(preset) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "slider.vertical.3").font(.title2).frame(width: 36).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(preset.title).font(.headline)
                                Text([preset.tag, preset.author].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if effects.settings.presetID == preset.id { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                        .foregroundStyle(effects.settings.presetID == preset.id ? AnheTheme.accent : Color.primary)
                        .padding(.vertical, 8)
                    }
                    .accessibilityAddTraits(effects.settings.presetID == preset.id ? .isSelected : [])
                }
            }
    }

    private var customSection: some View {
        Section {
                gainSlider(title: "预增益", value: Binding(get: { effects.settings.preamp }, set: { value in effects.update { $0.setPreamp(value) } }), range: -24...0)
                ForEach(AudioEffectsPreset.frequencies.indices, id: \.self) { index in
                    let frequency = AudioEffectsPreset.frequencies[index]
                    let title = frequency < 1000 ? "\(Int(frequency)) Hz" : "\(Int(frequency / 1000)) kHz"
                    gainSlider(title: title, value: Binding(get: { effects.settings.gains[index] }, set: { value in effects.update { $0.setGain(value, at: index) } }), range: -12...12)
                }
        } header: { Text("自定义 · \(effects.settings.title)") }
        footer: { Text("频段增益范围为 −12 至 +12 dB。提升频段后可降低预增益；切换曲线采用短渐变并带峰值保护。关闭音效保留已选曲线，下次可继续使用。") }
    }

    private func gainSlider(title: String, value: Binding<Float>, range: ClosedRange<Float>) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text("\(value.wrappedValue, specifier: "%+.1f") dB").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: 0.1).tint(AnheTheme.accent)
                .accessibilityLabel(title).accessibilityValue("\(value.wrappedValue, specifier: "%.1f") 分贝")
        }.padding(.vertical, 5)
    }
}
