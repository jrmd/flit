import AppKit
import FlitCore
import SwiftUI

/// Rich 2-pane split Liquid Glass clipboard history popover sitting 8pt below Flit's dual-pill capsule.
public struct ClipboardPreviewView: View {
    public static let popoverWidth: CGFloat = 560
    public static let popoverHeight: CGFloat = 320
    public static let listPaneWidth: CGFloat = 230

    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: LauncherViewModel
    @State private var hoveredID: String?
    @State private var copiedItemID: String?

    public var onTogglePin: ((String) -> Void)?
    public var onDelete: ((String) -> Void)?
    public var onCopyOnly: ((ClipboardItemPayload) -> Void)?
    public var onSelectItem: ((TargetItem) -> Void)?
    public var onToggleMode: (() -> Void)?

    public init(
        viewModel: LauncherViewModel,
        onTogglePin: ((String) -> Void)? = nil,
        onDelete: ((String) -> Void)? = nil,
        onCopyOnly: ((ClipboardItemPayload) -> Void)? = nil,
        onSelectItem: ((TargetItem) -> Void)? = nil,
        onToggleMode: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.onTogglePin = onTogglePin
        self.onDelete = onDelete
        self.onCopyOnly = onCopyOnly
        self.onSelectItem = onSelectItem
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
        if items.indices.contains(clampedSelectedIndex) {
            return items[clampedSelectedIndex]
        }
        return viewModel.highlightedTarget
    }

    private var activePayload: ClipboardItemPayload? {
        guard let activeItem, case .clipboardItem(let payload) = activeItem.payload else {
            return nil
        }
        return payload
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)

        VStack(spacing: 0) {
            if items.isEmpty {
                emptyState(palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    leftListPane(palette: palette)
                        .frame(width: Self.listPaneWidth)

                    Rectangle()
                        .fill(palette.dropdownBorder)
                        .frame(width: 1)

                    rightPreviewPane(palette: palette)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Rectangle()
                .fill(palette.dropdownBorder)
                .frame(height: 1)

            bottomStrip(palette: palette)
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

    // MARK: - Left Pane

    private func leftListPane(palette: FlitPalette) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let payload = clipboardPayload(for: item)
                        let isSelected = index == clampedSelectedIndex
                        let isHovered = hoveredID == item.id

                        ClipboardListRow(
                            item: item,
                            payload: payload,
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
                        .onTapGesture(count: 2) {
                            if let onSelectItem {
                                onSelectItem(item)
                            } else {
                                viewModel.selectTarget(item, executeImmediately: true)
                            }
                        }
                        .onTapGesture(count: 1) {
                            let delta = index - viewModel.selectedIndex
                            if delta != 0 {
                                viewModel.moveSelection(by: delta)
                            }
                        }
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.hidden)
            .onChange(of: viewModel.selectedIndex) { _, _ in
                guard let target = activeItem else { return }
                withAnimation(.easeOut(duration: 0.10)) {
                    proxy.scrollTo(target.id)
                }
            }
        }
    }

    // MARK: - Right Pane

    @ViewBuilder
    private func rightPreviewPane(palette: FlitPalette) -> some View {
        if let payload = activePayload {
            VStack(spacing: 0) {
                previewContent(for: payload, palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                Rectangle()
                    .fill(palette.dropdownBorder)
                    .frame(height: 1)

                metadataFooter(for: payload, palette: palette)
            }
        } else if let item = activeItem {
            VStack(alignment: .leading, spacing: 8) {
                Text(item.title)
                    .font(FlitTypography.rowTitle)
                    .foregroundStyle(palette.inkPrimary)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(FlitTypography.rowHint)
                        .foregroundStyle(palette.inkSecondary)
                }
                Spacer()
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            emptyState(palette: palette)
        }
    }

    @ViewBuilder
    private func previewContent(for payload: ClipboardItemPayload, palette: FlitPalette) -> some View {
        switch payload.kind {
        case .image:
            imagePreview(for: payload, palette: palette)
        case .url:
            urlPreview(for: payload, palette: palette)
        case .file:
            filePreview(for: payload, palette: palette)
        case .color:
            colorPreview(for: payload, palette: palette)
        case .text:
            textPreview(for: payload, palette: palette)
        }
    }

    private func textPreview(for payload: ClipboardItemPayload, palette: FlitPalette) -> some View {
        let fullText = payload.text ?? payload.previewTitle
        let isCode = ClipboardFormatters.looksLikeCodeOrJSON(fullText)

        return ZStack(alignment: .topTrailing) {
            ScrollView(.vertical) {
                Text(fullText)
                    .font(
                        isCode
                            ? .system(size: 11.5, weight: .regular, design: .monospaced)
                            : .system(size: 12.5, weight: .regular)
                    )
                    .foregroundStyle(palette.inkPrimary)
                    .lineSpacing(isCode ? 3 : 3.5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .scrollIndicators(.automatic)

            if isCode {
                let badge = ClipboardFormatters.looksLikeJSON(fullText) ? "JSON" : "Code"
                Text(badge)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(palette.badgeBg)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(palette.badgeBorder, lineWidth: 1)
                    }
                    .padding(10)
            }
        }
    }

    private func urlPreview(for payload: ClipboardItemPayload, palette: FlitPalette) -> some View {
        let urlString = payload.url?.absoluteString ?? payload.text ?? payload.previewTitle
        let host = payload.url?.host ?? URL(string: urlString)?.host

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.badgeBg)
                        Image(systemName: "link")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.inkPrimary)
                    }
                    .frame(width: 28, height: 28)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(host ?? "Link")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)

