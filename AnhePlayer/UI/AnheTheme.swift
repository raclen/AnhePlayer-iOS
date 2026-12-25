import SwiftUI
import UIKit

// 对齐 Android Dimensions.kt 与 SaltUI iOS 逻辑尺寸，动态字体允许行高向上扩展。
enum AppLayout {
    static let rowHeight: CGFloat = 64
    static let thumbnail: CGFloat = 48
    static let miniPlayerHeight: CGFloat = 64
    // 与安卓 MainNavigation 一致：屏宽 78%，限制为 272–320 个逻辑点。
    static func drawerWidth(for containerWidth: CGFloat) -> CGFloat {
        min(320, max(272, containerWidth * 0.78))
    }
    static let drawerRowHeight: CGFloat = 56
    static let playerInset: CGFloat = 32
    static let playerHeaderTop: CGFloat = 28
    static let coverGap: CGFloat = 33
    static let progressHeight: CGFloat = 54
    static let toolbarHeight: CGFloat = 48
    static let settingRowHeight: CGFloat = 52
    static let controlHeight: CGFloat = 44
    static let itemIcon: CGFloat = 22
    static let padding: CGFloat = 16
    static let subPadding: CGFloat = 12
    static let outerVerticalPadding: CGFloat = 8
}

// 对齐 SaltUI 3.1 iOS 连续曲率圆角体系（SaltShapes.ios.kt + 缩略图/徽章收口）。
enum AnheShape {
    static let badge: CGFloat = 8
    static let thumb: CGFloat = 10
    static let small: CGFloat = 16
    static let medium: CGFloat = 26
    static let large: CGFloat = 36
}

// 对齐 SaltUI SaltTextStyles.ios.kt 层级，保留 SwiftUI 动态字体缩放。
enum AnheTypography {
    static let main = Font.system(.callout)
    static let sub = Font.system(.caption)
    static let paragraph = Font.system(.callout)
    static let title = Font.system(.title2).weight(.semibold)
    static let sheetTitle = Font.system(.headline).weight(.semibold)
    static let section = Font.system(.callout).weight(.semibold)
    static let outerTitle = Font.system(.caption)
    static let badge = Font.system(.caption2).weight(.medium)
}

enum AppStartPage: String, CaseIterable, Identifiable {
    static let preferenceKey = "startup-page"
    static let neteaseVisibilityKey = "show-netease-recommendations"
    static let qqVisibilityKey = "show-qq-music-account"
    static let radioVisibilityKey = "show-radio-module"
    case localMusic, playlists, charts, popularPlaylists, netease, qq, radio
    var id: Self { self }

    func isVisible(in defaults: UserDefaults) -> Bool {
        switch self {
        case .netease: return defaults.object(forKey: Self.neteaseVisibilityKey) as? Bool ?? true
        case .qq: return defaults.bool(forKey: Self.qqVisibilityKey)
        case .radio: return defaults.object(forKey: Self.radioVisibilityKey) as? Bool ?? true
        default: return true
        }
    }

    var title: String {
        switch self {
        case .localMusic: return "本地音乐"
        case .playlists: return "歌单"
        case .charts: return "排行榜"
        case .popularPlaylists: return "热门歌单"
        case .netease: return "网易云推荐"
        case .qq: return "QQ 音乐"
        case .radio: return "电台"
        }
    }
}

