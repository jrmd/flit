import AppKit
import FlitCore
import SwiftUI

/// Rich 2-pane split Liquid Glass preview popover for plugin items with `PluginPreviewSpec`.
/// Left pane lists `TargetItem` rows; right pane renders Markdown, code, plain text, images, or key-value tables.
public struct PluginPreviewSplitView: View {
    public static let popoverWidth: CGFloat = 560
    public static let popoverHeight: CGFloat = 340
    public static let listPaneWidth: CGFloat = 230

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredID: String?

    public let items: [TargetItem]
    public let selectedIndex: Int
    public let hasSecondaryActions: Bool
    public let onSelectIndex: (Int) -> Void
    public let onToggleActions: (() -> Void)?
    public let onOpenURL: ((URL) -> Void)?

    public init(
        items: [TargetItem],
        selectedIndex: Int,
        hasSecondaryActions: Bool,
        onSelectIndex: @escaping (Int) -> Void,
        onToggleActions: (() -> Void)? = nil,
        onOpenURL: ((URL) -> Void)? = nil
    ) {
        self.items = items
        self.selectedIndex = selectedIndex
        self.hasSecondaryActions = hasSecondaryActions
        self.onSelectIndex = onSelectIndex
        self.onToggleActions = onToggleActions
        self.onOpenURL = onOpenURL
    }

