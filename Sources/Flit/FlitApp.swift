import AppKit
import Carbon.HIToolbox
import FlitCore
import SwiftUI

/// Menu-bar-only SwiftUI entry point for Flit (`LSUIElement = true`).
@main
struct FlitApp: App {
    @NSApplicationDelegateAdaptor(FlitAppDelegate.self) private var appDelegate
    @State private var settings = FlitSettingsStore.shared

    var body: some Scene {
        MenuBarExtra {
            FlitMenuBarContent(
                controller: appDelegate.controller,
                settings: settings
            )
        } label: {
            FlitMenuBarLabel(controller: appDelegate.controller, settings: settings)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(settings: settings)
        }
    }
}

/// Native macOS Preferences window controller using top `NSToolbar` `.preference` tabs
/// so opening Settings always fronts cleanly in an `LSUIElement` accessory app.
@MainActor
final class SettingsWindowController: NSObject, NSToolbarDelegate, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private let toolbarIdentifier = NSToolbar.Identifier("com.flit.settings.toolbar")
    private let navigationState = FlitSettingsNavigationState()
    private let fixedContentWidth: CGFloat = 580

    private var window: NSWindow?
    private var controllerRef: FlitLauncherController?

    func configure(controller: FlitLauncherController) {
        self.controllerRef = controller
    }

    func updateAppearance(_ preference: AppearancePreference) {
        guard let window else { return }
        switch preference {
        case .system:
            window.appearance = nil
        case .dark:
            window.appearance = NSAppearance(named: .darkAqua)
        case .light:
            window.appearance = NSAppearance(named: .aqua)
        }
    }

    func selectTab(_ tab: FlitSettingsTab, animated: Bool = true) {
        navigationState.selectedTab = tab
        guard let window else { return }
        window.title = tab.title
        window.toolbar?.selectedItemIdentifier = tab.toolbarIdentifier
        resizeWindow(window, toContentHeight: tab.preferredContentHeight, animated: animated)
    }

    func show(settings: FlitSettingsStore = .shared, tab: FlitSettingsTab? = nil) {
        if let tab {
            navigationState.selectedTab = tab
        }

        if let existing = window {
            updateAppearance(settings.appearancePreference)
            existing.title = navigationState.selectedTab.title
            existing.toolbar?.selectedItemIdentifier = navigationState.selectedTab.toolbarIdentifier
            resizeWindow(existing, toContentHeight: navigationState.selectedTab.preferredContentHeight, animated: false)
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            existing.orderFrontRegardless()
            return
        }

        let loadStats: (@Sendable () async -> FlitSettingsStats)?
        let onRebuildIndex: (@Sendable () async -> Int)?
        let onClearUnpinnedClipboard: (@MainActor () -> Void)?
        let onOpenLauncher: (@MainActor () -> Void)?

        if let ctrl = controllerRef {
            let appIndex = ctrl.appIndex
            let clipboardStore = ctrl.clipboardStore
            let caffeinate = ctrl.caffeinate
            loadStats = { @Sendable in
                let appCount = await appIndex.indexedApps().count
                let payloads = clipboardStore.allPayloads()
                let pinnedCount = payloads.filter(\.isPinned).count
                let caff = await caffeinate.status()
                return FlitSettingsStats(
                    indexedAppCount: appCount,
                    clipboardItemCount: payloads.count,
                    clipboardPinnedCount: pinnedCount,
                    caffeinateStatus: caff
                )
            }
            onRebuildIndex = { @Sendable in
                await appIndex.refreshIndex()
                return await appIndex.indexedApps().count
            }
            onClearUnpinnedClipboard = { @MainActor in
                ctrl.clipboardStore.clearUnpinned()
                Task { await ctrl.viewModel.reloadTargetsNow() }
            }
            onOpenLauncher = { @MainActor in
                ctrl.showPanel()
            }
        } else {
            loadStats = nil
            onRebuildIndex = nil
            onClearUnpinnedClipboard = nil
            onOpenLauncher = nil
        }

        let rootView = SettingsView(
            settings: settings,
            navigationState: navigationState,
            useExternalToolbar: true,
            loadStats: loadStats,
            onRebuildIndex: onRebuildIndex,
            onClearUnpinnedClipboard: onClearUnpinnedClipboard,
            onOpenLauncher: onOpenLauncher
        )

        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = []

        let initialHeight = navigationState.selectedTab.preferredContentHeight
        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: fixedContentWidth, height: initialHeight),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = navigationState.selectedTab.title
        newWindow.toolbarStyle = .preference
        newWindow.contentViewController = hostingController
        newWindow.setContentSize(NSSize(width: fixedContentWidth, height: initialHeight))
        newWindow.isReleasedWhenClosed = false
        newWindow.center()
        newWindow.delegate = self

        let toolbar = NSToolbar(identifier: toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.selectedItemIdentifier = navigationState.selectedTab.toolbarIdentifier
        newWindow.toolbar = toolbar

        self.window = newWindow

        updateAppearance(settings.appearancePreference)
        NSApp.activate(ignoringOtherApps: true)
        newWindow.makeKeyAndOrderFront(nil)
        newWindow.orderFrontRegardless()
    }

    private func resizeWindow(_ window: NSWindow, toContentHeight height: CGFloat, animated: Bool) {
        let targetContentSize = NSSize(width: fixedContentWidth, height: height)
        let targetFrameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: targetContentSize)).size
        var frame = window.frame
        guard abs(frame.height - targetFrameSize.height) > 0.5 || abs(frame.width - targetFrameSize.width) > 0.5 else {
            return
        }
        // Keep the top-left corner anchored cleanly while switching tabs.
        frame.origin.y += frame.height - targetFrameSize.height
        frame.size = targetFrameSize
        window.setFrame(frame, display: true, animate: animated)
    }

    // MARK: - NSToolbarDelegate

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        FlitSettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        FlitSettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        FlitSettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = FlitSettingsTab.from(toolbarIdentifier: itemIdentifier) else {
            return nil
        }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.image = NSImage(systemSymbolName: tab.sfSymbol, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(handleToolbarItemSelected(_:))
        return item
    }

    @objc private func handleToolbarItemSelected(_ sender: NSToolbarItem) {
        guard let tab = FlitSettingsTab.from(toolbarIdentifier: sender.itemIdentifier) else { return }
        selectTab(tab, animated: true)
    }
}

