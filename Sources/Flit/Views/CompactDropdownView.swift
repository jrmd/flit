import FlitCore
import SwiftUI

/// Compact 4-row-tall scrollable Tuna-style dropdown matching `components/target-dropdown.elyx`
/// and `target-row.elyx`. Shows up to 4 visible rows at a time while smoothly scrolling all matches.
public struct CompactDropdownView: View {
    @Environment(\.colorScheme) private var colorScheme
    public let width: CGFloat
    public let rows: [CompactDropdownRow]
    public let selectedIndex: Int
    public let onSelectRow: (Int) -> Void

    public init(
        width: CGFloat,
        rows: [CompactDropdownRow],
        selectedIndex: Int,
        onSelectRow: @escaping (Int) -> Void
    ) {
        self.width = width
        self.rows = rows
        self.selectedIndex = selectedIndex
        self.onSelectRow = onSelectRow
    }

    private var viewportHeight: CGFloat {
        let visibleCount = max(1, min(rows.count, FlitMetrics.maxCompactRows))
        return CGFloat(visibleCount) * FlitMetrics.rowHeight
            + CGFloat(max(0, visibleCount - 1)) * FlitMetrics.dropdownRowGap
            + 2 // Keeps active row 1pt border unclipped at top/bottom edges
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)

        Group {
            if rows.isEmpty {
                emptyRow(palette: palette)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: FlitMetrics.dropdownRowGap) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                CompactDropdownRowView(
                                    row: row,
                                    isActive: index == selectedIndex,
                                    palette: palette
                                )
                                .id(row.id)
                                .contentShape(RoundedRectangle(cornerRadius: FlitMetrics.rowRadius, style: .continuous))
                                .onTapGesture {
                                    onSelectRow(index)
                                }
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: viewportHeight)
                    .onChange(of: selectedIndex) { _, newIndex in
                        guard rows.indices.contains(newIndex) else { return }
                        withAnimation(.easeOut(duration: 0.08)) {
                            proxy.scrollTo(rows[newIndex].id)
                        }
                    }
                    .onChange(of: rows.first?.id) { _, firstID in
                        guard let firstID else { return }
                        proxy.scrollTo(firstID, anchor: .top)
                    }
                    .onAppear {
                        if rows.indices.contains(selectedIndex) {
                            proxy.scrollTo(rows[selectedIndex].id)
                        }
                    }
                }
            }
        }
        .padding(FlitMetrics.dropdownPadding)
        .frame(width: width)
        .background {
            ZStack {
                LiquidGlassSurface(cornerRadius: FlitMetrics.dropdownRadius)
                RoundedRectangle(cornerRadius: FlitMetrics.dropdownRadius, style: .continuous)
                    .fill(palette.dropdownBg)
            }
        }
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

    private func emptyRow(palette: FlitPalette) -> some View {
        HStack(spacing: FlitMetrics.rowLeadingGap) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(palette.inkMuted)
                .frame(width: FlitMetrics.iconMedium, height: FlitMetrics.iconMedium)

            Text("No matches")
                .font(FlitTypography.rowTitle)
                .foregroundStyle(palette.inkMuted)

            Spacer()
        }
        .padding(.horizontal, FlitMetrics.rowPaddingHorizontal)
        .frame(height: FlitMetrics.rowHeight)
    }
}

public struct CompactDropdownRow: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let kindHint: String?
    public let icon: IconSpec
    public let matchedRanges: [MatchedRange]

    public init(
        id: String,
        title: String,
        kindHint: String? = nil,
        icon: IconSpec,
        matchedRanges: [MatchedRange] = []
    ) {
        self.id = id
        self.title = title
        self.kindHint = kindHint
        self.icon = icon
        self.matchedRanges = matchedRanges
    }

    public static func from(actionMatch: ActionMatch) -> CompactDropdownRow {
        let hint: String
        switch actionMatch.action.kind {
        case .openFile, .revealInFinder, .openWith: hint = "File"
        case .launchApp: hint = "App"
        case .terminal: hint = "Terminal"
        case .systemCommand: hint = "System"
        case .caffeinate: hint = "Utility"
        case .emoji: hint = "Emoji"
        case .clipboard: hint = "Clipboard"
        case .calculator: hint = "Result"
        case .currency: hint = "Currency"
        case .timeZone: hint = "Time"
        case .weather: hint = "Weather"
        case .plugin: hint = "Plugin"
        case .custom: hint = "Action"
        }
        return CompactDropdownRow(
            id: actionMatch.id,
            title: actionMatch.action.title,
            kindHint: actionMatch.action.subtitle == "Running" ? "Running" : hint,
            icon: actionMatch.action.icon,
            matchedRanges: actionMatch.matchedRanges
        )
    }

    public static func from(target: TargetItem) -> CompactDropdownRow {
        CompactDropdownRow(
            id: target.id,
            title: target.title,
            kindHint: target.kindHint,
            icon: target.icon,
            matchedRanges: target.matchedRanges
        )
    }
}

private struct CompactDropdownRowView: View {
    let row: CompactDropdownRow
    let isActive: Bool
    let palette: FlitPalette

    var body: some View {
        let stringRanges = row.matchedRanges.compactMap { $0.stringIndexRange(in: row.title) }

        HStack(spacing: FlitMetrics.gapSM) {
            HStack(spacing: FlitMetrics.rowLeadingGap) {
                FlitIconView(
                    spec: row.icon,
                    size: FlitMetrics.iconMedium,
                    tint: isActive ? palette.inkPrimary : palette.inkSecondary
                )

                Text(
                    FlitMatchText.attributed(
                        row.title,
                        matchedRanges: stringRanges,
                        primaryColor: palette.inkPrimary,
                        underlineColor: palette.matchUnderline
                    )
                )
                .font(FlitTypography.rowTitle)
                .lineLimit(1)
                .truncationMode(.tail)
            }

            Spacer(minLength: FlitMetrics.gapSM)

            if let kindHint = row.kindHint {
                Text(kindHint)
                    .font(FlitTypography.rowHint)
                    .foregroundStyle(isActive ? palette.inkSecondary : palette.inkMuted)
                    .lineLimit(1)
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
                    BayerDitherView(style: .rowHighlight)
                }
                .clipShape(RoundedRectangle(cornerRadius: FlitMetrics.rowRadius, style: .continuous))
            }
        }
        .overlay {
            if isActive {
                RoundedRectangle(cornerRadius: FlitMetrics.rowRadius, style: .continuous)
                    .strokeBorder(palette.rowActiveBorder, lineWidth: 1)
            }
        }
    }
}

private extension FlitMetrics {
    static let gapSM: CGFloat = 8
}