                        Text("URL")
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(palette.inkMuted)
                    }

                    Spacer()

                    if let targetURL = payload.url ?? URL(string: urlString) {
                        Button {
                            NSWorkspace.shared.open(targetURL)
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.inkSecondary)
                                .padding(5)
                                .background {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(palette.badgeBg)
                                }
                        }
                        .buttonStyle(.plain)
                        .help("Open URL in default browser")
                    }
                }

                Text(urlString)
                    .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.inkSecondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(palette.pillLockedBg.opacity(0.65))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(palette.pillLockedBorder, lineWidth: 1)
                    }

                if let subtitle = payload.previewSubtitle, !subtitle.isEmpty, subtitle != urlString {
                    Text(subtitle)
                        .font(FlitTypography.rowHint)
                        .foregroundStyle(palette.inkMuted)
                        .textSelection(.enabled)
                }
            }
            .padding(14)
        }
        .scrollIndicators(.automatic)
    }

    private func imagePreview(for payload: ClipboardItemPayload, palette: FlitPalette) -> some View {
        let nsImage = ClipboardImageCache.image(for: payload)

        return VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.pillLockedBg.opacity(0.55))
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.pillLockedBorder, lineWidth: 1)

                if let nsImage {
                    Image(nsImage: nsImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(8)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.system(size: 22, weight: .regular))
                            .foregroundStyle(palette.inkMuted)
                        Text("Image preview unavailable")
                            .font(FlitTypography.rowHint)
                            .foregroundStyle(palette.inkMuted)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let nsImage, let dimensions = ClipboardFormatters.pixelDimensions(of: nsImage) {
                HStack {
                    Text(dimensions)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.inkMuted)
                    Spacer()
                }
            }
        }
        .padding(12)
    }

    private func filePreview(for payload: ClipboardItemPayload, palette: FlitPalette) -> some View {
        let urls = payload.fileURLs ?? []

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 8) {
                if urls.isEmpty {
                    Text(payload.previewTitle)
                        .font(FlitTypography.rowTitle)
                        .foregroundStyle(palette.inkPrimary)
                } else {
                    ForEach(urls, id: \.absoluteString) { url in
                        HStack(spacing: 10) {
                            FlitIconView(spec: .filePath(url.path), size: 22, tint: palette.inkSecondary)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(url.lastPathComponent)
                                    .font(FlitTypography.rowTitle)
                                    .foregroundStyle(palette.inkPrimary)
                                    .lineLimit(1)
                                Text(url.path)
                                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                                    .foregroundStyle(palette.inkMuted)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.pillLockedBg.opacity(0.6))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(palette.pillLockedBorder, lineWidth: 1)
                        }
                    }
                }
            }
            .padding(12)
        }
        .scrollIndicators(.automatic)
    }

    private func colorPreview(for payload: ClipboardItemPayload, palette: FlitPalette) -> some View {
        let raw = (payload.text ?? payload.previewTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        let swatch = Color.flitHex(raw) ?? palette.badgeBg

        return VStack(alignment: .leading, spacing: 12) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(swatch)
                .frame(maxWidth: .infinity)
                .frame(height: 112)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(palette.capsuleBorder, lineWidth: 1)
                }

            Text(raw)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.inkPrimary)
                .textSelection(.enabled)

            Spacer(minLength: 0)
        }
        .padding(14)
    }

    private func metadataFooter(for payload: ClipboardItemPayload, palette: FlitPalette) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if let appName = payload.sourceAppName, !appName.isEmpty {
                        if let appPath = ClipboardAppLookup.bundlePath(for: payload.sourceBundleID) {
                            FlitIconView(spec: .appBundle(path: appPath), size: 11, tint: palette.inkSecondary)
                        }
                        Text(appName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                        Text("·")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.inkMuted)
                    }

                    Text(ClipboardFormatters.timestampString(for: payload.copiedAt))
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                }

                Text(ClipboardFormatters.statsSummary(for: payload))
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(palette.inkMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                if let onCopyOnly {
                    let didCopy = copiedItemID == payload.id
                    PreviewActionIconButton(
                        systemImage: didCopy ? "checkmark" : "doc.on.doc",
                        helpText: "Copy without dismissing (⌘C)",
                        isHighlighted: didCopy,
                        palette: palette
                    ) {
                        onCopyOnly(payload)
                        copiedItemID = payload.id
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_100_000_000)
                            if copiedItemID == payload.id {
                                copiedItemID = nil
                            }
                        }
                    }
                }

                if let onTogglePin {
                    PreviewActionIconButton(
                        systemImage: payload.isPinned ? "pin.fill" : "pin",
                        helpText: payload.isPinned ? "Unpin clip" : "Pin clip",
                        isHighlighted: payload.isPinned,
                        palette: palette
                    ) {
                        onTogglePin(payload.id)
                    }
                }

                if let onDelete {
                    PreviewActionIconButton(
                        systemImage: "trash",
                        helpText: "Delete clip",
                        isHighlighted: false,
                        isDestructive: true,
                        palette: palette
                    ) {
                        onDelete(payload.id)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Bottom Strip & Empty State

    private func bottomStrip(palette: FlitPalette) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                keyHint(keycap: "↵", label: "Paste", palette: palette)
                Text("·")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkMuted)
                keyHint(keycap: "⌘C", label: "Copy", palette: palette)
            }

            Spacer(minLength: 8)

            PrototypeModeToggle(kind: .clipboard, mode: .rich) {
                if let onToggleMode {
                    onToggleMode()
                } else {
                    viewModel.togglePresentationMode()
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
    }

    private func keyHint(keycap: String, label: String, palette: FlitPalette) -> some View {
        HStack(spacing: 4) {
            Text(keycap)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.inkSecondary)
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

            Text(label)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(palette.inkMuted)
        }
    }

    private func emptyState(palette: FlitPalette) -> some View {
        let hasQuery = !viewModel.targetQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(spacing: 6) {
            Image(systemName: hasQuery ? "magnifyingglass" : "doc.on.clipboard")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(palette.inkMuted)
                .padding(.bottom, 2)

            Text(hasQuery ? "No matching clips" : "Clipboard history is empty")
                .font(FlitTypography.rowTitle)
                .foregroundStyle(palette.inkSecondary)

            Text(hasQuery ? "Try a different search term" : "Copy text, links, or images to see them here")
                .font(FlitTypography.rowHint)
                .foregroundStyle(palette.inkMuted)
        }
        .padding(.horizontal, 24)
    }

    private func clipboardPayload(for item: TargetItem) -> ClipboardItemPayload? {
        guard case .clipboardItem(let payload) = item.payload else { return nil }
        return payload
    }
}

