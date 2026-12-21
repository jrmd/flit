import FlitCore
import SwiftUI

/// Structured Liquid Glass detail card for plugins matching `WeatherDetailView`.
/// Displays an optional icon header, scrollable Markdown body, optional metadata strip, and action footer.
public struct PluginDetailView: View {
    public static let popoverWidth: CGFloat = 540
    public static let popoverHeight: CGFloat = 340

    @Environment(\.colorScheme) private var colorScheme

    public let detail: PluginDetailSpec
    public let onExecuteAction: (PluginSecondaryAction) -> Void
    public let onBack: () -> Void

    public init(
        detail: PluginDetailSpec,
        onExecuteAction: @escaping (PluginSecondaryAction) -> Void,
        onBack: @escaping () -> Void
    ) {
        self.detail = detail
        self.onExecuteAction = onExecuteAction
        self.onBack = onBack
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                BayerDitherView(style: .pillFocus, opacity: 0.42)
                    .frame(height: 76)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0.0),
                                .init(color: .black.opacity(0.55), location: 0.65),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }

                headerRow(palette: palette)
            }

            Rectangle()
                .fill(palette.dropdownBorder)
                .frame(height: 1)

            ScrollView(.vertical) {
                PluginDetailMarkdownView(markdown: detail.markdown, palette: palette)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !detail.metadata.isEmpty {
                Rectangle()
                    .fill(palette.dropdownBorder)
                    .frame(height: 1)

                metadataStrip(palette: palette)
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
            onExecuteAction(
                PluginSecondaryAction(
                    id: "markdown-link:\(url.absoluteString)",
                    title: url.host ?? url.absoluteString,
                    kind: .openURL(url.absoluteString)
                )
            )
            return .handled
        })
    }

    // MARK: - Header

    private func headerRow(palette: FlitPalette) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if let icon = detail.icon {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.badgeBg.opacity(0.85))
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.badgeBorder, lineWidth: 1)
                    FlitIconView(spec: icon, size: 19, tint: palette.inkPrimary)
                }
                .frame(width: 38, height: 38)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(detail.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let subtitle = detail.subtitle, !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    // MARK: - Metadata Strip

    private func metadataStrip(palette: FlitPalette) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(Array(detail.metadata.enumerated()), id: \.offset) { index, row in
                    HStack(spacing: 5) {
                        Text(row.label)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(palette.inkMuted)
                        Text(row.value)
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                    }

                    if index < detail.metadata.count - 1 {
                        Rectangle()
                            .fill(palette.dropdownBorder)
                            .frame(width: 1, height: 12)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Footer

    private func footerBar(palette: FlitPalette) -> some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                HStack(spacing: 4) {
                    Text("Esc")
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

                    Text("Back")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(palette.inkMuted)
                }
            }
            .buttonStyle(.plain)
            .help("Go back (Esc)")

            Spacer(minLength: 8)

            if !detail.actions.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        ForEach(detail.actions) { action in
                            DetailActionPill(action: action, palette: palette) {
                                onExecuteAction(action)
                            }
                        }
                    }

                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(detail.actions) { action in
                                DetailActionPill(action: action, palette: palette) {
                                    onExecuteAction(action)
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .padding(.horizontal, 14)
    }
}

private struct DetailActionPill: View {
    let action: PluginSecondaryAction
    let palette: FlitPalette
    let onTap: () -> Void

    @State private var isHovered = false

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
        Button(action: onTap) {
            HStack(spacing: 5) {
                FlitIconView(
                    spec: iconSpec,
                    size: 11.5,
                    tint: isHovered ? palette.inkPrimary : palette.inkSecondary
                )

                Text(action.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isHovered ? palette.inkPrimary : palette.inkSecondary)
                    .lineLimit(1)

                if let shortcut = action.shortcut, !shortcut.isEmpty {
                    Text(shortcut)
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.inkMuted)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .fill(palette.badgeBg)
                        }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background {
                Capsule(style: .continuous)
                    .fill(isHovered ? palette.rowActiveBg : palette.badgeBg.opacity(0.8))
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(isHovered ? palette.pillFocusBorder.opacity(0.7) : palette.badgeBorder, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - Markdown Rendering

private struct PluginDetailMarkdownView: View {
    let markdown: String
    let palette: FlitPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.parseBlocks(markdown).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let text):
                    inlineText(text)
                        .font(.system(size: level == 1 ? 15.5 : (level == 2 ? 13.5 : 12.5), weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.top, level == 1 ? 2 : 5)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("•")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.inkMuted)
                        inlineText(text)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(palette.inkPrimary)
                            .lineSpacing(3)
                    }
                case .quote(let text):
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(palette.badgeBorder)
                            .frame(width: 3)
                        inlineText(text)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(palette.inkSecondary)
                            .lineSpacing(2.5)
                    }
                    .padding(.vertical, 2)
                case .code(let code):
                    ScrollView(.horizontal) {
                        Text(code)
                            .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(palette.inkPrimary)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .scrollIndicators(.hidden)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.pillLockedBg.opacity(0.65))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(palette.pillLockedBorder, lineWidth: 1)
                    }
                case .paragraph(let text):
                    inlineText(text)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(palette.inkPrimary)
                        .lineSpacing(3.5)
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
        case quote(String)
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
            } else if trimmed.hasPrefix("> ") {
                flushParagraph()
                blocks.append(.quote(String(trimmed.dropFirst(2))))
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
