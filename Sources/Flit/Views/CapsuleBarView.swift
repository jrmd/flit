import AppKit
import FlitCore
import SwiftUI

/// Renders any `FlitCore.IconSpec` crisply at the exact Elyx metric size.
public struct FlitIconView: View {
    public let spec: IconSpec
    public let size: CGFloat
    public let tint: Color

    public init(spec: IconSpec, size: CGFloat = FlitMetrics.iconMedium, tint: Color) {
        self.spec = spec
        self.size = size
        self.tint = tint
    }

    public var body: some View {
        switch spec {
        case .sfSymbol(let name, let tintHex):
            Image(systemName: name)
                .font(.system(size: max(10, size - 1), weight: .medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(tintHex.flatMap(Color.flitHex) ?? tint)
                .frame(width: size, height: size)

        case .appBundle(let path):
            let icon = FlitIconCache.shared.icon(forPath: path)
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size + 2, height: size + 2)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

        case .filePath(let path):
            let icon = FlitIconCache.shared.icon(forPath: path)
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size + 1, height: size + 1)

        case .emoji(let char):
            Text(char)
                .font(.system(size: size + 1))
                .fixedSize()
                .frame(width: size + 8, height: size + 8)

        case .badgeText(let label, let tintHex):
            Text(label)
                .font(.system(size: max(8, size * 0.58), weight: .semibold))
                .foregroundStyle(tintHex.flatMap(Color.flitHex) ?? tint)
                .lineLimit(1)
                .frame(minWidth: size, minHeight: size)

        case .imageData(let data):
            if let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size + 2, height: size + 2)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(systemName: "photo")
                    .font(.system(size: size - 2, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: size, height: size)
            }
        }
    }
}

@MainActor
private final class FlitIconCache {
    static let shared = FlitIconCache()
    private var cache: [String: NSImage] = [:]

    func icon(forPath path: String) -> NSImage {
        if let cached = cache[path] {
            return cached
        }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 32, height: 32)
        if cache.count > 256 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[path] = image
        return image
    }
}

extension Color {
    static func flitHex(_ hex: String) -> Color? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
}

/// Native AppKit single-line text field for rock-solid cursor focus in a non-activating `NSPanel`.
public struct FlitTextField: NSViewRepresentable {
    public static let actionFieldIdentifier = NSUserInterfaceItemIdentifier("flit.actionField")
    public static let targetFieldIdentifier = NSUserInterfaceItemIdentifier("flit.targetField")

    @Binding var text: String
    var placeholder: String
    var textColor: Color
    var placeholderColor: Color
    var font: NSFont
    var identifier: NSUserInterfaceItemIdentifier
    var focusRequestID: UInt64

    public init(
        text: Binding<String>,
        placeholder: String,
        textColor: Color,
        placeholderColor: Color,
        font: NSFont = .systemFont(ofSize: 14, weight: .medium),
        identifier: NSUserInterfaceItemIdentifier,
        focusRequestID: UInt64 = 0
    ) {
        self._text = text
        self.placeholder = placeholder
        self.textColor = textColor
        self.placeholderColor = placeholderColor
        self.font = font
        self.identifier = identifier
        self.focusRequestID = focusRequestID
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> NSTextField {
        let field = FlitNSTextField(frame: .zero)
        field.identifier = identifier
        field.delegate = context.coordinator
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.focusRingType = .none
        field.font = font
        field.textColor = NSColor(textColor)
        field.maximumNumberOfLines = 1
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.lineBreakMode = .byTruncatingTail
        field.stringValue = text
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor(placeholderColor),
                .font: font
            ]
        )