enum AnheTheme {
    // SaltUI 3.1 iOS 的页面、卡片和浮层分开取色；强调色保留 AnhePlayer 珊瑚红品牌。
    static let paper = adaptive(light: 0xF2F2F7, dark: 0x000000)
    static let panel = adaptive(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let popup = adaptive(light: 0xFFFFFF, dark: 0x303030)
    static let text = adaptive(light: 0x1E1715, dark: 0xEBEEF1)
    // 浅色辅助文字比上游略深，保证小字号在白色卡片上仍然可读。
    static let subText = adaptive(light: 0x636366, dark: 0xBFC3C7, contrastLight: 0x3A3A3C, contrastDark: 0xEBEEF1)
    // 对齐 SaltColors.defaultLight/defaultDark 描边透明度，高对比度下使用实色轮廓。
    static let stroke = adaptiveAlpha(light: 0x8C8C8C, lightAlpha: 0.20, dark: 0xE1E6EB, darkAlpha: 0.14,
                                      contrastLight: 0x8E8E93, contrastDark: 0x8E8E93)
    static let accent = adaptive(light: 0xBF263B, dark: 0xFF7182, contrastLight: 0x9F1429, contrastDark: 0xFFA3AD)
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x241317)
    static let accentSurface = adaptive(light: 0xF8E5E7, dark: 0x44232C)
    static let subtleSurface = adaptiveAlpha(light: 0x1E1715, lightAlpha: 0.06, dark: 0xEBEEF1, darkAlpha: 0.10,
                                             contrastLight: 0x1E1715, contrastDark: 0xEBEEF1,
                                             contrastLightAlpha: 0.12, contrastDarkAlpha: 0.18)
    static let trackInactive = adaptiveAlpha(light: 0x8C8C8C, lightAlpha: 0.16, dark: 0xE1E6EB, darkAlpha: 0.16,
                                             contrastLight: 0x636366, contrastDark: 0xBFC3C7,
                                             contrastLightAlpha: 0.30, contrastDarkAlpha: 0.30)

    // 对齐 SaltUI SaltPalette 语义色板（Success / Warning / Error + 信息提示）。
    static let success = adaptive(light: 0x0E8A00, dark: 0xB8F2A9, contrastLight: 0x0A6B00, contrastDark: 0xCCF7C0)
    static let successSurface = adaptive(light: 0xE6F8E0, dark: 0x2B4C1F)
    static let warning = adaptive(light: 0x9D5D00, dark: 0xFCE100, contrastLight: 0x7A4700, contrastDark: 0xFFF066)
    static let warningSurface = adaptive(light: 0xFFF4CE, dark: 0x433519)
    static let danger = adaptive(light: 0xC42B1C, dark: 0xFF99A4, contrastLight: 0x9E1E12, contrastDark: 0xFFB8C0)
    static let dangerSurface = adaptive(light: 0xFDE7E9, dark: 0x442726)
    static let info = adaptive(light: 0x0470E6, dark: 0x5EB1FF, contrastLight: 0x0053B3, contrastDark: 0x8CC9FF)
    static let infoSurface = adaptive(light: 0xE8F2FE, dark: 0x1A304A)

    static let dock = popup
    static let playerBase = color(0x15141C)
    static let contentInset = AppLayout.padding

    static func color(_ hex: UInt32) -> Color { Color(uiColor: rgb(hex, alpha: 1)) }

    private static func adaptive(light: UInt32, dark: UInt32, contrastLight: UInt32? = nil, contrastDark: UInt32? = nil) -> Color {
        adaptiveAlpha(light: light, lightAlpha: 1, dark: dark, darkAlpha: 1,
                      contrastLight: contrastLight, contrastDark: contrastDark,
                      contrastLightAlpha: 1, contrastDarkAlpha: 1)
    }

    private static func adaptiveAlpha(light: UInt32, lightAlpha: CGFloat, dark: UInt32, darkAlpha: CGFloat,
                                      contrastLight: UInt32? = nil, contrastDark: UInt32? = nil,
                                      contrastLightAlpha: CGFloat = 1, contrastDarkAlpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { traits in
            let increased = traits.accessibilityContrast == .high
            if traits.userInterfaceStyle == .dark {
                return rgb(increased ? contrastDark ?? dark : dark, alpha: increased ? contrastDarkAlpha : darkAlpha)
            }
            return rgb(increased ? contrastLight ?? light : light, alpha: increased ? contrastLightAlpha : lightAlpha)
        })
    }

    private static func rgb(_ hex: UInt32, alpha: CGFloat) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

// MARK: - View 样式修饰符

extension View {
    func anheLibraryListStyle() -> some View {
        listStyle(.plain)
            .environment(\.defaultMinListRowHeight, AppLayout.rowHeight)
            .font(AnheTypography.main)
            .foregroundStyle(AnheTheme.text)
            .scrollContentBackground(.hidden)
            .background(AnheTheme.paper)
            .tint(AnheTheme.accent)
    }

