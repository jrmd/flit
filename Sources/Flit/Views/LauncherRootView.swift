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

    private var visibleFeedbackBanner: ExecutionFeedback? {
        guard viewModel.activeWeatherReport == nil,
              viewModel.activePluginDetail == nil,
              viewModel.activePluginForm == nil,
              let feedback = viewModel.lastFeedback,
              !feedback.shouldDismiss,
              feedback.weatherReport == nil,
              feedback.pluginDetail == nil,
              feedback.pluginForm == nil,
              feedback.pluginPushStep == nil,
              !feedback.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        return feedback
    }

    private var hasSecondaryPopoverOverlay: Bool {
        viewModel.isSecondaryActionsOpen && !viewModel.secondaryActions.isEmpty
    }

    private var secondaryPopoverBottomPadding: CGFloat {
        if viewModel.activePluginDetail != nil || viewModel.activeTargetUsesPreviewSplit {
            return 44
        }
        return 8
    }

    public var body: some View {
        VStack(spacing: FlitMetrics.capsuleToDropdownGap) {
            CapsuleBarView(viewModel: viewModel, focusRequestID: viewModel.focusRequestID)

            if let form = viewModel.activePluginForm {
                PluginFormView(
                    form: form,
                    onSubmit: { values in
                        Task { await viewModel.submitPluginForm(values: values) }
                    },
                    onCancel: {
                        viewModel.handleEscape()
                    }
                )
                .transition(
                    .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
                )
            } else if let detail = viewModel.activePluginDetail {
                PluginDetailView(
                    detail: detail,
                    onExecuteAction: { secondary in
                        Task { await viewModel.executeSecondaryAction(secondary) }
                    },
                    onBack: {
                        viewModel.handleEscape()
                    }
                )
                .overlay(alignment: .bottomTrailing) {
                    secondaryActionsOverlay
                }
                .transition(
                    .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
                )
            } else if let report = viewModel.activeWeatherReport {
                WeatherDetailView(
                    report: report,
                    temperatureUnit: viewModel.temperatureUnit,
                    onToggleUnit: {
                        viewModel.toggleTemperatureUnit()
                    },
                    onCopySummary: {
                        Task { await viewModel.copyActiveWeatherSummary() }
                    },
                    onBack: {
                        viewModel.handleEscape()
                    }
                )
                .transition(
                    .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
                )
            } else if viewModel.isExecuting && viewModel.selectedAction?.kind == .weather {
                weatherLoadingPill
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if viewModel.isDropdownVisible {
                dropdownSurface
                    .overlay(alignment: .bottomTrailing) {
                        secondaryActionsOverlay
                    }
                    .transition(
                        .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
                    )
            }

            if let feedback = visibleFeedbackBanner {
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
        .onChange(of: viewModel.visibleActionMatches.count) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.visibleTargetMatches.count) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.lastFeedback) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.activeWeatherReport) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.activePluginDetail) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.activePluginForm) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.breadcrumbStack.count) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.isSecondaryActionsOpen) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.activeTargetUsesPreviewSplit) { _, _ in
            reportCurrentContentSize()
        }
        .onChange(of: viewModel.isExecuting) { _, _ in
            reportCurrentContentSize()
        }
        .animation(.easeOut(duration: 0.14), value: viewModel.isDropdownVisible)
        .animation(.easeOut(duration: 0.14), value: viewModel.effectivePresentationMode)
        .animation(.easeOut(duration: 0.14), value: viewModel.activeWeatherReport != nil)
        .animation(.easeOut(duration: 0.14), value: viewModel.activePluginDetail != nil)
        .animation(.easeOut(duration: 0.14), value: viewModel.activePluginForm != nil)
        .animation(.easeOut(duration: 0.12), value: viewModel.isSecondaryActionsOpen)
    }

    @ViewBuilder
    private var secondaryActionsOverlay: some View {
        if hasSecondaryPopoverOverlay {
            PluginSecondaryActionsPopover(
                actions: viewModel.secondaryActions,
                selectedIndex: viewModel.secondaryActionIndex
            ) { secondary in
                Task { await viewModel.executeSecondaryAction(secondary) }
            }
            .padding(.trailing, 10)
            .padding(.bottom, secondaryPopoverBottomPadding)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
        }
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
            if viewModel.activeTargetUsesPreviewSplit {
                PluginPreviewSplitView(
                    items: viewModel.visibleTargetMatches,
                    selectedIndex: viewModel.selectedIndex,
                    hasSecondaryActions: !viewModel.activeTargetSecondaryActions.isEmpty,
                    onSelectIndex: { index in
                        let items = viewModel.visibleTargetMatches
                        guard items.indices.contains(index) else { return }
                        if index == viewModel.selectedIndex {
                            viewModel.selectTarget(items[index], executeImmediately: true)
                        } else {
                            if viewModel.isSecondaryActionsOpen {
                                viewModel.toggleSecondaryActions()
                            }
                            viewModel.moveSelection(by: index - viewModel.selectedIndex)
                        }
                    },
                    onToggleActions: {
                        viewModel.toggleSecondaryActions()
                    },
                    onOpenURL: { url in
                        let secondary = PluginSecondaryAction(
                            id: "preview-link:\(url.absoluteString)",
                            title: url.host ?? url.absoluteString,
                            kind: .openURL(url.absoluteString)
                        )
                        Task { await viewModel.executeSecondaryAction(secondary) }
                    }
                )
            } else if let prototypeKind = viewModel.activePrototypeKind,
                      viewModel.effectivePresentationMode == .rich {
                // Rich views embed PrototypeModeToggle inside their docked footer.
                richPrototypeMount(kind: prototypeKind)
            } else {
                CompactDropdownView(
                    width: FlitMetrics.targetDropdownWidth,
                    rows: rows,
                    selectedIndex: viewModel.selectedIndex
                ) { index in
                    let items = viewModel.visibleTargetMatches
                    guard items.indices.contains(index) else { return }
                    let executeImmediately = viewModel.selectedAction?.kind == .weather
                        || viewModel.selectedAction?.kind == .plugin
                    viewModel.selectTarget(items[index], executeImmediately: executeImmediately)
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

    private var weatherLoadingPill: some View {
        let palette = activePalette
        return HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Fetching weather…")
                .font(FlitTypography.rowTitle)
                .foregroundStyle(palette.inkSecondary)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background {
            ZStack {
                LiquidGlassSurface(cornerRadius: 18)
                Capsule(style: .continuous)
                    .fill(palette.dropdownBg)
            }
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(palette.dropdownBorder, lineWidth: 1)
        }
        .shadow(
            color: palette.capsuleShadow,
            radius: 10,
            x: 0,
            y: 4
        )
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

        if let form = viewModel.activePluginForm {
            width = max(width, PluginFormView.popoverWidth)
            height += FlitMetrics.capsuleToDropdownGap + PluginFormView.preferredHeight(for: form)
        } else if viewModel.activePluginDetail != nil {
            width = max(width, PluginDetailView.popoverWidth)
            height += FlitMetrics.capsuleToDropdownGap + PluginDetailView.popoverHeight
        } else if viewModel.activeWeatherReport != nil {
            width = max(width, WeatherDetailView.popoverWidth)
            height += FlitMetrics.capsuleToDropdownGap + WeatherDetailView.popoverHeight
        } else if viewModel.isExecuting && viewModel.selectedAction?.kind == .weather {
            height += FlitMetrics.capsuleToDropdownGap + 36
        } else if viewModel.state == .actionMatches {
            let count = max(1, min(FlitMetrics.maxCompactRows, viewModel.visibleActionMatches.count))
            let dropdownHeight = FlitMetrics.dropdownPadding * 2
                + CGFloat(count) * FlitMetrics.rowHeight
                + CGFloat(max(0, count - 1)) * FlitMetrics.dropdownRowGap
                + 2
            height += FlitMetrics.capsuleToDropdownGap + dropdownHeight
        } else if viewModel.state == .targetFilter {
            if viewModel.activeTargetUsesPreviewSplit {
                width = max(width, PluginPreviewSplitView.popoverWidth)
                height += FlitMetrics.capsuleToDropdownGap + PluginPreviewSplitView.popoverHeight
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
            }
        }

        if visibleFeedbackBanner != nil {
            height += 38
        }

        onContentSizeChanged(CGSize(width: width, height: height))
    }
}
