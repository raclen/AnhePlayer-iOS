import SwiftUI
import UIKit

// 对齐 Android Dimensions.kt 的逻辑尺寸，动态字体允许行高向上扩展。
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
}

// 对齐 SaltUI 的 iOS 形状与字体层级，SwiftUI 继续负责动态字体缩放。
enum AnheShape {
    static let small: CGFloat = 16
    static let medium: CGFloat = 26
    static let large: CGFloat = 36
}

enum AnheTypography {
    static let main = Font.system(.callout)
    static let sub = Font.system(.caption)
    static let title = Font.system(.title2).weight(.semibold)
    static let section = Font.system(.callout).weight(.semibold)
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
    // SaltUI iOS 的页面、卡片和浮层分开取色；强调色保留 AnhePlayer 品牌。
    static let paper = adaptive(light: 0xF2F2F7, dark: 0x000000)
    static let panel = adaptive(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let popup = adaptive(light: 0xFFFFFF, dark: 0x303030)
    static let text = adaptive(light: 0x1E1715, dark: 0xEBEEF1)
    // 浅色辅助文字比上游默认略深，保证小字号在白色卡片上仍然可读。
    static let subText = adaptive(light: 0x636366, dark: 0xBFC3C7, contrastLight: 0x3A3A3C, contrastDark: 0xEBEEF1)
    static let stroke = adaptive(light: 0xDDDDDF, dark: 0x39393D, contrastLight: 0x8E8E93, contrastDark: 0x8E8E93)
    static let accent = adaptive(light: 0xBF263B, dark: 0xFF7182, contrastLight: 0x9F1429, contrastDark: 0xFFA3AD)
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x241317)
    static let accentSurface = adaptive(light: 0xF8E5E7, dark: 0x44232C)
    static let dock = popup
    static let playerBase = color(0x15141C)
    static let contentInset = AppLayout.padding

    static func color(_ hex: UInt32) -> Color { Color(uiColor: rgb(hex)) }

    private static func adaptive(light: UInt32, dark: UInt32, contrastLight: UInt32? = nil, contrastDark: UInt32? = nil) -> Color {
        Color(uiColor: UIColor { traits in
            let increased = traits.accessibilityContrast == .high
            return traits.userInterfaceStyle == .dark ? rgb(increased ? contrastDark ?? dark : dark)
                                                      : rgb(increased ? contrastLight ?? light : light)
        })
    }

    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension View {
    func anheLibraryListStyle() -> some View {
        listStyle(.plain)
            .environment(\.defaultMinListRowHeight, AppLayout.rowHeight)
            .font(AnheTypography.main)
            .scrollContentBackground(.hidden)
            .background(AnheTheme.paper)
            .tint(AnheTheme.accent)
    }

    func anheSettingsListStyle() -> some View {
        listStyle(.insetGrouped)
            .environment(\.defaultMinListRowHeight, AppLayout.settingRowHeight)
            .font(AnheTypography.main)
            .scrollContentBackground(.hidden)
            .background(AnheTheme.paper)
            .tint(AnheTheme.accent)
            .toggleStyle(AnheSettingsToggleStyle())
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

struct AnheButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, plain }
    var kind: Kind = .primary
    @Environment(\.isEnabled) private var enabled

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if kind == .plain {
            configuration.label
                .contentShape(Rectangle())
                .opacity(enabled ? (configuration.isPressed ? 0.55 : 1) : 0.4)
        } else {
            let color = configuration.role == .destructive ? Color.red : AnheTheme.accent
            configuration.label
                .font(AnheTypography.main.weight(.semibold))
                .padding(.horizontal, AppLayout.padding)
                .padding(.vertical, 8)
                .frame(minHeight: AppLayout.controlHeight)
                .foregroundStyle(kind == .primary ? (configuration.role == .destructive ? Color.white : AnheTheme.onAccent) : color)
                .background(kind == .primary ? color : (configuration.role == .destructive ? Color.red.opacity(0.12) : AnheTheme.accentSurface), in: Capsule())
                .contentShape(Capsule())
                .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
        }
    }
}

struct AnheIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: AppLayout.controlHeight, minHeight: AppLayout.controlHeight)
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.5 : 1) : 0.4)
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
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 4) { choices }
            } else {
                HStack(spacing: 4) { choices }
            }
        }
        .padding(4)
        .background(AnheTheme.panel, in: RoundedRectangle(cornerRadius: AnheShape.medium, style: .continuous))
    }

    private var choices: some View {
        ForEach(options, id: \.self) { option in
            Button { selection = option } label: {
                Text(title(option))
                    .font(AnheTypography.main.weight(selection == option ? .semibold : .regular))
                    .foregroundStyle(selection == option ? AnheTheme.accent : AnheTheme.subText)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: AppLayout.controlHeight)
                    .background(selection == option ? AnheTheme.accentSurface : Color.clear, in: Capsule())
            }
            .buttonStyle(AnheButtonStyle(kind: .plain))
            .accessibilityAddTraits(selection == option ? .isSelected : [])
        }
    }
}

private struct AnheCardSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background(AnheTheme.panel, in: shape)
            .overlay { shape.strokeBorder(AnheTheme.stroke, lineWidth: contrast == .increased ? 1 : 0.5).allowsHitTesting(false) }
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
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if reduceTransparency || contrast == .increased {
            content.background(AnheTheme.dock, in: shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(0.20), lineWidth: 1).allowsHitTesting(false) }
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1).allowsHitTesting(false) }
                .shadow(color: Color.black.opacity(0.10), radius: 12, y: 4)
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

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: AppLayout.itemIcon, weight: .regular))
                .foregroundStyle(emphasized ? AnheTheme.accent : Color.secondary)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(emphasized ? AnheTypography.main.weight(.semibold) : AnheTypography.main)
                    .foregroundStyle(.primary)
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