// MARK: - List Row & Action Button

private struct ClipboardListRow: View {
    let item: TargetItem
    let payload: ClipboardItemPayload?
    let isSelected: Bool
    let isHovered: Bool
    let palette: FlitPalette

    private static let radius: CGFloat = 10

    var body: some View {
        HStack(spacing: 9) {
            kindBadge

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(snippetTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 2)

                    if payload?.isPinned == true {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(isSelected ? palette.inkSecondary : palette.inkMuted)
                    }
                }

                HStack(spacing: 4) {
                    if let payload {
                        Text(ClipboardFormatters.compactRelativeTime(from: payload.copiedAt))
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(palette.inkMuted)

                        if let appName = payload.sourceAppName, !appName.isEmpty {
                            Text("·")
                                .font(.system(size: 10))
                                .foregroundStyle(palette.inkMuted)
                            Text(appName)
                                .font(.system(size: 10.5, weight: .regular))
                                .foregroundStyle(isSelected ? palette.inkSecondary : palette.inkMuted)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    } else if let kindHint = item.kindHint {
                        Text(kindHint)
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(palette.inkMuted)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isSelected {
                ZStack {
                    RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                        .fill(palette.rowActiveBg)
                    BayerDitherView(style: .rowHighlight, opacity: 1.0)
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

    private var snippetTitle: String {
        let raw = payload?.previewTitle ?? item.title
        return raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder
    private var kindBadge: some View {
        let iconColor = isSelected ? palette.inkPrimary : palette.inkSecondary

        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.badgeBg.opacity(isSelected ? 0.9 : 0.7))

            if let payload {
                switch payload.kind {
                case .text:
                    Image(systemName: "doc.text")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(iconColor)
                case .url:
                    Image(systemName: "link")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(iconColor)
                case .image:
                    if let thumb = ClipboardImageCache.image(for: payload) {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 24, height: 24)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    } else {
                        Image(systemName: "photo")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(iconColor)
                    }
                case .file:
                    Image(systemName: "doc")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(iconColor)
                case .color:
                    let raw = (payload.text ?? payload.previewTitle).trimmingCharacters(in: .whitespacesAndNewlines)
                    if let swatch = Color.flitHex(raw) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(swatch)
                            .frame(width: 14, height: 14)
                            .overlay {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(palette.capsuleBorder, lineWidth: 0.5)
                            }
                    } else {
                        Image(systemName: "paintpalette")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(iconColor)
                    }
                }
            } else {
                FlitIconView(spec: item.icon, size: 13, tint: iconColor)
            }
        }
        .frame(width: 24, height: 24)
    }
}

private struct PreviewActionIconButton: View {
    let systemImage: String
    let helpText: String
    var isHighlighted: Bool = false
    var isDestructive: Bool = false
    let palette: FlitPalette
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: 24, height: 24)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered || isHighlighted ? palette.badgeBg : .clear)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isHovered || isHighlighted ? palette.badgeBorder : .clear,
                            lineWidth: 1
                        )
                }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(helpText)
    }

    private var foregroundColor: Color {
        if isDestructive && isHovered {
            return .red
        }
        if isHighlighted || isHovered {
            return palette.inkPrimary
        }
        return palette.inkMuted
    }
}