        context.coordinator.lastFocusRequestID = focusRequestID
        Task { @MainActor [weak field] in
            guard let field, let window = field.window, window.isVisible else { return }
            Self.focusFieldAtEnd(field, in: window)
        }
        return field
    }

    public func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self

        if nsView.stringValue != text {
            nsView.stringValue = text
            if let editor = nsView.currentEditor() {
                let end = (text as NSString).length
                editor.selectedRange = NSRange(location: end, length: 0)
            }
        }

        nsView.font = font
        nsView.textColor = NSColor(textColor)
        nsView.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor(placeholderColor),
                .font: font
            ]
        )

        if let editor = nsView.currentEditor() as? NSTextView {
            editor.insertionPointColor = NSColor(textColor)
        }

        if context.coordinator.lastFocusRequestID != focusRequestID {
            context.coordinator.lastFocusRequestID = focusRequestID
            Task { @MainActor [weak nsView] in
                guard let nsView, let window = nsView.window, window.isVisible else { return }
                Self.focusFieldAtEnd(nsView, in: window)
            }
        }
    }

    @MainActor
    private static func focusFieldAtEnd(_ field: NSTextField, in window: NSWindow) {
        if window.firstResponder !== field && (window.firstResponder as? NSTextView)?.delegate !== field {
            window.makeFirstResponder(field)
        }
        if let editor = field.currentEditor() {
            let end = (field.stringValue as NSString).length
            editor.selectedRange = NSRange(location: end, length: 0)
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FlitTextField
        var lastFocusRequestID: UInt64 = 0

        init(_ parent: FlitTextField) {
            self.parent = parent
        }

        public func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        public func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            // Suppress system beeps for keys routed by LauncherPanel's localKeyMonitor.
            switch commandSelector {
            case #selector(NSResponder.insertTab(_:)),
                 #selector(NSResponder.insertBacktab(_:)),
                 #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.cancelOperation(_:)),
                 #selector(NSResponder.moveUp(_:)),
                 #selector(NSResponder.moveDown(_:)):
                return true
            default:
                return false
            }
        }
    }
}

private final class FlitNSTextField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result, let editor = currentEditor() as? NSTextView {
            editor.insertionPointColor = textColor ?? .labelColor
            let end = (stringValue as NSString).length
            editor.selectedRange = NSRange(location: end, length: 0)
        }
        return result
    }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width = NSView.noIntrinsicMetric
        return size
    }
}

