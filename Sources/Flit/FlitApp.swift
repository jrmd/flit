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
                updates: appDelegate.updates,
                settings: settings
            )
        } label: {
            FlitMenuBarLabel(controller: appDelegate.controller, settings: settings)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(
                settings: settings,
                updates: appDelegate.updates,
                pluginManager: appDelegate.controller.pluginManager,
                pluginRegistryClient: appDelegate.controller.pluginRegistryClient,
                pluginSettingsStore: appDelegate.controller.pluginSettingsStore,
                loadInstalledApps: { @Sendable [appIndex = appDelegate.controller.appIndex] in
                    await appIndex.indexedApps()
                }
            )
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
    private var updatesRef: UpdateController?

    func configure(controller: FlitLauncherController, updates: UpdateController) {
        self.controllerRef = controller
        self.updatesRef = updates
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

    func bringToFrontIfOpen() -> Bool {
        guard let window, window.isVisible else { return false }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return true
    }

    func show(
        settings: FlitSettingsStore = .shared,
        tab: FlitSettingsTab? = nil,
        focusedPluginID: String? = nil
    ) {
        if let tab {
            navigationState.selectedTab = tab
        }
        navigationState.focusedPluginID = focusedPluginID

        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }

        if let existing = window {
            existing.hidesOnDeactivate = false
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
        let loadInstalledApps: (@Sendable () async -> [AppIndexProvider.IndexedEntry])?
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
            loadInstalledApps = { @Sendable in
                await appIndex.indexedApps()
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
            loadInstalledApps = nil
            onRebuildIndex = nil
            onClearUnpinnedClipboard = nil
            onOpenLauncher = nil
        }

        let rootView = SettingsView(
            settings: settings,
            navigationState: navigationState,
            useExternalToolbar: true,
            updates: updatesRef,
            pluginManager: controllerRef?.pluginManager,
            pluginRegistryClient: controllerRef?.pluginRegistryClient,
            pluginSettingsStore: controllerRef?.pluginSettingsStore,
            loadStats: loadStats,
            loadInstalledApps: loadInstalledApps,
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
        newWindow.hidesOnDeactivate = false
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

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else {
            return
        }
        if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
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
                        .frame(width: 20, height: 20)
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
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: "bird.fill")
                }
            }
        }
    }
}

private struct FlitMenuBarContent: View {
    let controller: FlitLauncherController
    let updates: UpdateController
    @Bindable var settings: FlitSettingsStore