// MARK: - Formatting & Media Helpers

@MainActor
private enum ClipboardFormatters {
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    static func compactRelativeTime(from date: Date, now: Date = .now) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 45 {
            return "now"
        }
        return relativeFormatter.localizedString(for: date, relativeTo: now)
    }

    static func timestampString(for date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return timeFormatter.string(from: date)
        }
        return relativeFormatter.localizedString(for: date, relativeTo: now)
    }

    static func statsSummary(for payload: ClipboardItemPayload) -> String {
        switch payload.kind {
        case .image:
            let bytes = payload.byteCount ?? payload.imageData?.count ?? 0
            if bytes > 0 {
                return "Image · \(byteFormatter.string(fromByteCount: Int64(bytes)))"
            }
            return "Image"
        case .file:
            let count = payload.fileURLs?.count ?? 1
            return count == 1 ? "1 file" : "\(count) files"
        case .text, .url, .color:
            let content = payload.text ?? payload.url?.absoluteString ?? payload.previewTitle
            let chars = content.count
            let words = content.split { $0.isWhitespace || $0.isNewline }.count
            let bytes = payload.byteCount ?? content.utf8.count
            return "\(chars) chars · \(words) words · \(byteFormatter.string(fromByteCount: Int64(bytes)))"
        }
    }

    static func pixelDimensions(of image: NSImage) -> String? {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return "\(rep.pixelsWide) × \(rep.pixelsHigh) px"
        }
        let w = Int(image.size.width.rounded())
        let h = Int(image.size.height.rounded())
        guard w > 0, h > 0 else { return nil }
        return "\(w) × \(h)"
    }

    static func looksLikeJSON(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) else {
            return false
        }
        guard let data = trimmed.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    static func looksLikeCodeOrJSON(_ text: String) -> Bool {
        if looksLikeJSON(text) { return true }
        let codeIndicators = ["{", "}", "=>", "->", "func ", "const ", "let ", "import ", "def ", "class ", "SELECT ", "return ", "</"]
        let hits = codeIndicators.reduce(0) { count, token in
            count + (text.contains(token) ? 1 : 0)
        }
        return hits >= 2
    }
}

@MainActor
private enum ClipboardImageCache {
    private static var cache: [String: NSImage] = [:]

    static func image(for payload: ClipboardItemPayload) -> NSImage? {
        if let cached = cache[payload.id] {
            return cached
        }
        let loaded: NSImage?
        if let data = payload.imageData, let img = NSImage(data: data) {
            loaded = img
        } else if let path = payload.imagePath, let img = NSImage(contentsOfFile: path) {
            loaded = img
        } else {
            loaded = nil
        }
        if let loaded {
            if cache.count > 64 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[payload.id] = loaded
        }
        return loaded
    }
}

@MainActor
private enum ClipboardAppLookup {
    private static var cache: [String: String] = [:]

    static func bundlePath(for bundleID: String?) -> String? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if let cached = cache[bundleID] {
            return cached.isEmpty ? nil : cached
        }
        let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path ?? ""
        if cache.count > 64 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[bundleID] = path
        return path.isEmpty ? nil : path
    }
}