    func anheSettingsListStyle() -> some View {
        listStyle(.insetGrouped)
            .environment(\.defaultMinListRowHeight, AppLayout.settingRowHeight)
            .font(AnheTypography.main)
            .foregroundStyle(AnheTheme.text)
            .scrollContentBackground(.hidden)
            .background(AnheTheme.paper)
            .tint(AnheTheme.accent)
            .toggleStyle(AnheSettingsToggleStyle())
    }

    func anheSettingsRowInsets() -> some View {
        listRowInsets(EdgeInsets(top: AppLayout.outerVerticalPadding, leading: AppLayout.padding,
                                 bottom: AppLayout.outerVerticalPadding, trailing: AppLayout.padding))
    }

    func anheCardSurface(radius: CGFloat = AnheShape.medium) -> some View {
        modifier(AnheCardSurface(radius: radius))
    }

    func anheSheetStyle(detents: Set<PresentationDetent> = [.medium, .large]) -> some View {
        modifier(AnheSheetSurface(detents: detents))
    }

    func anheNavigationStyle() -> some View {
        modifier(AnheNavigationSurface())
    }

    func anheFloatingSurface(radius: CGFloat) -> some View {
        modifier(AnheFloatingSurface(radius: radius))
    }

    func anhePaginationMarker() -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: PaginationTail.self, value: geometry.frame(in: .named("anhe-page-viewport")).minY)
            }
        }
    }

    func anheAutoPagination<Scope: Equatable>(enabled: Bool, scope: Scope, load: @escaping () -> Void) -> some View {
        modifier(AnheAutoPagination(enabled: enabled, scope: scope, load: load))
    }
}

// MARK: - 按钮与开关样式

struct AnheButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, subtle, plain }
    var kind: Kind = .primary
    var compact = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        let scale: CGFloat = (configuration.isPressed && enabled && !reduceMotion) ? 0.98 : 1
        if kind == .plain {
            configuration.label
                .contentShape(Rectangle())
                .opacity(enabled ? (configuration.isPressed ? 0.55 : 1) : 0.45)
        } else {
            let destructive = configuration.role == .destructive
            let fg: Color = {
                switch kind {
                case .primary:
                    return destructive ? Color.white : AnheTheme.onAccent
                case .secondary:
                    return destructive ? AnheTheme.danger : AnheTheme.accent
                case .subtle:
                    return destructive ? AnheTheme.danger : AnheTheme.text
                case .plain:
                    return AnheTheme.text
                }
            }()
            let bg: Color = {
                switch kind {
                case .primary:
                    return destructive ? AnheTheme.danger : AnheTheme.accent
                case .secondary:
                    return destructive ? AnheTheme.dangerSurface : AnheTheme.accentSurface
                case .subtle:
                    return destructive ? AnheTheme.dangerSurface : AnheTheme.subtleSurface
                case .plain:
                    return .clear
                }
            }()
            configuration.label
                .font(AnheTypography.main.weight(.semibold))
                .padding(.horizontal, compact ? AppLayout.subPadding : AppLayout.padding)
                .padding(.vertical, compact ? 6 : 8)
                .frame(minHeight: AppLayout.controlHeight)
                .foregroundStyle(fg)
                .background(bg, in: Capsule())
                .contentShape(Capsule())
                .scaleEffect(scale)
                .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
                .animation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.82), value: configuration.isPressed)
        }
    }
}

// 对齐 SaltUI PillButton：卡片材质底 + 1px 描边 + 全胶囊，适合筛选菜单与轻量触发器。
struct AnhePillButtonStyle: ButtonStyle {
    var emphasized = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let hairline = contrast == .increased ? 1 : (1 / max(displayScale, 1))
        let scale: CGFloat = (configuration.isPressed && enabled && !reduceMotion) ? 0.98 : 1
        configuration.label
            .font(AnheTypography.main.weight(emphasized ? .semibold : .regular))
            .padding(.horizontal, AppLayout.padding)
            .padding(.vertical, 8)
            .frame(minHeight: AppLayout.controlHeight)
            .foregroundStyle(emphasized ? AnheTheme.accent : AnheTheme.text)
            .background(emphasized ? AnheTheme.accentSurface : AnheTheme.panel, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(emphasized ? AnheTheme.accent.opacity(0.32) : AnheTheme.stroke, lineWidth: hairline)
                    .allowsHitTesting(false)
            }
            .contentShape(Capsule())
            .scaleEffect(scale)
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
            .animation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.82), value: configuration.isPressed)
    }
}