    var body: some View {
        Button("Open Flit (\(HotkeyManager.shared.shortcut.displayString))") {
            controller.togglePanel()
        }

        Button(
            HotkeyManager.shared.shortcut(for: .clipboard).map { "Open Clipboard (\($0.displayString))" }
                ?? "Open Clipboard"
        ) {
            controller.togglePanel(forActionID: ClipboardStore.actionID)
        }

        Button(
            HotkeyManager.shared.shortcut(for: .emoji).map { "Open Emojis (\($0.displayString))" }
                ?? "Open Emojis"
        ) {
            controller.togglePanel(forActionID: EmojiCatalog.actionID)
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

        Button("Check for Updates…") {
            controller.hidePanel()
            updates.checkForUpdates()
        }
        .disabled(!updates.canCheckForUpdates)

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

/// AppKit delegate owning global hotkey setup, updater, and the floating `LauncherPanel`.
@MainActor
final class FlitAppDelegate: NSObject, NSApplicationDelegate {
    let controller = FlitLauncherController()
    let updates = UpdateController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        SettingsWindowController.shared.configure(controller: controller, updates: updates)
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stop()
        HotkeyManager.shared.unregister()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if SettingsWindowController.shared.bringToFrontIfOpen() {
            return false
        }
        controller.showPanel()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let pluginID = PluginRegistryClient.parseInstallDeepLink(url) else {
                continue
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.handlePluginInstallDeepLink(pluginID: pluginID)
            }
        }
    }

    private func handlePluginInstallDeepLink(pluginID: String) async {
        controller.hidePanel()

        let registryClient = controller.pluginRegistryClient
        let pluginManager = controller.pluginManager

        let index: PluginRegistryIndex
        do {
            index = try await registryClient.fetchIndex(forceRefresh: true)
        } catch {
            showAlert(
                title: "Unable to Fetch Plugin Registry",
                message: "Could not load metadata for \"\(pluginID)\": \(error.localizedDescription)",
                style: .warning
            )
            return
        }

        guard let entry = index.plugins.first(where: { $0.id == pluginID }) else {
            showAlert(
                title: "Plugin Not Found",
                message: "No plugin with ID \"\(pluginID)\" was found in the Flit plugin registry.",
                style: .warning
            )
            return
        }

        let permissionLines: String
        if entry.permissions.isEmpty {
            permissionLines = "• None (no special permissions required)"
        } else {
            permissionLines = entry.permissions.map { raw in
                let label = PluginPermission.parse(raw)?.displayLabel ?? raw
                return "• \(label)"
            }.joined(separator: "\n")
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Install \"\(entry.name)\"?"
        alert.informativeText = """
        \(entry.description)

        Version: \(entry.version) · Author: \(entry.author)

        Permissions:
        \(permissionLines)
        """
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Cancel")

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        let baseURL = index.baseURL.flatMap(URL.init(string:))
        do {
            let installed = try await registryClient.install(entry: entry, baseURL: baseURL, into: pluginManager)
            SettingsWindowController.shared.show(
                settings: FlitSettingsStore.shared,
                tab: .plugins,
                focusedPluginID: installed.id
            )
        } catch {
            showAlert(
                title: "Plugin Installation Failed",
                message: "Could not install \"\(entry.name)\": \(error.localizedDescription)",
                style: .critical
            )
        }
    }

    private func showAlert(title: String, message: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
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
    let appleShortcutsProvider: AppleShortcutsProvider

    let pluginSettingsStore: PluginSettingsStore
    let pluginCacheStore: PluginCacheStore
    let pluginManager: PluginManager
    let pluginRegistryClient: PluginRegistryClient

    let panelVisibility = FlitPanelVisibility(isVisible: false)
    private var caffeinatePollTask: Task<Void, Never>?
    private var hasPreservedState = false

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
        let appleShortcutsProvider = AppleShortcutsProvider()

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
            appleShortcutsProvider,
            settingsActionProvider
        ])
        let frecency = FrecencyStore()
        let executor = ActionExecutor(registry: registry, frecency: frecency)
        let settings = FlitSettingsStore.shared
        appIndex.appSearchScope = settings.appSearchScope
        clipboardStore.setExcludedApps(settings.excludedClipboardApps)

        let pluginSettingsStore = PluginSettingsStore()
        let pluginCacheStore = PluginCacheStore()
        let pluginManager = PluginManager(
            registry: registry,
            settingsStore: pluginSettingsStore,
            cacheStore: pluginCacheStore
        )
        let registryCacheURL = PluginSettingsStore.defaultStorageDirectory()
            .appendingPathComponent("registry-cache.json")
        let pluginRegistryClient = PluginRegistryClient(cacheURL: registryCacheURL)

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
        self.appleShortcutsProvider = appleShortcutsProvider

        self.pluginSettingsStore = pluginSettingsStore
        self.pluginCacheStore = pluginCacheStore
        self.pluginManager = pluginManager
        self.pluginRegistryClient = pluginRegistryClient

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
        settings.onAppSearchScopeChanged = { [weak self] scope in
            self?.appIndex.appSearchScope = scope
        }
        settings.onExcludedClipboardAppsChanged = { [weak self] apps in
            guard let self else { return }
            self.clipboardStore.setExcludedApps(apps)
            Task { await self.viewModel.reloadTargetsNow() }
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

        pluginManager.onHiddenAppsChanged = { [weak self] hidden in
            self?.appIndex.setPluginHiddenApps(hidden)
        }
        pluginManager.loadAll()
        pluginManager.startWatching()

        let currency = currencyConverter
        let shortcuts = appleShortcutsProvider
        Task.detached(priority: .utility) {
            await currency.refreshRatesIfNeeded()
        }
        Task.detached(priority: .utility) {
            await shortcuts.refreshCache()
        }

        viewModel.onDismiss = { [weak self] in
            self?.hidePanel(resetState: true)
        }
        viewModel.onRequestHideForPaste = { [weak self] in
            self?.panelVisibility.isVisible = false
            self?.panel.hidePanel()
        }
        viewModel.onRequestPluginSetup = { [weak self] pluginID in
            self?.hidePanel(resetState: false)
            SettingsWindowController.shared.show(
                settings: FlitSettingsStore.shared,
                tab: .plugins,
                focusedPluginID: pluginID
            )
        }

        panel.onCancelRequested = { [weak self] in
            self?.viewModel.handleEscape()
            self?.scheduleFocusRestore()
        }
        panel.onDismissRequested = { [weak self] in
            self?.hidePanel(resetState: false)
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
        HotkeyManager.shared.register(
            slot: .clipboard,
            shortcut: settings.clipboardShortcut
        ) { [weak self] in
            self?.togglePanel(forActionID: ClipboardStore.actionID)
        }
        HotkeyManager.shared.register(
            slot: .emoji,
            shortcut: settings.emojiShortcut
        ) { [weak self] in
            self?.togglePanel(forActionID: EmojiCatalog.actionID)
        }

        startCaffeinateStatusPolling()
    }

    func stop() {
        caffeinatePollTask?.cancel()
        caffeinatePollTask = nil
        clipboardStore.stopMonitoring()
        pluginManager.stopWatching()
        appIndex.stopWatching()
    }

    func togglePanel() {
        if panel.isVisible {
            hidePanel(resetState: false)
        } else {
            showPanel()
        }
    }

    func togglePanel(forActionID actionID: String) {
        if panel.isVisible {
            if viewModel.selectedAction?.id == actionID && viewModel.isDualPill {
                hidePanel(resetState: true)
            } else {
                viewModel.prepareToShowAction(id: actionID, previousApp: panel.previousFrontmostApp)
                scheduleFocusRestore()
            }
            return
        }

        hasPreservedState = false
        panelVisibility.isVisible = true
        panel.updateAppearance(override: colorScheme(for: FlitSettingsStore.shared.appearancePreference))
        panel.showCapturingFrontmostApp(preferredFocusIdentifier: FlitTextField.targetFieldIdentifier) { [weak self] previousApp in
            self?.viewModel.prepareToShowAction(id: actionID, previousApp: previousApp)
        }
        scheduleFocusRestore()
    }

    func showPanel() {
        let shouldResume = hasPreservedState
        hasPreservedState = false
        let preferredFocusID = shouldResume ? preferredFocusFieldIdentifier() : FlitTextField.actionFieldIdentifier

        panelVisibility.isVisible = true
        panel.updateAppearance(override: colorScheme(for: FlitSettingsStore.shared.appearancePreference))
        panel.showCapturingFrontmostApp(preferredFocusIdentifier: preferredFocusID) { [weak self] previousApp in
            if shouldResume {
                self?.viewModel.resumeOnShow(previousApp: previousApp)
            } else {
                self?.viewModel.prepareToShow(previousApp: previousApp)
            }
        }
    }

    func hidePanel(resetState: Bool = false) {
        panelVisibility.isVisible = false
        panel.hidePanel()
        if resetState {
            hasPreservedState = false
            viewModel.resetForDismiss()
            panel.resetContentSizeToIdle()
        } else {
            hasPreservedState = true
            viewModel.pauseForHide()
        }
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

        // ⌘K toggles secondary actions popover when the active target/detail exposes secondary actions.
        if keyCode == kVK_ANSI_K, flags == [.command],
           viewModel.isSecondaryActionsOpen || !viewModel.activeTargetSecondaryActions.isEmpty {
            viewModel.toggleSecondaryActions()
            return true
        }

        // ⌘⏎ when a plugin form is active lets PluginFormView's .keyboardShortcut(.return, modifiers: .command) submit.
        if (keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter),
           flags == [.command],
           viewModel.activePluginForm != nil {
            return false
        }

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

        // When the ⌘K secondary actions popover is open, route navigation cleanly inside it.
        if viewModel.isSecondaryActionsOpen {
            switch keyCode {
            case kVK_DownArrow:
                viewModel.moveSecondaryActionSelection(by: 1)
                return true
            case kVK_UpArrow:
                viewModel.moveSecondaryActionSelection(by: -1)
                return true
            case kVK_Return, kVK_ANSI_KeypadEnter:
                Task { [weak self] in
                    await self?.viewModel.executeSelectedSecondaryAction()
                }
                return true
            case kVK_Escape:
                viewModel.handleEscape()
                scheduleFocusRestore()
                return true
            case kVK_Tab, kVK_LeftArrow, kVK_RightArrow:
                return true
            default:
                return false
            }
        }

        // While a native plugin form is active, let SwiftUI fields handle Return/Tab/Arrows/Delete normally;
        // only intercept Escape to cancel cleanly.
        if viewModel.activePluginForm != nil {
            if keyCode == kVK_Escape {
                viewModel.handleEscape()
                scheduleFocusRestore()
                return true
            }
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

    private func preferredFocusFieldIdentifier() -> NSUserInterfaceItemIdentifier? {
        if viewModel.activePluginForm != nil || viewModel.activePluginDetail != nil {
            return nil
        }
        switch viewModel.state {
        case .targetFilter:
            return FlitTextField.targetFieldIdentifier
        case .idleAction, .actionMatches:
            return FlitTextField.actionFieldIdentifier
        case .readyToRun:
            return nil
        }
    }

    private func scheduleFocusRestore() {
        Task { @MainActor [weak self] in
            guard let self, self.panel.isVisible else { return }
            if let preferredID = self.preferredFocusFieldIdentifier() {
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
