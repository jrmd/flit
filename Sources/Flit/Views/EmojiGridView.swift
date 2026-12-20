import FlitCore
import SwiftUI

/// Rich Liquid Glass emoji picker grid popover aligned flush below Flit's dual-pill capsule.
public struct EmojiGridView: View {
    public static let columns = 8
    public static let popoverWidth: CGFloat = 500
    public static let popoverHeight: CGFloat = 372

    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: LauncherViewModel
    @State private var hoveredID: String?

    public var onSelectEmoji: ((TargetItem) -> Void)?
    public var onToggleMode: (() -> Void)?

    public init(
        viewModel: LauncherViewModel,
        onSelectEmoji: ((TargetItem) -> Void)? = nil,
        onToggleMode: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.onSelectEmoji = onSelectEmoji
        self.onToggleMode = onToggleMode
    }

    private var items: [TargetItem] {
        viewModel.filteredTargetMatches
    }

    private var clampedSelectedIndex: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(0, viewModel.selectedIndex), items.count - 1)
    }

    private var activeItem: TargetItem? {
        guard items.indices.contains(clampedSelectedIndex) else { return nil }
        return items[clampedSelectedIndex]
    }

    private var activeEmoji: EmojiPayload? {
        guard let activeItem, case .emoji(let payload) = activeItem.payload else {
            return nil
        }
        return payload
    }

    private var isQueryActive: Bool {
        !viewModel.targetQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sectionHeaderTitle: String {
        if isQueryActive {
            return "Search Results"
        }
        if viewModel.emojiCategoryFilter == .all {
            return "All Emojis"
        }
        return viewModel.emojiCategoryFilter.displayName
    }

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: Self.columns)
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)

        VStack(spacing: 0) {
            categoryBar(palette: palette)

            Rectangle()
                .fill(palette.dropdownBorder)
                .frame(height: 1)

            gridContent(palette: palette)

            Rectangle()
                .fill(palette.dropdownBorder)
                .frame(height: 1)

            footerBar(palette: palette)
        }
        .frame(width: Self.popoverWidth, height: Self.popoverHeight)
        .background {
            ZStack {
                LiquidGlassSurface(cornerRadius: FlitMetrics.dropdownRadius)
                RoundedRectangle(cornerRadius: FlitMetrics.dropdownRadius, style: .continuous)
                    .fill(palette.dropdownBg)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: FlitMetrics.dropdownRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: FlitMetrics.dropdownRadius, style: .continuous)
                .strokeBorder(palette.dropdownBorder, lineWidth: 1)
        }
        .overlay {
            SpecularTopHighlight(cornerRadius: FlitMetrics.dropdownRadius, color: palette.capsuleSpecular)
        }
        .shadow(
            color: palette.capsuleShadow,
            radius: 12,
            x: 0,
            y: 6
        )
    }

    private func categoryBar(palette: FlitPalette) -> some View {
        HStack(spacing: 2) {
            ForEach(EmojiCategory.allCases) { category in
                let isSelected = viewModel.emojiCategoryFilter == category
                EmojiCategoryIconButton(
                    category: category,
                    isSelected: isSelected,
                    palette: palette
                ) {
                    viewModel.setEmojiCategory(category)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
    }

    @ViewBuilder
    private func gridContent(palette: FlitPalette) -> some View {
        if items.isEmpty {
            VStack(spacing: 0) {
                sectionHeader(palette: palette)
                emptyState(palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        sectionHeader(palette: palette)

                        LazyVGrid(columns: gridColumns, spacing: 8) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                let character = emojiCharacter(for: item)
                                let isSelected = index == clampedSelectedIndex
                                let isHovered = hoveredID == item.id

                                EmojiGridCell(
                                    character: character,
                                    accessibilityName: item.title,
                                    isSelected: isSelected,
                                    isHovered: isHovered,
                                    palette: palette
                                )
                                .id(item.id)
                                .onHover { hovering in
                                    if hovering {
                                        hoveredID = item.id
                                    } else if hoveredID == item.id {
                                        hoveredID = nil
                                    }
                                }
                                .onTapGesture {
                                    if let onSelectEmoji {
                                        onSelectEmoji(item)
                                    } else {
                                        viewModel.selectTarget(item, executeImmediately: true)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 4)
                        .padding(.bottom, 12)
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: viewModel.selectedIndex) { _, _ in
                    guard let target = activeItem else { return }
                    withAnimation(.easeOut(duration: 0.10)) {
                        proxy.scrollTo(target.id)
                    }
                }
                .onChange(of: viewModel.emojiCategoryFilter) { _, _ in
                    if let first = items.first {
                        proxy.scrollTo(first.id, anchor: .top)
                    }
                }
                .onChange(of: viewModel.targetQuery) { _, _ in
                    if let first = items.first {
                        proxy.scrollTo(first.id, anchor: .top)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sectionHeader(palette: FlitPalette) -> some View {
        HStack {
            Text(sectionHeaderTitle)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.inkMuted)
                .lineLimit(1)

            Spacer()

            Text("\(items.count)")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(palette.inkMuted.opacity(0.85))
        }
        .padding(.horizontal, 16)
        .frame(height: 22)
        .padding(.top, 4)
    }

    private func emptyState(palette: FlitPalette) -> some View {
        let isRecent = viewModel.emojiCategoryFilter == .recent
        let iconName: String = isRecent ? "clock" : "magnifyingglass"
        let heading: String = isRecent ? "No recent emojis yet" : "No emojis match"
        let subtitle: String = isRecent
            ? "Pick an emoji to build your recents"
            : "Try a different keyword or category"

        return VStack(spacing: 6) {
            Image(systemName: iconName)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(palette.inkMuted)
                .padding(.bottom, 2)

            Text(heading)
                .font(FlitTypography.rowTitle)
                .foregroundStyle(palette.inkSecondary)

            Text(subtitle)
                .font(FlitTypography.rowHint)
                .foregroundStyle(palette.inkMuted)
        }
        .padding(.horizontal, 24)
    }

    private func footerBar(palette: FlitPalette) -> some View {
        HStack(spacing: 10) {
            if let item = activeItem {
                let character = activeEmoji?.character ?? emojiCharacter(for: item)
                let title = activeEmoji?.name ?? item.title

                Text(character)
                    .font(.system(size: 22))
                    .fixedSize()
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let shortcode = activeEmoji?.shortcode, !shortcode.isEmpty {
                        let formatted = shortcode.hasPrefix(":") ? shortcode : ":\(shortcode):"
                        Text(formatted)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundStyle(palette.inkMuted)
                            .lineLimit(1)
                    } else if let category = activeEmoji?.category {
                        Text(category.displayName)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(palette.inkMuted)
                            .lineLimit(1)
                    }
                }
            } else {
                Text("\(items.count) emojis")
                    .font(FlitTypography.rowHint)
                    .foregroundStyle(palette.inkMuted)
            }

            Spacer(minLength: 10)

            EmojiListModeButton(palette: palette) {
                if let onToggleMode {
                    onToggleMode()
                } else {
                    viewModel.togglePresentationMode()
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
    }

    private func emojiCharacter(for item: TargetItem) -> String {
        switch item.payload {
        case .emoji(let payload):
            return payload.character
        default:
            if case .emoji(let char) = item.icon {
                return char
            }
            return item.title
        }
    }
}

private struct EmojiCategoryIconButton: View {
    let category: EmojiCategory
    let isSelected: Bool
    let palette: FlitPalette
    let action: () -> Void

    @State private var isHovered = false

    private static let radius: CGFloat = 9

    var body: some View {
        Button(action: action) {
            Image(systemName: category.sfSymbol)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(
                    isSelected ? palette.inkPrimary : (isHovered ? palette.inkSecondary : palette.inkMuted)
                )
                .frame(width: 34, height: 30)
                .background {
                    if isSelected {
                        ZStack {
                            RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                                .fill(palette.rowActiveBg)
                            BayerDitherView(style: .segment, opacity: 0.85)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
                    } else if isHovered {
                        RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                            .fill(palette.badgeBg.opacity(0.65))
                    }
                }
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                            .strokeBorder(palette.rowActiveBorder, lineWidth: 1)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(category.displayName)
        .accessibilityLabel(category.displayName)
    }
}

private struct EmojiListModeButton: View {
    let palette: FlitPalette
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 10.5, weight: .medium))
                Text("List")
                    .font(.system(size: 11.5, weight: .medium))
                Text("⌘G")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(isHovered ? palette.inkSecondary : palette.inkMuted)
                    .padding(.horizontal, 4.5)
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
            .foregroundStyle(isHovered ? palette.inkPrimary : palette.inkSecondary)
            .padding(.leading, 9)
            .padding(.trailing, 5)
            .padding(.vertical, 4)
            .background {
                Capsule(style: .continuous)
                    .fill(palette.dropdownBg.opacity(isHovered ? 0.95 : 0.7))
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        isHovered ? palette.pillFocusBorder.opacity(0.65) : palette.dropdownBorder,
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help("Switch to compact List view (⌘G)")
        .accessibilityLabel("Switch to compact List view. Press Command G.")
    }
}

private struct EmojiGridCell: View {
    let character: String
    let accessibilityName: String
    let isSelected: Bool
    let isHovered: Bool
    let palette: FlitPalette

    private static let radius: CGFloat = 12

    var body: some View {
        ZStack {
            Text(character)
                .font(.system(size: 28))
                .fixedSize()
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(1, contentMode: .fit)
        .background {
            if isSelected {
                ZStack {
                    RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                        .fill(palette.rowActiveBg)
                    BayerDitherView(style: .gridCell, opacity: 1.0)
                }
                .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            } else if isHovered {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .fill(palette.badgeBg.opacity(0.75))
            }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(palette.rowActiveBorder, lineWidth: 1)
            } else if isHovered {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(palette.badgeBorder.opacity(0.65), lineWidth: 1)
            }
        }
        .overlay {
            if isSelected {
                SpecularTopHighlight(cornerRadius: Self.radius, color: palette.capsuleSpecular.opacity(0.75))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .scaleEffect(isSelected ? 1.03 : (isHovered ? 1.015 : 1.0))
        .animation(.easeOut(duration: 0.1), value: isSelected)
        .animation(.easeOut(duration: 0.08), value: isHovered)
        .accessibilityLabel(accessibilityName)
    }
}