/// Exact 340×64 single-pill ↔ 500×64 dual-pill capsule matching `components/capsule-bar.elyx`.
public struct CapsuleBarView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: LauncherViewModel
    let focusRequestID: UInt64

    public init(
        viewModel: LauncherViewModel,
        focusRequestID: UInt64 = 0
    ) {
        self.viewModel = viewModel
        self.focusRequestID = focusRequestID
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)
        let isDual = viewModel.isDualPill
        let capsuleWidth = isDual ? FlitMetrics.dualCapsuleWidth : FlitMetrics.actionCapsuleWidth

        ZStack {
            if isDual, let lockedAction = viewModel.selectedAction {
                HStack(spacing: FlitMetrics.capsuleItemGap) {
                    lockedActionPill(action: lockedAction, palette: palette)
                    activeOrReadyTargetPill(action: lockedAction, palette: palette)
                        .frame(maxWidth: .infinity)
                }
            } else {
                activeActionPill(palette: palette)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(FlitMetrics.capsulePadding)
        .frame(width: capsuleWidth, height: FlitMetrics.capsuleHeight)
        .clipShape(RoundedRectangle(cornerRadius: FlitMetrics.capsuleRadius, style: .continuous))
        .background {
            ZStack {
                LiquidGlassSurface(cornerRadius: FlitMetrics.capsuleRadius)
                RoundedRectangle(cornerRadius: FlitMetrics.capsuleRadius, style: .continuous)
                    .fill(palette.capsuleBg)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: FlitMetrics.capsuleRadius, style: .continuous)
                .strokeBorder(palette.capsuleBorder, lineWidth: 1)
        }
        .overlay {
            SpecularTopHighlight(cornerRadius: FlitMetrics.capsuleRadius, color: palette.capsuleSpecular)
        }
        .shadow(
            color: palette.capsuleShadow,
            radius: 14,
            x: 0,
            y: 8
        )
        .shadow(
            color: palette.capsuleSecondaryShadow,
            radius: 3,
            x: 0,
            y: 1
        )
        .animation(.snappy(duration: 0.18, extraBounce: 0.0), value: isDual)
    }

    // MARK: - Single Active Action Pill (324×48)

    private func activeActionPill(palette: FlitPalette) -> some View {
        let matchedAction = viewModel.highlightedActionMatch?.action
        let iconSpec = matchedAction?.icon ?? .sfSymbol(name: "magnifyingglass")
        let isStandalone = matchedAction?.requiresTarget == false

        return HStack(spacing: 0) {
            HStack(spacing: FlitMetrics.gapSM) {
                FlitIconView(
                    spec: iconSpec,
                    size: FlitMetrics.iconMedium,
                    tint: viewModel.actionQuery.isEmpty ? palette.inkSecondary : palette.inkPrimary
                )

                FlitTextField(
                    text: $viewModel.actionQuery,
                    placeholder: "Action…",
                    textColor: palette.inkPrimary,
                    placeholderColor: palette.inkMuted,
                    font: .systemFont(ofSize: 14, weight: .medium),
                    identifier: FlitTextField.actionFieldIdentifier,
                    focusRequestID: focusRequestID
                )
                .frame(height: 22)

                if !viewModel.actionQuery.isEmpty,
                   let match = viewModel.highlightedActionMatch {
                    if match.action.kind == .calculator || match.action.kind == .currency || match.action.kind == .timeZone {
                        Text(match.action.title)
                            .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(palette.badgeBg)
                            }
                            .allowsHitTesting(false)
                    } else if match.action.title.lowercased() != viewModel.actionQuery.trimmingCharacters(in: .whitespaces).lowercased() {
                        Text(match.action.title)
                            .font(FlitTypography.rowHint)
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 110, alignment: .trailing)
                            .allowsHitTesting(false)
                    }
                }
            }

            Spacer(minLength: FlitMetrics.gapSM)

            if isStandalone {
                returnBadge(isReady: true, palette: palette)
            } else {
                tabHintBadge(palette: palette)
            }
        }
        .padding(.leading, FlitMetrics.pillActivePaddingLeading)
        .padding(.trailing, FlitMetrics.pillActivePaddingTrailing)
        .frame(height: FlitMetrics.pillHeight)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: FlitMetrics.pillRadius, style: .continuous)
                    .fill(palette.pillFocusBg)
                BayerDitherView(style: .pillFocus)
            }
            .clipShape(RoundedRectangle(cornerRadius: FlitMetrics.pillRadius, style: .continuous))
        }
        .overlay {
            RoundedRectangle(cornerRadius: FlitMetrics.pillRadius, style: .continuous)
                .strokeBorder(palette.pillFocusBorder, lineWidth: 1)
        }
    }

    // MARK: - Locked Left Action Pill (Dual Mode)

    private func lockedActionPill(action: FlitAction, palette: FlitPalette) -> some View {
        let hasBreadcrumb = !viewModel.breadcrumbStack.isEmpty
        let pillIcon = viewModel.currentBreadcrumbStep?.icon ?? action.icon
        let pillTitle = hasBreadcrumb ? viewModel.breadcrumbDisplayTitle : action.title

        return Button {
            if hasBreadcrumb {
                _ = viewModel.popBreadcrumbStep()
            } else {
                viewModel.unlockTargetToAction()
            }
        } label: {
            HStack(spacing: FlitMetrics.gapSM) {
                FlitIconView(
                    spec: pillIcon,
                    size: FlitMetrics.iconMedium,
                    tint: palette.inkSecondary
                )
                Text(pillTitle)
                    .font(FlitTypography.lockedPillLabel)
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: hasBreadcrumb ? 200 : nil, alignment: .leading)
            }
            .padding(.horizontal, FlitMetrics.pillLockedPaddingHorizontal)
            .frame(height: FlitMetrics.pillHeight)
            .background {
                RoundedRectangle(cornerRadius: FlitMetrics.pillRadius, style: .continuous)
                    .fill(palette.pillLockedBg)
            }
            .overlay {
                RoundedRectangle(cornerRadius: FlitMetrics.pillRadius, style: .continuous)
                    .strokeBorder(palette.pillLockedBorder, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .help(hasBreadcrumb ? "Click or press Escape to go back" : "Click or press Escape to change action")
    }

    // MARK: - Right Target Pill (Active Filtering or Ready-to-Run)

    private func activeOrReadyTargetPill(action: FlitAction, palette: FlitPalette) -> some View {
        let isReady = viewModel.isReadyBadgeHighlighted
        let activeTarget = isReady ? viewModel.selectedTarget : viewModel.highlightedTarget
        let iconSpec = activeTarget?.icon ?? action.icon
        let bgColor = isReady ? palette.pillLockedBg : palette.pillFocusBg
        let borderColor = isReady ? palette.pillLockedBorder : palette.pillFocusBorder

        return HStack(spacing: FlitMetrics.gapSM) {
            HStack(spacing: FlitMetrics.gapSM) {
                FlitIconView(
                    spec: iconSpec,
                    size: FlitMetrics.iconMedium,
                    tint: palette.inkPrimary
                )

                if isReady {
                    Text(viewModel.selectedTarget?.title ?? action.title)
                        .font(FlitTypography.activePillLabel)
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                } else {
                    FlitTextField(
                        text: $viewModel.targetQuery,
                        placeholder: viewModel.targetPlaceholder,
                        textColor: palette.inkPrimary,
                        placeholderColor: palette.inkMuted,
                        font: .systemFont(ofSize: 14, weight: .medium),
                        identifier: FlitTextField.targetFieldIdentifier,
                        focusRequestID: focusRequestID
                    )
                    .frame(height: 22)
                }
            }

            Spacer(minLength: FlitMetrics.gapSM)

            if !viewModel.activeTargetSecondaryActions.isEmpty && viewModel.state == .targetFilter {
                secondaryActionsHintBadge(palette: palette)
            }

            returnBadge(isReady: isReady, palette: palette)
        }
        .padding(.leading, FlitMetrics.pillActivePaddingLeading)
        .padding(.trailing, FlitMetrics.pillActivePaddingTrailing)
        .frame(height: FlitMetrics.pillHeight)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: FlitMetrics.pillRadius, style: .continuous)
                    .fill(bgColor)
                BayerDitherView(style: .pillFocus)
            }
            .clipShape(RoundedRectangle(cornerRadius: FlitMetrics.pillRadius, style: .continuous))
        }
        .overlay {
            RoundedRectangle(cornerRadius: FlitMetrics.pillRadius, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        }
    }

    // MARK: - Keycap Badges

    private func tabHintBadge(palette: FlitPalette) -> some View {
        Button {
            viewModel.handleTab()
        } label: {
            Image(systemName: "arrow.right.to.line")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(palette.inkSecondary)
                .frame(width: FlitMetrics.tabBadgeWidth, height: FlitMetrics.tabBadgeHeight)
                .background {
                    RoundedRectangle(cornerRadius: FlitMetrics.tabBadgeRadius, style: .continuous)
                        .fill(palette.badgeBg)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: FlitMetrics.tabBadgeRadius, style: .continuous)
                        .strokeBorder(palette.badgeBorder, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .help("Lock action (Tab)")
    }

    private func secondaryActionsHintBadge(palette: FlitPalette) -> some View {
        Button {
            viewModel.toggleSecondaryActions()
        } label: {
            Text("⌘K")
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundStyle(viewModel.isSecondaryActionsOpen ? palette.inkPrimary : palette.inkSecondary)
                .padding(.horizontal, 6)
                .frame(height: FlitMetrics.tabBadgeHeight)
                .background {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(viewModel.isSecondaryActionsOpen ? palette.badgeReadyBg : palette.badgeBg)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(viewModel.isSecondaryActionsOpen ? palette.badgeReadyBorder : palette.badgeBorder, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .help("Actions (⌘K)")
    }

    private func returnBadge(isReady: Bool, palette: FlitPalette) -> some View {
        Button {
            Task {
                await viewModel.handleReturn()
            }
        } label: {
            Image(systemName: "return")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .frame(width: FlitMetrics.returnBadgeSize, height: FlitMetrics.returnBadgeSize)
                .background {
                    Circle()
                        .fill(isReady ? palette.badgeReadyBg : palette.badgeBg)
                }
                .overlay {
                    Circle()
                        .strokeBorder(isReady ? palette.badgeReadyBorder : palette.badgeBorder, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .help(viewModel.activeWeatherReport != nil ? "Copy weather summary (Return)" : "Run (Return)")
    }
}

private extension FlitMetrics {
    static let gapSM: CGFloat = 8
}

/// Identifies the currently focused text input in the capsule bar.
public enum LauncherInputField: Hashable {
    case action
    case target
}
