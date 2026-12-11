import SwiftUI
import UIKit

// 对齐 Android Dimensions.kt 的逻辑尺寸，动态字体允许行高向上扩展。
enum AppLayout {
    static let rowHeight: CGFloat = 64
    static let thumbnail: CGFloat = 48
    static let miniPlayerHeight: CGFloat = 64
    static let drawerMaxWidth: CGFloat = 300
    static let drawerRowHeight: CGFloat = 56
    static let playerInset: CGFloat = 32
    static let playerHeaderTop: CGFloat = 28
    static let coverGap: CGFloat = 33
    static let progressHeight: CGFloat = 54
    static let toolbarHeight: CGFloat = 48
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
    static let paper = adaptive(light: 0xFAF9F8, dark: 0x131215)
    static let panel = adaptive(light: 0xEEECEB, dark: 0x29272C)
    static let accent = adaptive(light: 0xBF263B, dark: 0xFF7182, contrastLight: 0x9F1429, contrastDark: 0xFFA3AD)
    static let accentSurface = adaptive(light: 0xF8E5E7, dark: 0x44232C)
    static let dock = adaptive(light: 0xF0EEED, dark: 0x2B292E)
    static let playerBase = color(0x15141C)
    static let contentInset: CGFloat = 20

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
            .scrollContentBackground(.hidden)
            .background(AnheTheme.paper)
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
            Text(title).font(.title2.weight(.bold)).foregroundStyle(.primary)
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
                .font(.system(size: emphasized ? 19 : 17, weight: .medium))
                .foregroundStyle(emphasized ? AnheTheme.accent : Color.secondary)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(emphasized ? .headline : .body)
                    .foregroundStyle(.primary)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: emphasized ? 50 : 34, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
