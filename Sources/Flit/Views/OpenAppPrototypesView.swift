import FlitCore
import SwiftUI

/// 3-segment compact pill control cycling between `Open` presentation modes
/// (`Smart` | `List` | `Grid`) plus a tiny `⌘G` keycap badge.
public struct OpenPrototypeToggle: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @State private var hoveredMode: OpenPrototypeMode?

    public let mode: OpenPrototypeMode
    public let onSelectMode: ((OpenPrototypeMode) -> Void)?
    public let onCycle: () -> Void

    public init(
        mode: OpenPrototypeMode,
        onSelectMode: ((OpenPrototypeMode) -> Void)? = nil,
        onCycle: @escaping () -> Void
    ) {
        self.mode = mode
        self.onSelectMode = onSelectMode
        self.onCycle = onCycle
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)

        HStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(OpenPrototypeMode.allCases) { option in
                    let isSelected = mode == option
                    let isItemHovered = hoveredMode == option

                    Button {
                        if isSelected {
                            onCycle()
                        } else if let onSelectMode {
                            onSelectMode(option)
                        } else {
                            onCycle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: option.sfSymbol)
                                .font(.system(size: 8.5, weight: isSelected ? .semibold : .medium))
                            Text(option.displayName)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(
                            isSelected ? palette.inkPrimary : (isItemHovered ? palette.inkSecondary : palette.inkMuted)
                        )
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background {
                            if isSelected {
                                ZStack {
                                    Capsule(style: .continuous)
                                        .fill(palette.rowActiveBg)
                                    BayerDitherView(style: .segment, opacity: 0.95)
                                }
                                .clipShape(Capsule(style: .continuous))
                            } else if isItemHovered {
                                Capsule(style: .continuous)
                                    .fill(palette.badgeBg.opacity(0.6))
                            }
                        }
                        .overlay {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .strokeBorder(palette.rowActiveBorder, lineWidth: 1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        if hovering {
                            hoveredMode = option
                        } else if hoveredMode == option {
                            hoveredMode = nil
                        }
                    }
                }
            }
            .padding(2)
            .background {
                Capsule(style: .continuous)
                    .fill(palette.badgeBg.opacity(0.65))
            }

            Button(action: onCycle) {
                Text("⌘G")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(isHovered ? palette.inkSecondary : palette.inkMuted)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(palette.badgeBg)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(palette.badgeBorder, lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 2)
        .padding(.trailing, 4)
        .padding(.vertical, 2)
        .background {
            Capsule(style: .continuous)
                .fill(palette.dropdownBg.opacity(isHovered ? 0.96 : 0.72))
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(
                    isHovered ? palette.pillFocusBorder.opacity(0.65) : palette.dropdownBorder,
                    lineWidth: 1
                )
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help("Cycle Open view: Smart / List / Grid (⌘G)")
        .accessibilityLabel("Open mode: \(mode.displayName). Press Command G to cycle.")
    }
}

/// Expanded scrollable list popover for the `Open` action with filter pills
/// (`Not Running`, `All`, `Running`, `Files`) and Bayer dither row highlighting.
public struct OpenExpandedListView: View {
    public static let popoverWidth: CGFloat = 440
    public static let popoverHeight: CGFloat = 316

    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: LauncherViewModel
    @State private var hoveredID: String?

    public var onSelectItem: ((TargetItem) -> Void)?
    public var onCycleMode: (() -> Void)?

    public init(
        viewModel: LauncherViewModel,
        onSelectItem: ((TargetItem) -> Void)? = nil,
        onCycleMode: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.onSelectItem = onSelectItem
        self.onCycleMode = onCycleMode
    }

    private var items: [TargetItem] {
        viewModel.visibleTargetMatches
    }

    private var clampedSelectedIndex: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(0, viewModel.selectedIndex), items.count - 1)
    }

    private var isQueryActive: Bool {
        !viewModel.targetQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)

        VStack(spacing: 0) {
            OpenFilterBar(
                filters: OpenTargetFilter.allCases,
                selected: viewModel.openTargetFilter,
                isDimmed: isQueryActive,
                palette: palette
            ) { filter in
                viewModel.setOpenTargetFilter(filter)
            }

            Rectangle()
                .fill(palette.dropdownBorder)
                .frame(height: 1)

            listContent(palette: palette)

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

    @ViewBuilder
    private func listContent(palette: FlitPalette) -> some View {
        if items.isEmpty {
            OpenEmptyState(
                filter: viewModel.openTargetFilter,
                hasQuery: isQueryActive,
                palette: palette
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: FlitMetrics.dropdownRowGap) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            OpenExpandedListRow(
                                item: item,
                                isActive: index == clampedSelectedIndex,
                                isHovered: hoveredID == item.id,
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
                                if let onSelectItem {
                                    onSelectItem(item)
                                } else {
                                    viewModel.selectTarget(item, executeImmediately: true)
                                }
                            }
                        }
                    }
                    .padding(FlitMetrics.dropdownPadding)
                }
                .scrollIndicators(.automatic)
                .onChange(of: viewModel.selectedIndex) { _, _ in
                    guard items.indices.contains(clampedSelectedIndex) else { return }
                    withAnimation(.easeOut(duration: 0.10)) {
                        proxy.scrollTo(items[clampedSelectedIndex].id)
                    }
                }
                .onChange(of: viewModel.openTargetFilter) { _, _ in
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

    private func footerBar(palette: FlitPalette) -> some View {
        let countLabel: String = {
            if isQueryActive {
                return items.count == 1 ? "1 match · All" : "\(items.count) matches · All"
            }
            return items.count == 1 ? "1 item" : "\(items.count) items"
        }()

        return HStack(spacing: 8) {
            Text(countLabel)
                .font(FlitTypography.rowHint)
                .foregroundStyle(palette.inkMuted)
                .lineLimit(1)

            Spacer(minLength: 8)

            OpenPrototypeToggle(
                mode: viewModel.openPrototypeMode,
                onSelectMode: { viewModel.setOpenPrototypeMode($0) },
                onCycle: {
                    if let onCycleMode {
                        onCycleMode()
                    } else {
                        viewModel.cycleOpenPrototypeMode()
                    }
                }
            )
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
    }
}

/// 5-column visual app grid popover for the `Open` action with crisp `36×36` icons,
/// status/filter pills (`Not Running`, `All`, `Running`), and Bayer dither cell highlights.
public struct OpenAppGridView: View {
    public static let columns = 5
    public static let popoverWidth: CGFloat = 460
    public static let popoverHeight: CGFloat = 324

    private static let gridFilters: [OpenTargetFilter] = [.notRunning, .all, .running]

    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: LauncherViewModel
    @State private var hoveredID: String?

    public var onSelectItem: ((TargetItem) -> Void)?
    public var onCycleMode: (() -> Void)?

    public init(
        viewModel: LauncherViewModel,
        onSelectItem: ((TargetItem) -> Void)? = nil,
        onCycleMode: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.onSelectItem = onSelectItem
        self.onCycleMode = onCycleMode
    }

    private var items: [TargetItem] {
        viewModel.visibleTargetMatches
    }

    private var clampedSelectedIndex: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(0, viewModel.selectedIndex), items.count - 1)
    }

    private var activeItem: TargetItem? {
        guard items.indices.contains(clampedSelectedIndex) else { return nil }
        return items[clampedSelectedIndex]
    }

    private var isQueryActive: Bool {
        !viewModel.targetQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 6), count: Self.columns)
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)

        VStack(spacing: 0) {
            OpenFilterBar(
                filters: Self.gridFilters,
                selected: viewModel.openTargetFilter,
                isDimmed: isQueryActive,
                palette: palette
            ) { filter in
                viewModel.setOpenTargetFilter(filter)
            }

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

    @ViewBuilder
    private func gridContent(palette: FlitPalette) -> some View {
        if items.isEmpty {
            OpenEmptyState(
                filter: viewModel.openTargetFilter,
                hasQuery: isQueryActive,
                palette: palette
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVGrid(columns: gridColumns, spacing: 6) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            OpenAppGridCell(
                                item: item,
                                isSelected: index == clampedSelectedIndex,
                                isHovered: hoveredID == item.id,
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
                                if let onSelectItem {
                                    onSelectItem(item)
                                } else {
                                    viewModel.selectTarget(item, executeImmediately: true)
                                }
                            }
                        }
                    }
                    .padding(10)
                }
                .scrollIndicators(.automatic)
                .onChange(of: viewModel.selectedIndex) { _, _ in
                    guard let target = activeItem else { return }
                    withAnimation(.easeOut(duration: 0.10)) {
                        proxy.scrollTo(target.id)
                    }
                }
                .onChange(of: viewModel.openTargetFilter) { _, _ in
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

    private func footerBar(palette: FlitPalette) -> some View {
        HStack(spacing: 8) {
            if let item = activeItem {
                FlitIconView(
                    spec: item.icon,
                    size: 16,
                    tint: palette.inkSecondary
                )

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(item.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if item.kindHint == "Running" {
                            Circle()
                                .fill(Color.green.opacity(0.85))
                                .frame(width: 5, height: 5)
                        }
                    }

                    Text(statusOrPath(for: item))
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                Text("\(items.count) items")
                    .font(FlitTypography.rowHint)
                    .foregroundStyle(palette.inkMuted)
            }

            Spacer(minLength: 8)

            OpenPrototypeToggle(
                mode: viewModel.openPrototypeMode,
                onSelectMode: { viewModel.setOpenPrototypeMode($0) },
                onCycle: {
                    if let onCycleMode {
                        onCycleMode()
                    } else {
                        viewModel.cycleOpenPrototypeMode()
                    }
                }
            )
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
    }

    private func statusOrPath(for item: TargetItem) -> String {
        let path: String? = switch item.payload {
        case .appURL(let url), .fileURL(let url), .folderURL(let url):
            url.path
        default:
            item.subtitle
        }

        if item.kindHint == "Running" {
            if let path, !path.isEmpty {
                return "Running · \(abbreviatePath(path))"
            }
            return "Running"
        }
        if let path, !path.isEmpty {
            return abbreviatePath(path)
        }
        return item.kindHint ?? "App"
    }

    private func abbreviatePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

// MARK: - Shared Private Components

private struct OpenFilterBar: View {
    let filters: [OpenTargetFilter]
    let selected: OpenTargetFilter
    let isDimmed: Bool
    let palette: FlitPalette
    let onSelect: (OpenTargetFilter) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(filters) { filter in
                        OpenFilterPill(
                            filter: filter,
                            isSelected: selected == filter,
                            palette: palette
                        ) {
                            onSelect(filter)
                            withAnimation(.easeOut(duration: 0.14)) {
                                proxy.scrollTo(filter.id, anchor: .center)
                            }
                        }
                        .id(filter.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }
            .scrollIndicators(.hidden)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.04),
                        .init(color: .black, location: 0.94),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .opacity(isDimmed ? 0.55 : 1.0)
            .animation(.easeOut(duration: 0.12), value: isDimmed)
        }
        .frame(height: 40)
    }
}

private struct OpenFilterPill: View {
    let filter: OpenTargetFilter
    let isSelected: Bool
    let palette: FlitPalette
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: filter.sfSymbol)
                    .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                Text(filter.displayName)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(
                isSelected ? palette.inkPrimary : (isHovered ? palette.inkSecondary : palette.inkMuted)
            )
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background {
                if isSelected {
                    ZStack {
                        Capsule(style: .continuous)
                            .fill(palette.rowActiveBg)
                        BayerDitherView(style: .segment, opacity: 0.9)
                    }
                    .clipShape(Capsule(style: .continuous))
                } else if isHovered {
                    Capsule(style: .continuous)
                        .fill(palette.badgeBg.opacity(0.6))
                }
            }
            .overlay {
                if isSelected {
                    Capsule(style: .continuous)
                        .strokeBorder(palette.rowActiveBorder, lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct OpenExpandedListRow: View {
    let item: TargetItem
    let isActive: Bool
    let isHovered: Bool
    let palette: FlitPalette

    var body: some View {
        let stringRanges = item.matchedRanges.compactMap { $0.stringIndexRange(in: item.title) }

        HStack(spacing: 8) {
            HStack(spacing: FlitMetrics.rowLeadingGap) {
                FlitIconView(
                    spec: item.icon,
                    size: FlitMetrics.iconMedium,
                    tint: isActive ? palette.inkPrimary : palette.inkSecondary
                )

                Text(
                    FlitMatchText.attributed(
                        item.title,
                        matchedRanges: stringRanges,
                        primaryColor: palette.inkPrimary,
                        underlineColor: palette.matchUnderline
                    )
                )
                .font(FlitTypography.rowTitle)
                .lineLimit(1)
                .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if let kindHint = item.kindHint {
                HStack(spacing: 4) {
                    if kindHint == "Running" {
                        Circle()
                            .fill(Color.green.opacity(0.85))
                            .frame(width: 5, height: 5)
                    }
                    Text(kindHint)
                        .font(FlitTypography.rowHint)
                        .foregroundStyle(isActive ? palette.inkSecondary : palette.inkMuted)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, FlitMetrics.rowPaddingHorizontal)
        .frame(maxWidth: .infinity)
        .frame(height: FlitMetrics.rowHeight)
        .background {
            if isActive {
                ZStack {
                    RoundedRectangle(cornerRadius: FlitMetrics.rowRadius, style: .continuous)
                        .fill(palette.rowActiveBg)
                    BayerDitherView(style: .rowHighlight, opacity: 1.0)
                }
                .clipShape(RoundedRectangle(cornerRadius: FlitMetrics.rowRadius, style: .continuous))
            } else if isHovered {
                RoundedRectangle(cornerRadius: FlitMetrics.rowRadius, style: .continuous)
                    .fill(palette.badgeBg.opacity(0.55))
            }
        }
        .overlay {
            if isActive {
                RoundedRectangle(cornerRadius: FlitMetrics.rowRadius, style: .continuous)
                    .strokeBorder(palette.rowActiveBorder, lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: FlitMetrics.rowRadius, style: .continuous))
    }
}

private struct OpenAppGridCell: View {
    let item: TargetItem
    let isSelected: Bool
    let isHovered: Bool
    let palette: FlitPalette

    private static let radius: CGFloat = 10

    var body: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .bottomTrailing) {
                FlitIconView(
                    spec: item.icon,
                    size: 34,
                    tint: isSelected ? palette.inkPrimary : palette.inkSecondary
                )

                if item.kindHint == "Running" {
                    Circle()
                        .fill(Color.green.opacity(0.9))
                        .frame(width: 7, height: 7)
                        .overlay {
                            Circle()
                                .strokeBorder(palette.dropdownBg, lineWidth: 1.2)
                        }
                        .offset(x: 2, y: 2)
                }
            }
            .frame(width: 38, height: 38)

            Text(item.title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .frame(height: 70)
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
                    .fill(palette.badgeBg.opacity(0.7))
            }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(palette.rowActiveBorder, lineWidth: 1)
            } else if isHovered {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(palette.badgeBorder.opacity(0.6), lineWidth: 1)
            }
        }
        .overlay {
            if isSelected {
                SpecularTopHighlight(cornerRadius: Self.radius, color: palette.capsuleSpecular.opacity(0.7))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .scaleEffect(isSelected ? 1.02 : (isHovered ? 1.01 : 1.0))
        .animation(.easeOut(duration: 0.1), value: isSelected)
        .animation(.easeOut(duration: 0.08), value: isHovered)
        .accessibilityLabel(item.title)
    }
}

private struct OpenEmptyState: View {
    let filter: OpenTargetFilter
    let hasQuery: Bool
    let palette: FlitPalette

    var body: some View {
        let iconName = hasQuery ? "magnifyingglass" : filter.sfSymbol
        let heading: String = hasQuery ? "No matching apps or files" : "No \(filter.displayName.lowercased()) items"
        let subtitle: String = hasQuery
            ? "Try a different search query"
            : "Switch filter pills or start typing to search everything"

        VStack(spacing: 6) {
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
}