    private var clampedSelectedIndex: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(0, selectedIndex), items.count - 1)
    }

    private var activeItem: TargetItem? {
        guard items.indices.contains(clampedSelectedIndex) else { return nil }
        return items[clampedSelectedIndex]
    }

    private var activePayload: PluginItemPayload? {
        guard let activeItem, case .pluginItem(let payload) = activeItem.payload else {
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

            footerBar(palette: palette)
                .frame(height: 38)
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
        .environment(\.openURL, OpenURLAction { url in
            if let onOpenURL {
                onOpenURL(url)
                return .handled
            }
            return .discarded
        })
    }

    // MARK: - Left Pane

    private func leftListPane(palette: FlitPalette) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let isSelected = index == clampedSelectedIndex
                        let isHovered = hoveredID == item.id

                        PluginPreviewListRow(
                            item: item,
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
                            onSelectIndex(index)
                        }
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.hidden)
            .onChange(of: selectedIndex) { _, _ in
                guard let target = activeItem else { return }
                withAnimation(.easeOut(duration: 0.10)) {
                    proxy.scrollTo(target.id)
                }
            }
            .onAppear {
                if let target = activeItem {
                    proxy.scrollTo(target.id)
                }
            }
        }
    }

    // MARK: - Right Pane

    @ViewBuilder
    private func rightPreviewPane(palette: FlitPalette) -> some View {
        if let preview = activePayload?.preview {
            VStack(spacing: 0) {
                if hasHeader(for: preview) {
                    previewHeader(for: preview, palette: palette)

                    Rectangle()
                        .fill(palette.dropdownBorder.opacity(0.65))
                        .frame(height: 1)
                }

                previewBody(for: preview, palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                if preview.type != .keyValue, !preview.metadata.isEmpty {
                    Rectangle()
                        .fill(palette.dropdownBorder)
                        .frame(height: 1)

                    metadataStrip(rows: preview.metadata, palette: palette)
                }
            }
        } else if let item = activeItem {
            itemFallbackPreview(item: item, palette: palette)
        } else {
            emptyState(palette: palette)
        }
    }

    private func hasHeader(for preview: PluginPreviewSpec) -> Bool {
        let hasTitle = !(preview.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasLang = preview.type == .code && !(preview.language?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasTitle || hasLang
    }

    private func previewHeader(for preview: PluginPreviewSpec, palette: FlitPalette) -> some View {
        HStack(spacing: 8) {
            if let title = preview.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 6)

            if preview.type == .code,
               let language = preview.language,
               !language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(language.uppercased())
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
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
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private func previewBody(for preview: PluginPreviewSpec, palette: FlitPalette) -> some View {
        switch preview.type {
        case .markdown:
            ScrollView(.vertical) {
                PluginPreviewMarkdownView(markdown: preview.content, palette: palette)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .scrollIndicators(.hidden)

        case .code:
            codePreview(content: preview.content, palette: palette)

        case .text:
            ScrollView(.vertical) {
                Text(preview.content)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(palette.inkPrimary)
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .scrollIndicators(.hidden)

        case .imagePath:
            imagePreview(path: preview.content, palette: palette)

        case .keyValue:
            keyValuePreview(preview: preview, palette: palette)
        }
    }

    private func codePreview(content: String, palette: FlitPalette) -> some View {
        VStack(spacing: 0) {
            ScrollView([.vertical, .horizontal]) {
                Text(content)
                    .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(12)
            }
            .scrollIndicators(.hidden)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(palette.pillLockedBg.opacity(0.65))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(palette.pillLockedBorder, lineWidth: 1)
            }
        }
        .padding(12)
    }

    private func imagePreview(path: String, palette: FlitPalette) -> some View {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let nsImage: NSImage?
        if trimmed.isEmpty {
            nsImage = nil
        } else {
            let expandedPath = (trimmed as NSString).expandingTildeInPath
            nsImage = NSImage(contentsOfFile: expandedPath)
        }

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
                        if !path.isEmpty {
                            Text((path as NSString).lastPathComponent)
                                .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                                .foregroundStyle(palette.inkMuted.opacity(0.8))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .padding(12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let nsImage, let dimensions = Self.pixelDimensions(of: nsImage) {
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

    private func keyValuePreview(preview: PluginPreviewSpec, palette: FlitPalette) -> some View {
        let rows: [PluginMetadataRow] = if !preview.metadata.isEmpty {
            preview.metadata
        } else {
            Self.parseKeyValueLines(preview.content)
        }

        return ScrollView(.vertical) {
            VStack(spacing: 0) {
                if rows.isEmpty {
                    Text(preview.content)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(palette.inkSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(row.label)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(palette.inkMuted)
                                    .frame(width: 96, alignment: .leading)
                                    .lineLimit(2)

                                Text(row.value)
                                    .font(.system(size: 12, weight: .regular))
                                    .foregroundStyle(palette.inkPrimary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)

                            if index < rows.count - 1 {
                                Rectangle()
                                    .fill(palette.dropdownBorder.opacity(0.6))
                                    .frame(height: 1)
                                    .padding(.horizontal, 12)
                            }
                        }
                    }
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(palette.pillLockedBg.opacity(0.55))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.pillLockedBorder, lineWidth: 1)
                    }
                    .padding(12)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func metadataStrip(rows: [PluginMetadataRow], palette: FlitPalette) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    HStack(spacing: 4) {
                        Text(row.label)
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(palette.inkMuted)
                        Text(row.value)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                    }

                    if index < rows.count - 1 {
                        Text("·")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.inkMuted.opacity(0.6))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .scrollIndicators(.hidden)
    }

    private func itemFallbackPreview(item: TargetItem, palette: FlitPalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(palette.badgeBg)
                    FlitIconView(spec: item.icon, size: 18, tint: palette.inkPrimary)
                }
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(2)

                    if let kindHint = item.kindHint, !kindHint.isEmpty {
                        Text(kindHint)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(palette.inkMuted)
                    }
                }
            }

            if let subtitle = item.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(palette.inkSecondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Footer & Empty State

    private func footerBar(palette: FlitPalette) -> some View {
        HStack(spacing: 8) {
            keyHint(keycap: "⏎", label: "Open", palette: palette)

            if hasSecondaryActions {
                Text("·")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkMuted)

                if let onToggleActions {
                    Button(action: onToggleActions) {
                        keyHint(keycap: "⌘K", label: "Actions", palette: palette)
                    }
                    .buttonStyle(.plain)
                    .help("Show actions (⌘K)")
                } else {
                    keyHint(keycap: "⌘K", label: "Actions", palette: palette)
                }
            }

            Spacer(minLength: 8)

            keyHint(keycap: "Esc", label: "Back", palette: palette)
        }
        .padding(.horizontal, 14)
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
        VStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(palette.inkMuted)
                .padding(.bottom, 2)

            Text("No matching items")
                .font(FlitTypography.rowTitle)
                .foregroundStyle(palette.inkSecondary)

            Text("Try a different search term")
                .font(FlitTypography.rowHint)
                .foregroundStyle(palette.inkMuted)
        }
        .padding(.horizontal, 24)
    }

    // MARK: - Helpers

    private static func pixelDimensions(of image: NSImage) -> String? {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return "\(rep.pixelsWide) × \(rep.pixelsHigh) px"
        }
        let w = Int(image.size.width.rounded())
        let h = Int(image.size.height.rounded())
        guard w > 0, h > 0 else { return nil }
        return "\(w) × \(h)"
    }

    private static func parseKeyValueLines(_ text: String) -> [PluginMetadataRow] {
        text
            .split(whereSeparator: \.isNewline)
            .compactMap { line in
                guard let idx = line.firstIndex(of: ":") else { return nil }
                let key = line[..<idx].trimmingCharacters(in: .whitespaces)
                let val = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty else { return nil }
                return PluginMetadataRow(label: key, value: val)
            }
    }
}

// MARK: - Left List Row

private struct PluginPreviewListRow: View {
    let item: TargetItem
    let isSelected: Bool
    let isHovered: Bool
    let palette: FlitPalette

    private static let radius: CGFloat = 10

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(palette.badgeBg.opacity(isSelected ? 0.9 : 0.65))
                FlitIconView(
                    spec: item.icon,
                    size: 13,
                    tint: isSelected ? palette.inkPrimary : palette.inkSecondary
                )
            }
            .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let secondary = secondaryText, !secondary.isEmpty {
                    Text(secondary)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(isSelected ? palette.inkSecondary : palette.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 0)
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

    private var secondaryText: String? {
        if let subtitle = item.subtitle, !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return subtitle
        }
        return item.kindHint
    }
}

// MARK: - Lightweight Markdown Renderer

private struct PluginPreviewMarkdownView: View {
    let markdown: String
    let palette: FlitPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(Self.parseBlocks(markdown).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let text):
                    inlineText(text)
                        .font(.system(size: level == 1 ? 15 : (level == 2 ? 13.5 : 12.5), weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.top, level == 1 ? 2 : 4)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("•")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.inkMuted)
                        inlineText(text)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(palette.inkPrimary)
                            .lineSpacing(2.5)
                    }
                case .code(let code):
                    ScrollView(.horizontal) {
                        Text(code)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundStyle(palette.inkPrimary)
                            .lineSpacing(2.5)
                            .textSelection(.enabled)
                            .padding(9)
                    }
                    .scrollIndicators(.hidden)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(palette.pillLockedBg.opacity(0.65))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(palette.pillLockedBorder, lineWidth: 1)
                    }
                case .paragraph(let text):
                    inlineText(text)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(palette.inkPrimary)
                        .lineSpacing(3)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inlineText(_ raw: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            let sanitized = attributed.transformingAttributes(\.link) { attr in
                if let url = attr.value, !PluginCapabilityGuard.isAllowedURLOpenURL(url) {
                    attr.value = nil
                }
            }
            return Text(sanitized)
        }
        return Text(raw)
    }

    private enum Block {
        case heading(Int, String)
        case bullet(String)
        case code(String)
        case paragraph(String)
    }

    private static func parseBlocks(_ raw: String) -> [Block] {
        let lines = raw.components(separatedBy: .newlines)
        var blocks: [Block] = []
        var paragraphLines: [String] = []
        var codeLines: [String] = []
        var inCodeFence = false

        func flushParagraph() {
            let joined = paragraphLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.paragraph(joined))
            }
            paragraphLines.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeFence {
                    blocks.append(.code(codeLines.joined(separator: "\n")))
                    codeLines.removeAll()
                    inCodeFence = false
                } else {
                    flushParagraph()
                    inCodeFence = true
                }
                continue
            }

            if inCodeFence {
                codeLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if trimmed.hasPrefix("### ") {
                flushParagraph()
                blocks.append(.heading(3, String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                flushParagraph()
                blocks.append(.heading(2, String(trimmed.dropFirst(3))))
            } else if trimmed.hasPrefix("# ") {
                flushParagraph()
                blocks.append(.heading(1, String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushParagraph()
                blocks.append(.bullet(String(trimmed.dropFirst(2))))
            } else {
                paragraphLines.append(line)
            }
        }

        if inCodeFence, !codeLines.isEmpty {
            blocks.append(.code(codeLines.joined(separator: "\n")))
        } else {
            flushParagraph()
        }

        return blocks
    }
}
