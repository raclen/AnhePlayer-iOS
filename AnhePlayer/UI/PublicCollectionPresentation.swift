import SwiftUI
import UIKit
import ImageIO

/// 紧凑平台栏只改变所选目录，不触发所有平台同时搜索。
struct PublicPlatformBar: View {
    let platforms: [MusicPlatform]
    @Binding var selection: MusicPlatform
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(platforms, id: \.self) { platform in
                        Button { selection = platform } label: {
                            Text(shortTitle(platform)).font(AnheTypography.main.weight(selection == platform ? .semibold : .regular))
                                .lineLimit(1).fixedSize()
                                .foregroundStyle(selection == platform ? AnheTheme.accent : AnheTheme.subText)
                                .padding(.horizontal, typeSize.isAccessibilitySize ? 16 : 12)
                                .frame(minHeight: AppLayout.controlHeight)
                                .background(selection == platform ? AnheTheme.accentSurface : Color.clear, in: Capsule())
                        }
                        .buttonStyle(AnheButtonStyle(kind: .plain))
                        .accessibilityLabel(platform.title)
                        .accessibilityAddTraits(selection == platform ? .isSelected : [])
                        .id(platform)
                    }
                }
            }
            .onChange(of: selection) { value in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { proxy.scrollTo(value, anchor: .center) }
            }
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
        }
        .accessibilityLabel("在线平台")
    }

    private func shortTitle(_ platform: MusicPlatform) -> String {
        switch platform { case .qq: return "QQ音乐"; case .qishui: return "汽水"; default: return platform.title }
    }
}

struct PublicCollectionHeader<Actions: View>: View {
    let title: String
    let subtitle: String
    let artwork: URL?
    let description: String
    let symbol: String
    @ViewBuilder let actions: () -> Actions
    @State private var expanded = false
    @ScaledMetric private var coverSize: CGFloat = 68

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                PublicCollectionArtwork(artwork: artwork, symbol: symbol, size: min(coverSize, 96), radius: AnheShape.small)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(AnheTypography.title).foregroundStyle(AnheTheme.text).lineLimit(3)
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText)
                }
                Spacer(minLength: 0)
            }
            if !description.isEmpty {
                DisclosureGroup("查看说明", isExpanded: $expanded) {
                    Text(description).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }
                .font(AnheTypography.sub)
                .tint(AnheTheme.accent)
            }
            actions()
        }
        .padding(AppLayout.padding)
        .anheCardSurface(radius: AnheShape.small)
    }
}

struct PublicCollectionArtwork: View {
    let artwork: URL?
    let symbol: String
    let size: CGFloat
    var radius: CGFloat = AnheShape.thumb
    @State private var image: UIImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { shape.fill(AnheTheme.subtleSurface)
                .overlay { Image(systemName: symbol).foregroundStyle(AnheTheme.accent) } }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay { shape.strokeBorder(AnheTheme.stroke, lineWidth: 1 / max(displayScale, 1)) }
        .accessibilityHidden(true)
        .task(id: artwork) {
            image = nil
            guard let artwork, let url = Web.secureURL(artwork.absoluteString) else { return }
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.httpShouldHandleCookies = false
            guard let (data, _) = try? await Web.read(request, using: KuwoPublicDiscovery.transport, validateResponse: { response in
                guard (200..<300).contains(response.statusCode), response.mimeType?.hasPrefix("image/") == true else {
                    throw PlayerIssue("公开封面暂不可用。")
                }
            }), !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 288,
                    kCGImageSourceCreateThumbnailWithTransform: true
                  ] as CFDictionary) else { return }
            image = UIImage(cgImage: thumbnail)
        }
    }
}

struct PublicPlaylistRow: View {
    let item: PlaylistSearch.Item
    let artwork: URL?

    var body: some View {
        HStack(spacing: 12) {
            PublicCollectionArtwork(artwork: artwork, symbol: "music.note.list", size: AppLayout.thumbnail)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(AnheTypography.main).foregroundStyle(AnheTheme.text).lineLimit(2)
                let subtitle = [item.creator, item.songCount.map { "\($0) 首" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                if !subtitle.isEmpty { Text(subtitle).font(AnheTypography.sub).foregroundStyle(AnheTheme.subText).lineLimit(1) }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                .foregroundStyle(AnheTheme.subText.opacity(0.6)).accessibilityHidden(true)
        }.frame(minHeight: AppLayout.rowHeight).contentShape(Rectangle())
    }
}
