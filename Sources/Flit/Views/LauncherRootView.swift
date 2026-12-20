import AppKit
import FlitCore
import SwiftUI

/// Observable visibility flag so animated Bayer dither shaders pause instantly when Flit hides
/// without tearing down the SwiftUI `NSHostingView` hierarchy.
@MainActor
@Observable
public final class FlitPanelVisibility {
    public var isVisible: Bool

    public init(isVisible: Bool = true) {
        self.isVisible = isVisible
    }
}

/// Root SwiftUI view mounted inside `LauncherPanel`.
/// Orchestrates the 4 exact Tuna/Elyx capsule states plus clean conditional mount points
/// for Wave 2 rich prototype views (`EmojiGridView`, `ClipboardPreviewView`, `PrototypeModeToggle`).
public struct LauncherRootView: View {
    @Bindable var viewModel: LauncherViewModel
    @Bindable var settings: FlitSettingsStore
    @Bindable var panelVisibility: FlitPanelVisibility
    let onClipboardTogglePin: ((String) -> Void)?
    let onClipboardDelete: ((String) -> Void)?
    let onClipboardCopyOnly: ((ClipboardItemPayload) -> Void)?
    let onContentSizeChanged: (CGSize) -> Void

    @Environment(\.colorScheme) private var systemColorScheme

    public init(
        viewModel: LauncherViewModel,
        settings: FlitSettingsStore = .shared,
        panelVisibility: FlitPanelVisibility = FlitPanelVisibility(isVisible: true),
        onClipboardTogglePin: ((String) -> Void)? = nil,
        onClipboardDelete: ((String) -> Void)? = nil,
        onClipboardCopyOnly: ((ClipboardItemPayload) -> Void)? = nil,
        onContentSizeChanged: @escaping (CGSize) -> Void
    ) {
        self.viewModel = viewModel
        self.settings = settings
        self.panelVisibility = panelVisibility
        self.onClipboardTogglePin = onClipboardTogglePin
        self.onClipboardDelete = onClipboardDelete
        self.onClipboardCopyOnly = onClipboardCopyOnly
        self.onContentSizeChanged = onContentSizeChanged
    }

