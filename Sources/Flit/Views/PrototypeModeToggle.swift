import FlitCore
import SwiftUI

/// Compact pill control displaying the active prototype presentation mode
/// (`Compact` vs `Grid` for Emoji, `Compact` vs `Preview` for Clipboard) plus a tiny `⌘G` keycap.
public struct PrototypeModeToggle: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    public let kind: PrototypeKind
    public let mode: PrototypePresentationMode
    public let onToggle: () -> Void

    public init(
        kind: PrototypeKind,
        mode: PrototypePresentationMode,
        onToggle: @escaping () -> Void
    ) {
        self.kind = kind
        self.mode = mode
        self.onToggle = onToggle
    }

    private var richLabel: String {
        switch kind {
        case .emoji: "Grid"
        case .clipboard: "Preview"
        }
    }

    private var richIcon: String {
        switch kind {
        case .emoji: "square.grid.3x2"
        case .clipboard: "sidebar.right"
        }
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)

        Button(action: onToggle) {
            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    segment(
                        label: "Compact",
                        systemImage: "list.bullet",
                        isSelected: mode == .compact,
                        palette: palette
                    )
                    segment(
                        label: richLabel,
                        systemImage: richIcon,
                        isSelected: mode == .rich,
                        palette: palette
                    )
                }
                .padding(2)
                .background {
                    Capsule(style: .continuous)
                        .fill(palette.badgeBg.opacity(0.65))
                }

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
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help("Switch between Compact and \(richLabel) view (⌘G)")
        .accessibilityLabel("Presentation mode: \(mode == .compact ? "Compact" : richLabel). Press Command G to toggle.")
    }

    @ViewBuilder
    private func segment(
        label: String,
        systemImage: String,
        isSelected: Bool,
        palette: FlitPalette
    ) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: isSelected ? .semibold : .medium))
            Text(label)
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
        }
        .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkMuted)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background {
            if isSelected {
                ZStack {
                    Capsule(style: .continuous)
                        .fill(palette.rowActiveBg)
                    BayerDitherView(style: .segment, opacity: 0.95)
                }
                .clipShape(Capsule(style: .continuous))
            }
        }
        .overlay {
            if isSelected {
                Capsule(style: .continuous)
                    .strokeBorder(palette.rowActiveBorder, lineWidth: 1)
            }
        }
    }
}