/// Standalone `Settings` action so typing "settings", "prefs", or "hotkey" opens Flit Settings.
struct SettingsActionProvider: ActionProvider {
    static let providerID = "SettingsActionProvider"
    static let actionID = "flit-settings"

    var id: String { Self.providerID }

    func actions() -> [FlitAction] {
        [
            FlitAction(
                id: Self.actionID,
                title: "Settings",
                aliases: ["preferences", "prefs", "config", "hotkey", "shortcut", "flit settings"],
                subtitle: "Open Flit Settings",
                kind: .custom,
                icon: .sfSymbol(name: "gearshape.fill"),
                requiresTarget: false,
                placeholder: "",
                providerID: Self.providerID,
                basePriority: 65
            )
        ]
    }

    func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        []
    }

    func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        await MainActor.run {
            SettingsWindowController.shared.show()
        }
        return .success("Opened Flit Settings", shouldDismiss: true)
    }
}

private struct FlitMenuBarLabel: View {
    let controller: FlitLauncherController
    @Bindable var settings: FlitSettingsStore

    var body: some View {
        let status = controller.viewModel.caffeinateStatus
        if status.isActive {
            Image(systemName: "cup.and.heat.waves.fill")
        } else {
            switch settings.menuBarIconStyle {
            case .monochrome:
                if let image = FlitBrandAssets.menuBarTemplate {
                    Image(nsImage: image)
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 18, height: 18)
                } else {
                    Image(systemName: "bird.fill")
                }
            case .color:
                if let image = FlitBrandAssets.menuBarColor {
                    Image(nsImage: image)
                        .renderingMode(.original)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 18, height: 18)
                } else {
                    Image(systemName: "bird.fill")
                }
            }
        }
    }
}

private struct FlitMenuBarContent: View {
    let controller: FlitLauncherController
    @Bindable var settings: FlitSettingsStore

    var body: some View {
        Button("Open Flit (\(HotkeyManager.shared.shortcut.displayString))") {
            controller.togglePanel()
        }

        if controller.viewModel.caffeinateStatus.isActive {
            Divider()
            Button("Stop Caffeinate") {
                Task {
                    _ = await controller.caffeinate.stop()
                }
            }
        }

        Divider()

        Button("Settings…") {
            controller.hidePanel()
            SettingsWindowController.shared.show(settings: settings)
        }
        .keyboardShortcut(",", modifiers: .command)

        Button("Quit Flit") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}

/// AppKit delegate owning global hotkey setup and the floating `LauncherPanel`.
@MainActor
final class FlitAppDelegate: NSObject, NSApplicationDelegate {
    let controller = FlitLauncherController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stop()
        HotkeyManager.shared.unregister()
    }
}

/// Coordinates `LauncherPanel`, `LauncherViewModel`, `HotkeyManager`, and settings wiring.
@MainActor
@Observable
final class FlitLauncherController {
    let registry: ActionRegistry
    let frecency: FrecencyStore
    let viewModel: LauncherViewModel
    let panel: LauncherPanel