struct AnheIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let scale: CGFloat = (configuration.isPressed && enabled && !reduceMotion) ? 0.94 : 1
        configuration.label
            .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
            .contentShape(Rectangle())
            .scaleEffect(scale)
            .opacity(enabled ? (configuration.isPressed ? 0.45 : 1) : 0.4)
            .animation(reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.82), value: configuration.isPressed)
    }
}

struct AnheSettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        // 只有整行按钮修改绑定；开关保留原生外观与无障碍语义，不叠加第二次点击。
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                Toggle("", isOn: configuration.$isOn)
                    .toggleStyle(.switch).labelsHidden()
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: AppLayout.controlHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AnheButtonStyle(kind: .plain))
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

// 状态仍由调用页面持有；不叠加点击手势或改变请求、播放等业务流程。
struct AnheSegmentedPicker<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var isEnabled: (Option) -> Bool = { _ in true }
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pillNamespace

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AnheShape.medium, style: .continuous)
        let hairline = contrast == .increased ? 1 : (1 / max(displayScale, 1))
        Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 4) { choices }
            } else {
                HStack(spacing: 4) { choices }
            }
        }
        .padding(4)
        .background(AnheTheme.panel, in: shape)
        .overlay { shape.strokeBorder(AnheTheme.stroke, lineWidth: hairline).allowsHitTesting(false) }
    }

    private var choices: some View {
        ForEach(options, id: \.self) { option in
            let enabled = isEnabled(option)
            let isSelected = selection == option
            Button {
                guard enabled else { return }
                if reduceMotion {
                    selection = option
                } else {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) { selection = option }
                }
            } label: {
                Text(title(option))
                    .font(AnheTypography.main.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? AnheTheme.accent : (enabled ? AnheTheme.subText : AnheTheme.subText.opacity(0.4)))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: AppLayout.controlHeight)
                    .background {
                        if isSelected {
                            if reduceMotion {
                                Capsule().fill(AnheTheme.accentSurface)
                            } else {
                                Capsule().fill(AnheTheme.accentSurface)
                                    .matchedGeometryEffect(id: "anhe-segment-pill", in: pillNamespace)
                            }
                        }
                    }
            }
            .buttonStyle(AnheButtonStyle(kind: .plain))
            .disabled(!enabled)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

// MARK: - SaltUI 卡片、Sheet 与材质修饰符

private struct AnheCardSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let hairline = contrast == .increased ? 1 : (1 / max(displayScale, 1))
        content.background(AnheTheme.panel, in: shape)
            .overlay { shape.strokeBorder(AnheTheme.stroke, lineWidth: hairline).allowsHitTesting(false) }
    }
}

private struct AnheSheetSurface: ViewModifier {
    let detents: Set<PresentationDetent>

    @ViewBuilder func body(content: Content) -> some View {
        let sheet = content.presentationDetents(detents).presentationDragIndicator(.visible)
        if #available(iOS 16.4, *) {
            sheet.presentationBackground(AnheTheme.paper).presentationCornerRadius(AnheShape.large)
        } else {
            sheet.background(AnheTheme.paper)
        }
    }
}

private struct AnheNavigationSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content.toolbarBackground(AnheTheme.paper, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        } else {
            content.toolbarBackground(.regularMaterial, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
    }
}

private struct PaginationTail: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