    private var resolvedColorScheme: ColorScheme? {
        switch settings.appearancePreference {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }

    private var activePalette: FlitPalette {
        let effective = resolvedColorScheme ?? systemColorScheme
        return FlitPalette.forScheme(effective)
    }

    public var body: some View {
        VStack(spacing: FlitMetrics.capsuleToDropdownGap) {
            CapsuleBarView(viewModel: viewModel, focusRequestID: viewModel.focusRequestID)

            if viewModel.isDropdownVisible {
                dropdownSurface
                    .transition(
                        .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
                    )
            }

            if let feedback = viewModel.lastFeedback, !feedback.shouldDismiss {
                feedbackBanner(feedback)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, FlitMetrics.panelShadowMarginHorizontal)
        .padding(.top, FlitMetrics.panelShadowMarginTop)
        .padding(.bottom, FlitMetrics.panelShadowMarginBottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(resolvedColorScheme)
        .environment(\.flitDitherActive, panelVisibility.isVisible)
        .onAppear {
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.state) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.presentationMode) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.openPrototypeMode) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.visibleActionMatches.count) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.visibleTargetMatches.count) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.lastFeedback) { _, _ in
            reportCurrentContentSize()
        }
        .animation(.easeOut(duration: 0.14), value: viewModel.isDropdownVisible)
        .animation(.easeOut(duration: 0.14), value: viewModel.effectivePresentationMode)
        .animation(.easeOut(duration: 0.14), value: viewModel.openPrototypeMode)
    }

    @ViewBuilder
    private var dropdownSurface: some View {
        switch viewModel.state {
        case .actionMatches:
            let rows = viewModel.visibleActionMatches.map(CompactDropdownRow.from(actionMatch:))
            CompactDropdownView(
                width: FlitMetrics.actionDropdownWidth,
                rows: rows,
                selectedIndex: viewModel.selectedIndex
            ) { index in
                let matches = viewModel.visibleActionMatches
                guard matches.indices.contains(index) else { return }
                let match = matches[index]
                if match.action.requiresTarget {
                    viewModel.selectAction(match)
                } else {
                    Task { await viewModel.executeAction(match.action, target: nil) }
                }
            }

        case .targetFilter:
            let rows = viewModel.visibleTargetMatches.map(CompactDropdownRow.from(target:))
            VStack(spacing: 6) {
                if viewModel.isOpenActionActive {
                    switch viewModel.openPrototypeMode {
                    case .expandedList:
                        OpenExpandedListView(
                            viewModel: viewModel,
                            onSelectItem: { item in
                                viewModel.selectTarget(item, executeImmediately: true)
                            },
                            onCycleMode: {
                                viewModel.cycleOpenPrototypeMode()
                            }
                        )
                    case .appGrid:
                        OpenAppGridView(
                            viewModel: viewModel,
                            onSelectItem: { item in
                                viewModel.selectTarget(item, executeImmediately: true)
                            },
                            onCycleMode: {
                                viewModel.cycleOpenPrototypeMode()
                            }
                        )
                    case .smartCompact:
                        CompactDropdownView(
                            width: FlitMetrics.targetDropdownWidth,
                            rows: rows,
                            selectedIndex: viewModel.selectedIndex
                        ) { index in
                            let items = viewModel.visibleTargetMatches
                            guard items.indices.contains(index) else { return }
                            viewModel.selectTarget(items[index], executeImmediately: false)
                        }

                        OpenPrototypeToggle(
                            mode: .smartCompact,
                            onSelectMode: { newMode in
                                viewModel.setOpenPrototypeMode(newMode)
                            },
                            onCycle: {
                                viewModel.cycleOpenPrototypeMode()
                            }
                        )
                    }
                } else if let prototypeKind = viewModel.activePrototypeKind,
                          viewModel.effectivePresentationMode == .rich {
                    // Rich views already embed PrototypeModeToggle in their footer.
                    richPrototypeMount(kind: prototypeKind)
                } else {
                    CompactDropdownView(
                        width: FlitMetrics.targetDropdownWidth,
                        rows: rows,
                        selectedIndex: viewModel.selectedIndex
                    ) { index in
                        let items = viewModel.visibleTargetMatches
                        guard items.indices.contains(index) else { return }
                        viewModel.selectTarget(items[index], executeImmediately: false)
                    }

                    if let prototypeKind = viewModel.activePrototypeKind {
                        PrototypeModeToggle(
                            kind: prototypeKind,
                            mode: .compact
                        ) {
                            viewModel.togglePresentationMode()
                        }
                    }
                }
            }

        case .idleAction, .readyToRun:
            EmptyView()
        }
    }

    /// Mount point for `EmojiGridView` and `ClipboardPreviewView` (Wave 2 `ui-prototypes`).
    @ViewBuilder
    private func richPrototypeMount(kind: PrototypeKind) -> some View {
        switch kind {
        case .emoji:
            EmojiGridView(
                viewModel: viewModel,
                onSelectEmoji: { item in
                    viewModel.selectTarget(item, executeImmediately: true)
                },
                onToggleMode: {
                    viewModel.togglePresentationMode()
                }
            )
        case .clipboard:
            ClipboardPreviewView(
                viewModel: viewModel,
                onTogglePin: onClipboardTogglePin,
                onDelete: onClipboardDelete,
                onCopyOnly: onClipboardCopyOnly,
                onSelectItem: { item in
                    viewModel.selectTarget(item, executeImmediately: true)
                },
                onToggleMode: {
                    viewModel.togglePresentationMode()
                }
            )
        }
    }

    private func feedbackBanner(_ feedback: ExecutionFeedback) -> some View {
        let palette = activePalette
        let iconName: String = switch feedback.kind {
        case .success: "checkmark.circle.fill"
        case .copiedFallback: "doc.on.clipboard"
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }

        return HStack(spacing: 6) {
            Image(systemName: iconName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(feedback.kind == .error ? Color.red : palette.inkPrimary)
            Text(feedback.message)
                .font(FlitTypography.rowHint)
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: viewModel.isDualPill ? FlitMetrics.dualCapsuleWidth : FlitMetrics.actionCapsuleWidth)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.dropdownBg)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.dropdownBorder, lineWidth: 1)
        }
    }

    private func reportCurrentContentSize() {
        var width: CGFloat
        var height = FlitMetrics.capsuleHeight

        if viewModel.isDualPill {
            width = FlitMetrics.dualCapsuleWidth
        } else {
            width = FlitMetrics.actionCapsuleWidth
        }

        if viewModel.state == .actionMatches {
            let count = max(1, min(FlitMetrics.maxCompactRows, viewModel.visibleActionMatches.count))
            let dropdownHeight = FlitMetrics.dropdownPadding * 2
                + CGFloat(count) * FlitMetrics.rowHeight
                + CGFloat(max(0, count - 1)) * FlitMetrics.dropdownRowGap
                + 2
            height += FlitMetrics.capsuleToDropdownGap + dropdownHeight
        } else if viewModel.state == .targetFilter {
            if viewModel.isOpenActionActive {
                switch viewModel.openPrototypeMode {
                case .expandedList:
                    width = max(width, OpenExpandedListView.popoverWidth)
                    height += FlitMetrics.capsuleToDropdownGap + OpenExpandedListView.popoverHeight
                case .appGrid:
                    width = max(width, OpenAppGridView.popoverWidth)
                    height += FlitMetrics.capsuleToDropdownGap + OpenAppGridView.popoverHeight
                case .smartCompact:
                    let count = max(1, min(FlitMetrics.maxCompactRows, viewModel.visibleTargetMatches.count))
                    let dropdownHeight = FlitMetrics.dropdownPadding * 2
                        + CGFloat(count) * FlitMetrics.rowHeight
                        + CGFloat(max(0, count - 1)) * FlitMetrics.dropdownRowGap
                        + 2
                    height += FlitMetrics.capsuleToDropdownGap + dropdownHeight + 34
                }
            } else if let prototypeKind = viewModel.activePrototypeKind,
                      viewModel.effectivePresentationMode == .rich {
                switch prototypeKind {
                case .emoji:
                    width = max(width, EmojiGridView.popoverWidth)
                    height += FlitMetrics.capsuleToDropdownGap + EmojiGridView.popoverHeight
                case .clipboard:
                    width = max(width, ClipboardPreviewView.popoverWidth)
                    height += FlitMetrics.capsuleToDropdownGap + ClipboardPreviewView.popoverHeight
                }
            } else {
                let count = max(1, min(FlitMetrics.maxCompactRows, viewModel.visibleTargetMatches.count))
                let dropdownHeight = FlitMetrics.dropdownPadding * 2
                    + CGFloat(count) * FlitMetrics.rowHeight
                    + CGFloat(max(0, count - 1)) * FlitMetrics.dropdownRowGap
                    + 2
                height += FlitMetrics.capsuleToDropdownGap + dropdownHeight
                if viewModel.activePrototypeKind != nil {
                    height += 34
                }
            }
        }

        if let feedback = viewModel.lastFeedback, !feedback.shouldDismiss {
            height += 38
        }

        onContentSizeChanged(CGSize(width: width, height: height))
    }
}