    let appIndex: AppIndexProvider
    let finderContext: FinderContextProvider
    let systemCommands: SystemCommandProvider
    let caffeinate: CaffeinateService
    let emojiCatalog: EmojiCatalog
    let clipboardStore: ClipboardStore
    let calculatorProvider: CalculatorProvider
    let currencyConverter: CurrencyConverterProvider
    let timeZoneConverter: TimeZoneConverterProvider
    let weatherProvider: WeatherProvider
    let settingsActionProvider: SettingsActionProvider

    let panelVisibility = FlitPanelVisibility(isVisible: false)
    private var caffeinatePollTask: Task<Void, Never>?

    init() {
        let appIndex = AppIndexProvider(userDirectories: [])
        let finderContext = FinderContextProvider(appIndex: appIndex)
        let systemCommands = SystemCommandProvider()
        let caffeinate = CaffeinateService()
        let emojiCatalog = EmojiCatalog()
        let clipboardStore = ClipboardStore()
        let calculatorProvider = CalculatorProvider()
        let currencyConverter = CurrencyConverterProvider()
        let timeZoneConverter = TimeZoneConverterProvider()
        let weatherProvider = WeatherProvider()
        let settingsActionProvider = SettingsActionProvider()

        let registry = ActionRegistry(providers: [
            calculatorProvider,
            currencyConverter,
            timeZoneConverter,
            weatherProvider,
            appIndex,
            finderContext,
            systemCommands,
            caffeinate,
            emojiCatalog,
            clipboardStore,
            settingsActionProvider
        ])
        let frecency = FrecencyStore()
        let executor = ActionExecutor(registry: registry, frecency: frecency)
        let settings = FlitSettingsStore.shared

        self.appIndex = appIndex
        self.finderContext = finderContext
        self.systemCommands = systemCommands
        self.caffeinate = caffeinate
        self.emojiCatalog = emojiCatalog
        self.clipboardStore = clipboardStore
        self.calculatorProvider = calculatorProvider
        self.currencyConverter = currencyConverter
        self.timeZoneConverter = timeZoneConverter
        self.weatherProvider = weatherProvider
        self.settingsActionProvider = settingsActionProvider

        self.registry = registry
        self.frecency = frecency
        self.viewModel = LauncherViewModel(
            registry: registry,
            executor: executor,
            frecency: frecency,
            defaultPresentationMode: settings.defaultPresentationMode
        )
        self.viewModel.temperatureUnit = settings.temperatureUnit
        self.panel = LauncherPanel()
    }

    func start() {
        let settings = FlitSettingsStore.shared
        SettingsWindowController.shared.configure(controller: self)
        panel.updateAppearance(override: colorScheme(for: settings.appearancePreference))

        settings.onAppearanceChanged = { [weak self] pref in
            self?.panel.updateAppearance(override: self?.colorScheme(for: pref))
            SettingsWindowController.shared.updateAppearance(pref)
        }
        settings.onPresentationModeChanged = { [weak self] mode in
            self?.viewModel.defaultPresentationMode = mode
            self?.viewModel.setPresentationMode(mode)
        }
        settings.onTemperatureUnitChanged = { [weak self] unit in
            self?.viewModel.temperatureUnit = unit
        }

        viewModel.caffeinateStatusProvider = { [caffeinate] in
            await caffeinate.status()
        }
        caffeinate.setOnStatusChange { [weak self] status in
            Task { @MainActor in
                self?.viewModel.caffeinateStatus = status
            }
        }

        clipboardStore.startMonitoring()

        let currency = currencyConverter
        Task.detached(priority: .utility) {
            await currency.refreshRatesIfNeeded()
        }

        viewModel.onDismiss = { [weak self] in
            self?.hidePanel()
        }
        viewModel.onRequestHideForPaste = { [weak self] in
            self?.panelVisibility.isVisible = false
            self?.panel.hidePanel()
        }

        panel.onDismissRequested = { [weak self] in
            self?.hidePanel()
        }
        panel.onKeyDown = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }

        mountRootView()

        HotkeyManager.shared.register(
            shortcut: settings.shortcut,
            enabled: settings.hotKeyEnabled
        ) { [weak self] in
            self?.togglePanel()
        }