private struct AnheAutoPagination<Scope: Equatable>: ViewModifier {
    let enabled: Bool
    let scope: Scope
    let load: () -> Void
    @State private var tail: CGFloat?
    @State private var dragEndedAt: TimeInterval?

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            content.coordinateSpace(name: "anhe-page-viewport")
                .simultaneousGesture(DragGesture(minimumDistance: 18).onChanged { _ in
                    dragEndedAt = nil
                }.onEnded { gesture in
                    guard enabled, gesture.translation.height < -18,
                          abs(gesture.translation.height) > abs(gesture.translation.width) else { return }
                    dragEndedAt = ProcessInfo.processInfo.systemUptime
                    consider(tail, viewport: geometry.size.height)
                })
                .onPreferenceChange(PaginationTail.self) { value in
                    tail = value
                    consider(value, viewport: geometry.size.height)
                }
        }
        .onChange(of: scope) { _ in dragEndedAt = nil }
        .onChange(of: enabled) { _ in dragEndedAt = nil }
        .onDisappear { dragEndedAt = nil }
    }

    private func consider(_ position: CGFloat?, viewport: CGFloat) {
        // 只消费一次向列表尾部的真实拖动，允许惯性滚动到达页尾。
        guard enabled, let dragEndedAt, ProcessInfo.processInfo.systemUptime - dragEndedAt <= 1,
              let position, position >= 0, position < viewport else { return }
        self.dragEndedAt = nil
        load()
    }
}

private struct AnheFloatingSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let hairline = contrast == .increased ? 1 : (1 / max(displayScale, 1))
        if reduceTransparency || contrast == .increased {
            content.background(AnheTheme.dock, in: shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(0.22), lineWidth: 1).allowsHitTesting(false) }
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: hairline).allowsHitTesting(false) }
                .shadow(color: Color.black.opacity(0.10), radius: 12, y: 4)
        }
    }
}

// MARK: - SaltUI 3.1 复合原语（ItemOuter / ItemInfo / ItemRow / ItemSlider / ItemEdit / StateCard）

// 对齐 SaltUI ItemOuterTitle：卡片外分组标题，取消系统默认全大写转换。
struct AnheItemOuterTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(AnheTypography.outerTitle)
            .foregroundStyle(AnheTheme.subText)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }
}

// 对齐 SaltUI ItemOuterTip：卡片底部解释说明文字。
struct AnheItemOuterTip: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(AnheTypography.sub)
            .foregroundStyle(AnheTheme.subText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// 对齐 SaltUI ItemInfo：信息 / 成功 / 警告 / 错误提示横幅卡片。
struct AnheItemInfo: View {
    enum Tone {
        case info, success, warning, error

        var foreground: Color {
            switch self {
            case .info: return AnheTheme.info
            case .success: return AnheTheme.success
            case .warning: return AnheTheme.warning
            case .error: return AnheTheme.danger
            }
        }

        var background: Color {
            switch self {
            case .info: return AnheTheme.infoSurface
            case .success: return AnheTheme.successSurface
            case .warning: return AnheTheme.warningSurface
            case .error: return AnheTheme.dangerSurface
            }
        }

        var defaultSymbol: String {
            switch self {
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }
    }

    let tone: Tone
    let text: String
    var detail: String? = nil
    var symbol: String? = nil
    var rounded = true
    var dismiss: (() -> Void)? = nil
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AnheShape.small, style: .continuous)
        let hairline = contrast == .increased ? 1 : (1 / max(displayScale, 1))
        HStack(alignment: .top, spacing: AppLayout.subPadding) {
            Image(systemName: symbol ?? tone.defaultSymbol)
                .font(.system(size: AppLayout.itemIcon, weight: .regular))
                .foregroundStyle(tone.foreground)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(text)
                    .font(AnheTypography.main)
                    .foregroundStyle(AnheTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(AnheTypography.sub)
                        .foregroundStyle(AnheTheme.subText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AnheTheme.subText)
                        .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AnheIconButtonStyle())
                .accessibilityLabel("关闭提示")
                .padding(.vertical, -10)
                .padding(.trailing, -8)
            }
        }
        .padding(.horizontal, AppLayout.padding)
        .padding(.vertical, AppLayout.subPadding)
        .background(tone.background, in: shape)
        .overlay {
            if rounded {
                shape.strokeBorder(tone.foreground.opacity(contrast == .increased ? 0.55 : 0.22), lineWidth: hairline)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: dismiss == nil ? .combine : .contain)
    }
}

