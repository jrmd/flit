import FlitCore
import SwiftUI

/// Compact 260pt Liquid Glass secondary actions menu invoked via `⌘K` on plugin items.
public struct PluginSecondaryActionsPopover: View {
    public static let popoverWidth: CGFloat = 260
    private static let maxVisibleRows: Int = 6
    private static let rowHeight: CGFloat = 34
    private static let rowGap: CGFloat = 2

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredID: String?

    public let actions: [PluginSecondaryAction]
    public let selectedIndex: Int
    public let onSelect: (PluginSecondaryAction) -> Void

    public init(
        actions: [PluginSecondaryAction],
        selectedIndex: Int,
        onSelect: @escaping (PluginSecondaryAction) -> Void
    ) {
        self.actions = actions
        self.selectedIndex = selectedIndex
        self.onSelect = onSelect
    }

    private var clampedSelectedIndex: Int {
        guard !actions.isEmpty else { return 0 }
        return min(max(0, selectedIndex), actions.count - 1)
    }

    private var viewportHeight: CGFloat {
        let visibleCount = max(1, min(actions.count, Self.maxVisibleRows))
        return CGFloat(visibleCount) * Self.rowHeight
            + CGFloat(max(0, visibleCount - 1)) * Self.rowGap
            + 2
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)

        Group {
            if actions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(palette.inkMuted)
                    Text("No actions available")
                        .font(FlitTypography.rowHint)
                        .foregroundStyle(palette.inkMuted)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .frame(height: Self.rowHeight)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: Self.rowGap) {
                            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                                let isActive = index == clampedSelectedIndex
                                let isHovered = hoveredID == action.id

                                PluginSecondaryActionRow(
                                    action: action,
                                    isActive: isActive,
                                    isHovered: isHovered,
                                    rowHeight: Self.rowHeight,
                                    palette: palette
                                )
                                .id(action.id)
                                .onHover { hovering in
                                    if hovering {
                                        hoveredID = action.id
                                    } else if hoveredID == action.id {
                                        hoveredID = nil
                                    }
                                }
                                .onTapGesture {
                                    onSelect(action)
                                }
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: viewportHeight)
                    .onChange(of: selectedIndex) { _, _ in
                        guard actions.indices.contains(clampedSelectedIndex) else { return }
                        withAnimation(.easeOut(duration: 0.08)) {
                            proxy.scrollTo(actions[clampedSelectedIndex].id)
                        }
                    }
                    .onAppear {
                        if actions.indices.contains(clampedSelectedIndex) {
                            proxy.scrollTo(actions[clampedSelectedIndex].id)
                        }
                    }
                }
            }
        }
        .padding(FlitMetrics.dropdownPadding)
        .frame(width: Self.popoverWidth)
        .background {
            ZStack {
                LiquidGlassSurface(cornerRadius: 14)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.dropdownBg)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.dropdownBorder, lineWidth: 1)
        }
        .overlay {
            SpecularTopHighlight(cornerRadius: 14, color: palette.capsuleSpecular)
        }
        .shadow(
            color: palette.capsuleShadow,
            radius: 12,
            x: 0,
            y: 6
        )
    }
}

private struct PluginSecondaryActionRow: View {
    let action: PluginSecondaryAction
    let isActive: Bool
    let isHovered: Bool
    let rowHeight: CGFloat
    let palette: FlitPalette

    private static let radius: CGFloat = 9

    private var iconSpec: IconSpec {
        if let raw = action.icon, !raw.isEmpty {
            return PluginIconResolver.resolve(raw, pluginDirectory: nil)
        }
        switch action.kind {
        case .openURL: return .sfSymbol(name: "arrow.up.right.square")
        case .openFile: return .sfSymbol(name: "doc")
        case .revealInFinder: return .sfSymbol(name: "folder")
        case .copyText: return .sfSymbol(name: "doc.on.doc")
        case .runStep: return .sfSymbol(name: "play.fill")
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            FlitIconView(
                spec: iconSpec,
                size: 13.5,
                tint: isActive ? palette.inkPrimary : palette.inkSecondary
            )
            .frame(width: 16, height: 16)

            Text(action.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isActive || isHovered ? palette.inkPrimary : palette.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            if let shortcut = action.shortcut, !shortcut.isEmpty {
                Text(shortcut)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(isActive ? palette.inkSecondary : palette.inkMuted)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(palette.badgeBg)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(palette.badgeBorder, lineWidth: 1)
                    }
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: rowHeight)
        .background {
            if isActive {
                ZStack {
                    RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                        .fill(palette.rowActiveBg)
                    BayerDitherView(style: .rowHighlight)
                }
                .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            } else if isHovered {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .fill(palette.badgeBg.opacity(0.65))
            }
        }
        .overlay {
            if isActive {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(palette.rowActiveBorder, lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    }
}
