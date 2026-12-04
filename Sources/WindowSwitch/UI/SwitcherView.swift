import AppKit
import SwiftUI

struct VisualEffectBackdrop: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

@MainActor
final class SwitcherViewModel: ObservableObject {
    @Published var windows: [WindowItem] = []
    @Published var selectedIndex: Int = 0
    @Published var hoveredWindowID: CGWindowID?
    @Published var mode: SwitcherMode = .allWindows
    @Published var columnCount: Int = 1
    @Published var totalSpaceCount: Int = 1

    var onSelectWindow: ((WindowItem) -> Void)?
}

struct SwitcherView: View {
    @ObservedObject var viewModel: SwitcherViewModel
    @ObservedObject var thumbnailCache: ThumbnailCache
    @ObservedObject var settings: AppSettings
    @ObservedObject var permissions: PermissionsManager

    private let gridSpacing: CGFloat = 14
    private let panelPadding: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    let columns = Array(
                        repeating: GridItem(.fixed(settings.cardSize.cardWidth), spacing: gridSpacing, alignment: .top),
                        count: max(1, viewModel.columnCount)
                    )

                    LazyVGrid(columns: columns, alignment: .leading, spacing: gridSpacing) {
                        ForEach(Array(viewModel.windows.enumerated()), id: \.element.id) { index, item in
                            WindowCardView(
                                item: item,
                                thumbnail: thumbnailCache.thumbnails[item.id],
                                isSelected: index == viewModel.selectedIndex,
                                isHovered: viewModel.hoveredWindowID == item.id,
                                showSpaceBadge: viewModel.totalSpaceCount > 1,
                                cardSize: settings.cardSize,
                                onHoverChanged: { hovering in
                                    if hovering {
                                        viewModel.hoveredWindowID = item.id
                                    } else if viewModel.hoveredWindowID == item.id {
                                        viewModel.hoveredWindowID = nil
                                    }
                                },
                                onTap: {
                                    viewModel.onSelectWindow?(item)
                                }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(2)
                }
                .onChange(of: viewModel.selectedIndex) { _, newIndex in
                    guard viewModel.windows.indices.contains(newIndex) else { return }
                    let targetID = viewModel.windows[newIndex].id
                    withAnimation(.easeOut(duration: 0.1)) {
                        proxy.scrollTo(targetID, anchor: .center)
                    }
                }
            }
        }
        .padding(panelPadding)
        .background(
            VisualEffectBackdrop(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: viewModel.mode.isSameApp ? "macwindow.on.rectangle" : "square.grid.2x2")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text(headerTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("\(viewModel.windows.count)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }

            Spacer(minLength: 12)

            if !permissions.hasScreenRecording {
                Label("Screen Recording off", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else {
                Text(shortcutHint)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
    }

    private var headerTitle: String {
        switch viewModel.mode {
        case .allWindows:
            return "All Windows"
        case .sameApp(_, let appName):
            return appName
        }
    }

    private var shortcutHint: String {
        switch viewModel.mode {
        case .allWindows:
            return "Tab / ⇧Tab · ↑↓←→ · Esc"
        case .sameApp:
            return "` / ⇧` · ↑↓←→ · Esc"
        }
    }
}

private struct WindowCardView: View {
    let item: WindowItem
    let thumbnail: NSImage?
    let isSelected: Bool
    let isHovered: Bool
    let showSpaceBadge: Bool
    let cardSize: CardSize
    let onHoverChanged: (Bool) -> Void
    let onTap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.24))

                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                        .padding(6)
                        .opacity((item.isMinimized || item.isHidden) ? 0.65 : 1.0)
                } else {
                    VStack(spacing: 6) {
                        if let icon = item.appIcon {
                            Image(nsImage: icon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 48, height: 48)
                                .opacity((item.isMinimized || item.isHidden) ? 0.65 : 0.95)
                        } else {
                            Image(systemName: "macwindow")
                                .font(.system(size: 32, weight: .light))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                // Status badges (top-right)
                VStack {
                    HStack(spacing: 4) {
                        Spacer()
                        if item.isMinimized {
                            StatusBadge(icon: "minus.circle.fill", text: nil, tint: .orange)
                        }
                        if item.isHidden {
                            StatusBadge(icon: "eye.slash.fill", text: nil, tint: .secondary)
                        }
                        if item.isFullscreen {
                            StatusBadge(icon: "arrow.up.left.and.arrow.down.right", text: nil, tint: .blue)
                        }
                        if showSpaceBadge, let spaceIndex = item.spaceIndex {
                            StatusBadge(icon: nil, text: "S\(spaceIndex)", tint: .primary)
                        }
                    }
                    Spacer()
                }
                .padding(7)
            }
            .frame(height: cardSize.thumbnailHeight)

            HStack(spacing: 7) {
                if let icon = item.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: cardSize.iconSize, height: cardSize.iconSize)
                } else {
                    Image(systemName: "app.fill")
                        .font(.system(size: cardSize.iconSize - 4))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayTitle)
                        .font(.system(size: cardSize.titleFontSize, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if item.displayTitle != item.appName {
                        Text(item.appName)
                            .font(.system(size: max(10, cardSize.titleFontSize - 2)))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 0)
            }
            .frame(minHeight: 32, alignment: .center)
            .padding(.horizontal, 2)
        }
        .padding(8)
        .frame(width: cardSize.cardWidth)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(cardBackgroundColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: isSelected ? 2.5 : 1)
        )
        .shadow(color: isSelected ? Color.accentColor.opacity(0.28) : .clear, radius: 8, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onHover { hovering in
            onHoverChanged(hovering)
        }
        .onTapGesture {
            onTap()
        }
    }

    private var cardBackgroundColor: Color {
        if isSelected {
            return Color.accentColor.opacity(0.22)
        }
        if isHovered {
            return Color.primary.opacity(0.08)
        }
        return Color.primary.opacity(0.04)
    }

    private var cardBorderColor: Color {
        if isSelected {
            return Color.accentColor
        }
        if isHovered {
            return Color.white.opacity(0.24)
        }
        return Color.white.opacity(0.08)
    }
}

private struct StatusBadge: View {
    let icon: String?
    let text: String?
    let tint: Color

    var body: some View {
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
            }
            if let text {
                Text(text)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.45), in: Capsule())
    }
}