// 对齐 SaltUI Item：标准设置/列表项（左图标 + 主副标题 + 右侧值/徽章）。
struct AnheItemRow: View {
    let title: String
    var symbol: String? = nil
    var detail: String? = nil
    var value: String? = nil
    var emphasized = false
    var destructive = false
    var showChevron = false
    var checked = false

    var body: some View {
        HStack(spacing: AppLayout.subPadding) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: AppLayout.itemIcon, weight: .regular))
                    .foregroundStyle(iconColor)
                    .frame(width: 26)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(emphasized ? AnheTypography.main.weight(.semibold) : AnheTypography.main)
                    .foregroundStyle(destructive ? AnheTheme.danger : AnheTheme.text)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(AnheTypography.sub)
                        .foregroundStyle(AnheTheme.subText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let value, !value.isEmpty {
                Text(value)
                    .font(AnheTypography.sub)
                    .foregroundStyle(AnheTheme.subText)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
            }
            if checked {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AnheTheme.accent)
                    .accessibilityHidden(true)
            } else if showChevron {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AnheTheme.subText)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: AppLayout.controlHeight, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var iconColor: Color {
        if destructive { return AnheTheme.danger }
        return emphasized ? AnheTheme.accent : AnheTheme.subText
    }
}

// 对齐 SaltUI ItemSlider：带标题、等宽数值徽章和原生无障碍滑块。
struct AnheItemSlider: View {
    let title: String
    var symbol: String? = nil
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var leadingLabel: String? = nil
    var centerLabel: String? = nil
    var trailingLabel: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: AppLayout.subPadding) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: AppLayout.itemIcon, weight: .regular))
                        .foregroundStyle(AnheTheme.subText)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(AnheTypography.main)
                    .foregroundStyle(AnheTheme.text)
                Spacer(minLength: 8)
                Text(valueText)
                    .font(AnheTypography.sub.weight(.semibold).monospacedDigit())
                    .foregroundStyle(AnheTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(AnheTheme.accentSurface, in: Capsule())
            }
            if let step {
                Slider(value: $value, in: range, step: step)
                    .tint(AnheTheme.accent)
                    .accessibilityLabel(title)
                    .accessibilityValue(valueText)
            } else {
                Slider(value: $value, in: range)
                    .tint(AnheTheme.accent)
                    .accessibilityLabel(title)
                    .accessibilityValue(valueText)
            }
            if leadingLabel != nil || centerLabel != nil || trailingLabel != nil {
                HStack {
                    Text(leadingLabel ?? "")
                    Spacer(minLength: 4)
                    if let centerLabel { Text(centerLabel) }
                    Spacer(minLength: 4)
                    Text(trailingLabel ?? "")
                }
                .font(AnheTypography.badge.monospacedDigit())
                .foregroundStyle(AnheTheme.subText)
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
    }
}

// 对齐 SaltUI ItemEdit / ItemEditPassword：带左侧图标、清除或密码显隐按钮的输入框。
struct AnheItemEdit: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var symbol: String? = nil
    var secure = false
    @State private var revealed = false

    var body: some View {
        HStack(spacing: AppLayout.subPadding) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: AppLayout.itemIcon, weight: .regular))
                    .foregroundStyle(AnheTheme.subText)
                    .frame(width: 24)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AnheTypography.badge)
                    .foregroundStyle(AnheTheme.subText)
                Group {
                    if secure && !revealed {
                        SecureField(placeholder, text: $text)
                    } else {
                        TextField(placeholder, text: $text)
                    }
                }
                .font(AnheTypography.main)
                .foregroundStyle(AnheTheme.text)
            }
            if secure {
                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                        .font(.subheadline)
                        .foregroundStyle(AnheTheme.subText)
                }
                .buttonStyle(AnheIconButtonStyle())
                .accessibilityLabel(revealed ? "隐藏\(title)" : "显示\(title)")
            } else if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(AnheTheme.subText)
                }
                .buttonStyle(AnheIconButtonStyle())
                .accessibilityLabel("清空\(title)")
            }
        }
        .frame(minHeight: AppLayout.settingRowHeight)
    }
}