        startCaffeinateStatusPolling()
    }

    func stop() {
        caffeinatePollTask?.cancel()
        caffeinatePollTask = nil
        clipboardStore.stopMonitoring()
        appIndex.stopWatching()
    }

    func togglePanel() {
        if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    func showPanel() {
        panelVisibility.isVisible = true
        panel.updateAppearance(override: colorScheme(for: FlitSettingsStore.shared.appearancePreference))
        panel.showCapturingFrontmostApp { [weak self] previousApp in
            self?.viewModel.prepareToShow(previousApp: previousApp)
        }
    }

    func hidePanel() {
        panelVisibility.isVisible = false
        panel.hidePanel()
        viewModel.resetForDismiss()
    }

    private func mountRootView() {
        let settings = FlitSettingsStore.shared
        panel.setRootView(
            LauncherRootView(
                viewModel: viewModel,
                settings: settings,
                panelVisibility: panelVisibility,
                onClipboardTogglePin: { [weak self] id in
                    guard let self else { return }
                    self.clipboardStore.togglePin(id: id)
                    Task { await self.viewModel.reloadTargetsNow() }
                },
                onClipboardDelete: { [weak self] id in
                    guard let self else { return }
                    self.clipboardStore.delete(id: id)
                    Task { await self.viewModel.reloadTargetsNow() }
                },
                onClipboardCopyOnly: { [weak self] payload in
                    self?.onClipboardCopyOnly(payload)
                }
            ) { [weak self] contentSize in
                self?.panel.updateContentSize(contentSize, animated: false)
            }
        )
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = Int(event.keyCode)

        // ⌘G toggles Compact ↔ Rich prototype mode.
        if keyCode == kVK_ANSI_G, flags == [.command] {
            viewModel.togglePresentationMode()
            return true
        }

        // ⌘U toggles °C / °F on an active Weather card.
        if keyCode == kVK_ANSI_U, flags == [.command],
           viewModel.activeWeatherReport != nil {
            viewModel.toggleTemperatureUnit()
            return true
        }

        // ⌘, opens Flit Settings cleanly.
        if keyCode == kVK_ANSI_Comma, flags == [.command] {
            hidePanel()
            SettingsWindowController.shared.show()
            return true
        }

        // ⌘C copies the highlighted clipboard item without dismissing when in rich Clipboard Preview.
        if keyCode == kVK_ANSI_C, flags == [.command],
           viewModel.activePrototypeKind == .clipboard,
           viewModel.effectivePresentationMode == .rich,
           viewModel.targetQuery.isEmpty,
           case .clipboardItem(let payload) = viewModel.highlightedTarget?.payload {
            onClipboardCopyOnly(payload)
            return true
        }

        // Ignore other Cmd/Ctrl modified shortcuts so standard TextField editing works (⌘A, ⌘C, ⌘V, ⌘Z).
        if flags.contains(.command) || flags.contains(.control) {
            return false
        }

        switch keyCode {
        case kVK_Tab:
            viewModel.handleTab()
            scheduleFocusRestore()
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            Task { [weak self] in
                await self?.viewModel.handleReturn()
            }
            return true
        case kVK_Escape:
            viewModel.handleEscape()
            scheduleFocusRestore()
            return true
        case kVK_DownArrow:
            if viewModel.activePrototypeKind == .emoji && viewModel.effectivePresentationMode == .rich {
                viewModel.moveSelection(by: EmojiGridView.columns)
            } else {
                viewModel.moveSelectionDown()
            }
            return true
        case kVK_UpArrow:
            if viewModel.activePrototypeKind == .emoji && viewModel.effectivePresentationMode == .rich {
                viewModel.moveSelection(by: -EmojiGridView.columns)
            } else {
                viewModel.moveSelectionUp()
            }
            return true
        case kVK_LeftArrow:
            if viewModel.activePrototypeKind == .emoji && viewModel.effectivePresentationMode == .rich && viewModel.targetQuery.isEmpty {
                viewModel.moveSelection(by: -1)
                return true
            }
            return false
        case kVK_RightArrow:
            if viewModel.activePrototypeKind == .emoji && viewModel.effectivePresentationMode == .rich && viewModel.targetQuery.isEmpty {
                viewModel.moveSelection(by: 1)
                return true
            }
            return false
        case kVK_Delete:
            if (viewModel.state == .targetFilter && viewModel.targetQuery.isEmpty) || viewModel.state == .readyToRun {
                viewModel.handleBackspaceOnEmptyTarget()
                scheduleFocusRestore()
                return true
            }
            return false
        default:
            return false
        }
    }

    private func scheduleFocusRestore() {
        Task { @MainActor [weak self] in
            guard let self, self.panel.isVisible else { return }
            let preferredID: NSUserInterfaceItemIdentifier? = switch self.viewModel.state {
            case .targetFilter:
                FlitTextField.targetFieldIdentifier
            case .idleAction, .actionMatches:
                FlitTextField.actionFieldIdentifier
            case .readyToRun:
                nil
            }
            if let preferredID {
                self.panel.focusActiveTextField(preferring: preferredID)
            }
        }
    }

    private func colorScheme(for preference: AppearancePreference) -> ColorScheme? {
        switch preference {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }

    private func startCaffeinateStatusPolling() {
        caffeinatePollTask?.cancel()
        caffeinatePollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.viewModel.refreshCaffeinateStatus()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func onClipboardCopyOnly(_ payload: ClipboardItemPayload) {
        _ = clipboardStore.copyToPasteboard(item: payload)
    }
}