// 语义徽章胶囊（用于版本、音质、来源状态等轻量标签）。
struct AnheBadge: View {
    let text: String
    var foreground: Color = AnheTheme.accent
    var background: Color = AnheTheme.accentSurface

    var body: some View {
        Text(text)
            .font(AnheTypography.badge)
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(background, in: Capsule())
    }
}

// 统一空态 / 加载态 / 错误态卡片，替代各页面散落的裸文本与裸重试按钮。
struct AnheStateCard: View {
    let symbol: String
    let title: String
    var message: String? = nil
    var tone: AnheItemInfo.Tone = .info
    var loading = false
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            if loading {
                ProgressView()
                    .tint(AnheTheme.accent)
                    .scaleEffect(1.1)
                    .frame(width: 48, height: 48)
                    .background(AnheTheme.accentSurface, in: Circle())
            } else {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(badgeForeground)
                    .frame(width: 48, height: 48)
                    .background(badgeBackground, in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(spacing: 4) {
                Text(title)
                    .font(AnheTypography.section)
                    .foregroundStyle(AnheTheme.text)
                    .multilineTextAlignment(.center)
                if let message, !message.isEmpty {
                    Text(message)
                        .font(AnheTypography.sub)
                        .foregroundStyle(AnheTheme.subText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(AnheButtonStyle(kind: tone == .error ? .secondary : .primary))
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .anheCardSurface(radius: AnheShape.medium)
    }

    private var badgeForeground: Color {
        switch tone {
        case .info: return AnheTheme.accent
        case .success: return AnheTheme.success
        case .warning: return AnheTheme.warning
        case .error: return AnheTheme.danger
        }
    }

    private var badgeBackground: Color {
        switch tone {
        case .info: return AnheTheme.accentSurface
        case .success: return AnheTheme.successSurface
        case .warning: return AnheTheme.warningSurface
        case .error: return AnheTheme.dangerSurface
        }
    }
}

// 统一分页尾部状态与手动加载/重试操作（不改变原有自动分页触发契约）。
struct AnhePaginationFooter: View {
    let loading: Bool
    let error: String?
    let hasMore: Bool
    let loadMore: () -> Void

    var body: some View {
        Group {
            if loading {
                HStack(spacing: 10) {
                    ProgressView().tint(AnheTheme.accent)
                    Text("正在加载更多…")
                        .font(AnheTypography.sub)
                        .foregroundStyle(AnheTheme.subText)
                }
                .frame(maxWidth: .infinity, minHeight: AppLayout.controlHeight)
            } else if let error, !error.isEmpty {
                VStack(spacing: 10) {
                    AnheItemInfo(tone: .error, text: error)
                    Button("重试加载更多", action: loadMore)
                        .buttonStyle(AnheButtonStyle(kind: .secondary, compact: true))
                }
                .padding(.vertical, 4)
            } else if hasMore {
                Button("加载更多", action: loadMore)
                    .buttonStyle(AnhePillButtonStyle())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .anhePaginationMarker()
            }
        }
    }
}

struct AnheSectionTitle: View {
    let title: String
    var linked = false

    var body: some View {
        HStack(spacing: 7) {
            Text(title).font(AnheTypography.title).foregroundStyle(AnheTheme.text)
            if linked {
                Image(systemName: "chevron.forward")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(AnheTheme.accent)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityAddTraits(.isHeader)
    }
}

struct LibraryEntryLabel: View {
    let title, symbol: String
    var detail: String? = nil
    var emphasized = false
    var destructive = false

    var body: some View {
        HStack(spacing: AppLayout.subPadding) {
            Image(systemName: symbol)
                .font(.system(size: AppLayout.itemIcon, weight: .regular))
                .foregroundStyle(destructive ? AnheTheme.danger : (emphasized ? AnheTheme.accent : AnheTheme.subText))
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(emphasized ? AnheTypography.main.weight(.semibold) : AnheTypography.main)
                    .foregroundStyle(destructive ? AnheTheme.danger : AnheTheme.text)
                if let detail, !detail.isEmpty {
                    Text(detail).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: emphasized ? 50 : 34, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
