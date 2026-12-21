import AppKit
import ApplicationServices
import Carbon.HIToolbox
import FlitCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// User-selectable Flit hummingbird icon style in the macOS menu bar.
public enum MenuBarIconStyle: String, Sendable, Codable, Hashable, CaseIterable {
    case monochrome
    case color

    public var displayName: String {
        switch self {
        case .monochrome: "Monochrome"
        case .color: "Color"
        }
    }
}

/// Live runtime metrics displayed in the Pickers tab of Flit Preferences.
public struct FlitSettingsStats: Sendable, Equatable {
    public var indexedAppCount: Int
    public var clipboardItemCount: Int
    public var clipboardPinnedCount: Int
    public var caffeinateStatus: CaffeinateStatus

    public init(
        indexedAppCount: Int = 0,
        clipboardItemCount: Int = 0,
        clipboardPinnedCount: Int = 0,
        caffeinateStatus: CaffeinateStatus = .inactive
    ) {
        self.indexedAppCount = indexedAppCount
        self.clipboardItemCount = clipboardItemCount
        self.clipboardPinnedCount = clipboardPinnedCount
        self.caffeinateStatus = caffeinateStatus
    }
}

/// Top module tabs for Flit's native macOS `.preference` toolbar window.
public enum FlitSettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case appearance
    case pickers
    case plugins
    case shortcuts
    case about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .pickers: "Pickers"
        case .plugins: "Plugins"
        case .shortcuts: "Shortcuts"
        case .about: "About"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .pickers: "square.grid.2x2"
        case .plugins: "puzzlepiece.extension"
        case .shortcuts: "command"
        case .about: "info.circle"
        }
    }

    public var preferredContentHeight: CGFloat {
        switch self {
        case .general: 615
        case .appearance: 400
        case .pickers: 620
        case .plugins: 560
        case .shortcuts: 590
        case .about: 390
        }
    }

    public var toolbarIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("com.flit.settings.tab.\(rawValue)")
    }

    public static func from(toolbarIdentifier: NSToolbarItem.Identifier) -> FlitSettingsTab? {
        allCases.first { $0.toolbarIdentifier == toolbarIdentifier }
    }
}

/// Observable selected tab shared between `SettingsWindowController`'s `NSToolbar` and `SettingsView`.
@MainActor
@Observable
public final class FlitSettingsNavigationState {
    public var selectedTab: FlitSettingsTab
    public var focusedPluginID: String?

    public init(selectedTab: FlitSettingsTab = .general, focusedPluginID: String? = nil) {
        self.selectedTab = selectedTab
        self.focusedPluginID = focusedPluginID
    }
}

/// Loads Flit's bundled hummingbird brand images safely across `.app` and SwiftPM layouts.
@MainActor
public enum FlitBrandAssets {
    public static let menuBarTemplate: NSImage? = loadMenuBarImage(
        primaryName: "menubar-template@2x",
        fallbackName: "menubar-template",
        isTemplate: true
    )

    public static let menuBarColor: NSImage? = loadMenuBarImage(
        primaryName: "menubar-color@2x",
        fallbackName: "menubar-color",
        isTemplate: false
    )

    public static let logo: NSImage? = loadPNG(named: "logo-128") ?? loadPNG(named: "logo-64")

    private static func loadMenuBarImage(
        primaryName: String,
        fallbackName: String,
        isTemplate: Bool
    ) -> NSImage? {
        guard let image = loadPNG(named: primaryName) ?? loadPNG(named: fallbackName) else {
            return nil
        }
        image.size = NSSize(width: 20, height: 20)
        image.isTemplate = isTemplate
        return image
    }

    private static func loadPNG(named name: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }

        let candidateBundleURLs: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent("Flit_Flit.bundle"),
            Bundle.main.bundleURL.appendingPathComponent("Flit_Flit.bundle")
        ]

        for bundleURL in candidateBundleURLs.compactMap({ $0 }) {
            guard let bundle = Bundle(url: bundleURL) else { continue }
            if let url = bundle.url(forResource: name, withExtension: "png", subdirectory: "Resources")
                ?? bundle.url(forResource: name, withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                return image
            }
        }

        return nil
    }
}

/// Persistent user settings for Flit.
@MainActor
@Observable
public final class FlitSettingsStore {
    public static let shared = FlitSettingsStore()

    private enum Keys {
        static let hotKeyEnabled = "flit.hotKeyEnabled"
        static let appearance = "flit.appearancePreference"
        static let defaultPresentationMode = "flit.defaultPresentationMode"
        static let menuBarIconStyle = "flit.menuBarIconStyle"
        static let temperatureUnit = "flit.temperatureUnit"
        static let appSearchScope = "flit.appSearchScope"
        static let excludedClipboardApps = "flit.clipboardExcludedApps"
    }

    private let defaults = UserDefaults.standard

    public var hotKeyEnabled: Bool {
        didSet {
            defaults.set(hotKeyEnabled, forKey: Keys.hotKeyEnabled)
            HotkeyManager.shared.setEnabled(hotKeyEnabled)
        }
    }

    public var shortcut: HotkeyShortcut {
        didSet {
            HotkeyManager.shared.updateShortcut(shortcut, defaults: defaults)
        }
    }

    public var clipboardShortcut: HotkeyShortcut? {
        didSet {
            HotkeyManager.shared.updateShortcut(clipboardShortcut, for: .clipboard, defaults: defaults)
        }
    }

    public var emojiShortcut: HotkeyShortcut? {
        didSet {
            HotkeyManager.shared.updateShortcut(emojiShortcut, for: .emoji, defaults: defaults)
        }
    }

    public var appearancePreference: AppearancePreference {
        didSet {
            defaults.set(appearancePreference.rawValue, forKey: Keys.appearance)
            onAppearanceChanged?(appearancePreference)
        }
    }

    public var defaultPresentationMode: PrototypePresentationMode {
        didSet {
            defaults.set(defaultPresentationMode.rawValue, forKey: Keys.defaultPresentationMode)
            onPresentationModeChanged?(defaultPresentationMode)
        }
    }

    public var menuBarIconStyle: MenuBarIconStyle {
        didSet {
            defaults.set(menuBarIconStyle.rawValue, forKey: Keys.menuBarIconStyle)
        }
    }

    public var temperatureUnit: TemperatureUnit {
        didSet {
            defaults.set(temperatureUnit.rawValue, forKey: Keys.temperatureUnit)
            onTemperatureUnitChanged?(temperatureUnit)
        }
    }

    public var appSearchScope: AppSearchScope {
        didSet {
            defaults.set(appSearchScope.rawValue, forKey: Keys.appSearchScope)
            onAppSearchScopeChanged?(appSearchScope)
        }
    }

    public var excludedClipboardApps: [ClipboardExcludedApp] {
        didSet {
            if let data = try? JSONEncoder().encode(excludedClipboardApps) {
                defaults.set(data, forKey: Keys.excludedClipboardApps)
            }
            onExcludedClipboardAppsChanged?(excludedClipboardApps)
        }
    }

    public var onAppearanceChanged: ((AppearancePreference) -> Void)?
    public var onPresentationModeChanged: ((PrototypePresentationMode) -> Void)?
    public var onTemperatureUnitChanged: ((TemperatureUnit) -> Void)?
    public var onAppSearchScopeChanged: ((AppSearchScope) -> Void)?
    public var onExcludedClipboardAppsChanged: (([ClipboardExcludedApp]) -> Void)?

    private init() {
        if defaults.object(forKey: Keys.hotKeyEnabled) == nil {
            self.hotKeyEnabled = true
        } else {
            self.hotKeyEnabled = defaults.bool(forKey: Keys.hotKeyEnabled)
        }

        self.shortcut = HotkeyShortcut.load(from: defaults)
        self.clipboardShortcut = HotkeyShortcut.loadOptional(forKey: HotkeySlot.clipboard.userDefaultsKey, from: defaults)
        self.emojiShortcut = HotkeyShortcut.loadOptional(forKey: HotkeySlot.emoji.userDefaultsKey, from: defaults)

        let storedAppearance = defaults.string(forKey: Keys.appearance)
            .flatMap(AppearancePreference.init(rawValue:))
        self.appearancePreference = storedAppearance ?? .system

        let storedMode = defaults.string(forKey: Keys.defaultPresentationMode)
            .flatMap(PrototypePresentationMode.init(rawValue:))
        self.defaultPresentationMode = storedMode ?? .compact

        let storedIconStyle = defaults.string(forKey: Keys.menuBarIconStyle)
            .flatMap(MenuBarIconStyle.init(rawValue:))
        self.menuBarIconStyle = storedIconStyle ?? .monochrome

        let storedTemperature = defaults.string(forKey: Keys.temperatureUnit)
            .flatMap(TemperatureUnit.init(rawValue:))
        self.temperatureUnit = storedTemperature ?? .automatic

        let storedScope = defaults.string(forKey: Keys.appSearchScope)
            .flatMap(AppSearchScope.init(rawValue:))
        self.appSearchScope = storedScope ?? .firstSearchAndOpen

        if let data = defaults.data(forKey: Keys.excludedClipboardApps),
           let decoded = try? JSONDecoder().decode([ClipboardExcludedApp].self, from: data) {
            self.excludedClipboardApps = decoded
        } else {
            self.excludedClipboardApps = []
        }
    }
}

// MARK: - SettingsView

/// Authentic native macOS Preferences window using top `.preference` toolbar tabs
/// and grouped native `Form` panes modeled after Corvanib and classic `flt-bak`.
public struct SettingsView: View {
    @Bindable var settings: FlitSettingsStore
    @Bindable var navigationState: FlitSettingsNavigationState
    let useExternalToolbar: Bool
    let updates: UpdateController?
    let pluginManager: PluginManager?
    let pluginRegistryClient: PluginRegistryClient?
    let pluginSettingsStore: PluginSettingsStore?
    let loadStats: (@Sendable () async -> FlitSettingsStats)?
    let loadInstalledApps: (@Sendable () async -> [AppIndexProvider.IndexedEntry])?
    let onRebuildIndex: (@Sendable () async -> Int)?
    let onClearUnpinnedClipboard: (@MainActor () -> Void)?
    let onOpenLauncher: (@MainActor () -> Void)?

    @Environment(\.colorScheme) private var systemColorScheme
    @State private var isAccessibilityTrusted: Bool = AXIsProcessTrusted()
    @State private var locationPermission: (isGranted: Bool, statusText: String) = CoreLocationProvider.locationAuthorizationStatus()
    @State private var recordingSlot: HotkeySlot? = nil
    @State private var recordingMonitor: Any?
    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @State private var launchAtLoginError: String?
    @State private var stats: FlitSettingsStats = FlitSettingsStats()
    @State private var isRebuildingIndex: Bool = false
    @State private var indexFeedback: String?
    @State private var clipboardFeedback: String?
    @State private var isShowingClipboardAppPicker: Bool = false

    public init(
        settings: FlitSettingsStore,
        navigationState: FlitSettingsNavigationState = FlitSettingsNavigationState(),
        useExternalToolbar: Bool = false,
        updates: UpdateController? = nil,
        pluginManager: PluginManager? = nil,
        pluginRegistryClient: PluginRegistryClient? = nil,
        pluginSettingsStore: PluginSettingsStore? = nil,
        loadStats: (@Sendable () async -> FlitSettingsStats)? = nil,
        loadInstalledApps: (@Sendable () async -> [AppIndexProvider.IndexedEntry])? = nil,
        onRebuildIndex: (@Sendable () async -> Int)? = nil,
        onClearUnpinnedClipboard: (@MainActor () -> Void)? = nil,
        onOpenLauncher: (@MainActor () -> Void)? = nil
    ) {
        self.settings = settings
        self.navigationState = navigationState
        self.useExternalToolbar = useExternalToolbar
        self.updates = updates
        self.pluginManager = pluginManager
        self.pluginRegistryClient = pluginRegistryClient
        self.pluginSettingsStore = pluginSettingsStore
        self.loadStats = loadStats
        self.loadInstalledApps = loadInstalledApps
        self.onRebuildIndex = onRebuildIndex
        self.onClearUnpinnedClipboard = onClearUnpinnedClipboard
        self.onOpenLauncher = onOpenLauncher
    }

    private var resolvedColorScheme: ColorScheme? {
        switch settings.appearancePreference {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }

    private var effectiveColorScheme: ColorScheme {
        resolvedColorScheme ?? systemColorScheme
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    private var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    public var body: some View {
        Group {
            if useExternalToolbar {
                selectedPane
                    .frame(width: 580)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                TabView(selection: $navigationState.selectedTab) {
                    generalPane
                        .tabItem { Label(FlitSettingsTab.general.title, systemImage: FlitSettingsTab.general.sfSymbol) }
                        .tag(FlitSettingsTab.general)

                    appearancePane
                        .tabItem { Label(FlitSettingsTab.appearance.title, systemImage: FlitSettingsTab.appearance.sfSymbol) }
                        .tag(FlitSettingsTab.appearance)

                    pickersPane
                        .tabItem { Label(FlitSettingsTab.pickers.title, systemImage: FlitSettingsTab.pickers.sfSymbol) }
                        .tag(FlitSettingsTab.pickers)

                    pluginsPane
                        .tabItem { Label(FlitSettingsTab.plugins.title, systemImage: FlitSettingsTab.plugins.sfSymbol) }
                        .tag(FlitSettingsTab.plugins)

                    shortcutsPane
                        .tabItem { Label(FlitSettingsTab.shortcuts.title, systemImage: FlitSettingsTab.shortcuts.sfSymbol) }
                        .tag(FlitSettingsTab.shortcuts)

                    aboutPane
                        .tabItem { Label(FlitSettingsTab.about.title, systemImage: FlitSettingsTab.about.sfSymbol) }
                        .tag(FlitSettingsTab.about)
                }
                .frame(width: 580, height: 480)
            }
        }
        .preferredColorScheme(resolvedColorScheme)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isAccessibilityTrusted = AXIsProcessTrusted()
            locationPermission = CoreLocationProvider.locationAuthorizationStatus()
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
        .onAppear {
            isAccessibilityTrusted = AXIsProcessTrusted()
            locationPermission = CoreLocationProvider.locationAuthorizationStatus()
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            refreshStats()
        }
        .onChange(of: navigationState.selectedTab) { _, newTab in
            if newTab != .general {
                stopRecording()
            }
            if newTab == .pickers || newTab == .about {
                refreshStats()
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    @ViewBuilder
    private var selectedPane: some View {
        switch navigationState.selectedTab {
        case .general: generalPane
        case .appearance: appearancePane
        case .pickers: pickersPane
        case .plugins: pluginsPane
        case .shortcuts: shortcutsPane
        case .about: aboutPane
        }
    }

    // MARK: - Tab 1: General

    private var generalPane: some View {
        let hotkeyManager = HotkeyManager.shared

        return Form {
            Section {
                Toggle(isOn: $settings.hotKeyEnabled) {
                    SettingLabel(
                        title: "Enable global shortcuts",
                        subtitle: "Summon Flit, Clipboard, or Emojis from any app or Space."
                    )
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        FlitShortcutField(
                            shortcut: settings.shortcut,
                            isRecording: recordingSlot == .launcher
                        ) {
                            if recordingSlot == .launcher {
                                stopRecording()
                            } else {
                                startRecording(for: .launcher)
                            }
                        }

                        Button {
                            stopRecording()
                            settings.shortcut = .optionSpace
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                        .disabled(settings.shortcut == .optionSpace)
                        .help("Reset to default shortcut (⌥ Space)")
                        .accessibilityLabel("Reset shortcut to Option Space")
                    }
                } label: {
                    SettingLabel(title: "Toggle launcher")
                }

                LabeledContent {
                    Picker("Quick preset", selection: presetBinding) {
                        ForEach(HotkeyShortcut.presets, id: \.self) { preset in
                            Text(preset.displayString).tag(preset as HotkeyShortcut?)
                        }
                        if !HotkeyShortcut.presets.contains(settings.shortcut) {
                            Text("Custom").tag(nil as HotkeyShortcut?)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .fixedSize()
                } label: {
                    SettingLabel(title: "Quick preset")
                }

                optionalShortcutRow(
                    title: "Open Clipboard",
                    slot: .clipboard,
                    shortcut: settings.clipboardShortcut,
                    onClear: {
                        stopRecording()
                        settings.clipboardShortcut = nil
                    }
                )

                optionalShortcutRow(
                    title: "Open Emojis",
                    slot: .emoji,
                    shortcut: settings.emojiShortcut,
                    onClear: {
                        stopRecording()
                        settings.emojiShortcut = nil
                    }
                )

                ForEach(HotkeySlot.allCases) { slot in
                    if let conflict = hotkeyManager.conflictMessage(for: slot) {
                        HStack(alignment: .center, spacing: 8) {
                            Label("\(slot.displayName): \(conflict)", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)

                            Spacer(minLength: 6)

                            Button("Keyboard Shortcuts…") {
                                openKeyboardShortcutsSettings()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            } header: {
                Text("Shortcuts")
            } footer: {
                Text("Changes save automatically. Flit listens for shortcuts even in the background. Press Delete while recording Clipboard or Emojis to clear.")
            }

            Section("Startup") {
                Toggle(
                    isOn: Binding(
                        get: { launchAtLogin },
                        set: { updateLaunchAtLogin($0) }
                    )
                ) {
                    if let launchAtLoginError {
                        SettingLabel(title: "Launch at login", verbatimSubtitle: launchAtLoginError)
                    } else {
                        SettingLabel(
                            title: "Launch at login",
                            subtitle: "Start Flit quietly in the menu bar when you sign in."
                        )
                    }
                }
            }

            Section("Permissions") {
                FlitPermissionRow(
                    symbol: "hand.raised.fill",
                    colors: [Color.blue, Color.indigo],
                    title: "Accessibility",
                    subtitle: isAccessibilityTrusted
                        ? "Auto-paste enabled for Emoji and Clipboard items."
                        : "Required to synthesize ⌘V paste. Items still copy safely.",
                    granted: isAccessibilityTrusted,
                    onCheckAgain: { isAccessibilityTrusted = AXIsProcessTrusted() },
                    onOpenSettings: openAccessibilitySettings
                )

                FlitPermissionRow(
                    symbol: "location.fill",
                    colors: [Color.cyan, Color.blue],
                    title: "Location",
                    subtitle: locationPermission.isGranted
                        ? "Used only when you request local weather."
                        : "\(locationPermission.statusText). Requested only on demand for local weather.",
                    granted: locationPermission.isGranted,
                    onCheckAgain: { locationPermission = CoreLocationProvider.locationAuthorizationStatus() },
                    onOpenSettings: openLocationSettings
                )
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var presetBinding: Binding<HotkeyShortcut?> {
        Binding(
            get: {
                HotkeyShortcut.presets.contains(settings.shortcut) ? settings.shortcut : nil
            },
            set: { newValue in
                guard let newValue else { return }
                stopRecording()
                settings.shortcut = newValue
            }
        )
    }

    // MARK: - Tab 2: Appearance

    private var appearancePane: some View {
        let previewPalette = FlitPalette.forScheme(effectiveColorScheme)

        return Form {
            Section("Window") {
                LabeledContent("Theme") {
                    Picker("Theme", selection: $settings.appearancePreference) {
                        ForEach(AppearancePreference.allCases, id: \.self) { pref in
                            Text(pref.displayName).tag(pref)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }

                CompactCapsulePreviewRow(
                    palette: previewPalette,
                    isLight: effectiveColorScheme == .light,
                    shortcutDisplay: settings.shortcut.displayString
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            }

            Section("Menu Bar") {
                LabeledContent("Menu bar icon") {
                    HStack(spacing: 10) {
                        menuBarPreviewGlyph
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                            )

                        Picker("Menu bar icon", selection: $settings.menuBarIconStyle) {
                            ForEach(MenuBarIconStyle.allCases, id: \.self) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private var menuBarPreviewGlyph: some View {
        switch settings.menuBarIconStyle {
        case .monochrome:
            if let image = FlitBrandAssets.menuBarTemplate {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
                    .foregroundStyle(.primary)
            } else {
                Image(systemName: "bird.fill")
                    .font(.system(size: 12))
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
                    .font(.system(size: 12))
                    .foregroundStyle(.cyan)
            }
        }
    }

    // MARK: - Tab 3: Pickers

    private var pickersPane: some View {
        let unpinnedCount = max(0, stats.clipboardItemCount - stats.clipboardPinnedCount)

        return Form {
            Section {
                LabeledContent {
                    Picker("Default layout", selection: $settings.defaultPresentationMode) {
                        ForEach(PrototypePresentationMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                } label: {
                    SettingLabel(
                        title: "Default layout",
                        subtitle: "Choose between the compact 4-row dropdown and rich grid or split preview."
                    )
                }
            } header: {
                Text("Emoji & Clipboard")
            } footer: {
                Text("Press ⌘G while viewing Emojis or Clipboard to switch live.")
            }

            Section("Weather") {
                LabeledContent {
                    Picker("Temperature", selection: $settings.temperatureUnit) {
                        ForEach(TemperatureUnit.allCases) { unit in
                            Text(unit.displayName).tag(unit)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                } label: {
                    SettingLabel(
                        title: "Temperature",
                        subtitle: "Toggle live on any weather card with ⌘U."
                    )
                }
            }

            Section("Application Index") {
                LabeledContent {
                    Picker("Show apps in", selection: $settings.appSearchScope) {
                        ForEach(AppSearchScope.allCases, id: \.self) { scope in
                            Text(scope.displayName).tag(scope)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                } label: {
                    SettingLabel(
                        title: "Show apps in",
                        subtitle: "Show apps directly in first search, or only inside the Open action."
                    )
                }

                LabeledContent("Indexed applications") {
                    HStack(spacing: 8) {
                        Text("\(stats.indexedAppCount)")
                            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Label("Live", systemImage: "circle.fill")
                            .labelStyle(DotLabelStyle(color: .green))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.green)
                    }
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        if isRebuildingIndex {
                            ProgressView()
                                .controlSize(.small)
                        } else if let indexFeedback {
                            Text(indexFeedback)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Rebuild Index") {
                            rebuildIndex()
                        }
                        .controlSize(.small)
                        .disabled(isRebuildingIndex || onRebuildIndex == nil)
                    }
                } label: {
                    SettingLabel(title: "Search index")
                }
            }

            Section("Clipboard History") {
                LabeledContent("Saved items") {
                    Text("\(stats.clipboardItemCount) total · \(stats.clipboardPinnedCount) pinned")
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        if let clipboardFeedback {
                            Text(clipboardFeedback)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Clear Unpinned") {
                            clearUnpinnedClipboard()
                        }
                        .controlSize(.small)
                        .disabled(onClearUnpinnedClipboard == nil || unpinnedCount == 0)
                    }
                } label: {
                    SettingLabel(title: "History")
                }

                LabeledContent {
                    Button("Add App…") {
                        isShowingClipboardAppPicker = true
                    }
                    .controlSize(.small)
                } label: {
                    SettingLabel(
                        title: "Hidden apps",
                        subtitle: "Copies from these apps are ignored and hidden from clipboard history."
                    )
                }

                if !settings.excludedClipboardApps.isEmpty {
                    ForEach(settings.excludedClipboardApps) { app in
                        HStack(spacing: 9) {
                            ClipboardAppIconView(app: app)
                                .frame(width: 20, height: 20)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                Text(app.bundleIdentifier)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Button {
                                settings.excludedClipboardApps.removeAll {
                                    $0.bundleIdentifier.caseInsensitiveCompare(app.bundleIdentifier) == .orderedSame
                                }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Stop hiding \(app.name) from clipboard history")
                            .accessibilityLabel("Remove \(app.name) from hidden clipboard apps")
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .sheet(isPresented: $isShowingClipboardAppPicker) {
            ClipboardExcludedAppPickerSheet(
                excludedApps: $settings.excludedClipboardApps,
                loadInstalledApps: loadInstalledApps
            )
        }
    }

    // MARK: - Tab 4: Plugins

    private var pluginsPane: some View {
        PluginsSettingsView(
            pluginManager: pluginManager,
            pluginRegistryClient: pluginRegistryClient,
            pluginSettingsStore: pluginSettingsStore,
            focusedPluginID: $navigationState.focusedPluginID
        )
    }

    // MARK: - Tab 5: Shortcuts

    private var shortcutsPane: some View {
        var navRows: [(keys: [String], description: String)] = [
            (keycapTokens(for: settings.shortcut), "Toggle Flit launcher")
        ]
        if let clipboardShortcut = settings.clipboardShortcut {
            navRows.append((keycapTokens(for: clipboardShortcut), "Open Clipboard"))
        }
        if let emojiShortcut = settings.emojiShortcut {
            navRows.append((keycapTokens(for: emojiShortcut), "Open Emojis"))
        }
        navRows.append(contentsOf: [
            (keys: ["Tab"], description: "Lock action into dual pill"),
            (keys: ["↵"], description: "Run action or copy result"),
            (keys: ["⌫"], description: "Unlock pill or step back"),
            (keys: ["⌘", "G"], description: "Switch Compact ↔ Rich"),
            (keys: ["⌘", "C"], description: "Copy clipboard item"),
            (keys: ["Esc"], description: "Collapse, unlock, or dismiss")
        ])

        let examples: [(query: String, description: String)] = [
            ("antigravity", "Direct app launch"),
            ("240*12", "Inline calculator"),
            ("100 usd to gbp", "Convert currencies live"),
            ("3pm pst", "Convert time to local time"),
            ("time", "World clock by city or country"),
            ("weather", "Live weather & 5-day forecast"),
            ("emoji", "Emoji picker"),
            ("clip", "Clipboard history"),
            ("caffeinate", "Keep Mac awake"),
            ("settings", "Open Flit Settings"),
            ("open with", "Finder target action")
        ]

        return Form {
            Section("Navigation") {
                ForEach(Array(navRows.enumerated()), id: \.offset) { _, row in
                    LabeledContent(row.description) {
                        HStack(spacing: 4) {
                            ForEach(Array(row.keys.enumerated()), id: \.offset) { _, key in
                                FlitKeycapBadge(label: key)
                            }
                        }
                    }
                }
            }

            Section("Omnibox Examples") {
                ForEach(examples, id: \.query) { example in
                    LabeledContent {
                        Text(example.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } label: {
                        Text(example.query)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Tab 5: About

    private var aboutPane: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    if let logo = FlitBrandAssets.logo {
                        Image(nsImage: logo)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    } else {
                        Image(systemName: "bird.fill")
                            .font(.system(size: 32))
                            .frame(width: 56, height: 56)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Flit")
                            .font(.title2.weight(.semibold))
                        Text("Version \(appVersion) (\(appBuild))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Fast two-stage Liquid Glass launcher.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()
                }
                .padding(.vertical, 6)
            }

            Section {
                LabeledContent("Platform", value: "macOS 26 · Swift 6")
                LabeledContent("Hotkey", value: settings.shortcut.displayString)
                if let onOpenLauncher {
                    LabeledContent("Launcher") {
                        Button("Open Flit") {
                            onOpenLauncher()
                        }
                        .controlSize(.small)
                    }
                }
            }

            if let updates {
                Section("Updates") {
                    Toggle(
                        "Automatically check for updates",
                        isOn: Binding(
                            get: { updates.automaticallyChecksForUpdates },
                            set: { updates.automaticallyChecksForUpdates = $0 }
                        )
                    )
                    LabeledContent {
                        Button("Check for Updates…") {
                            updates.checkForUpdates()
                        }
                        .controlSize(.small)
                        .disabled(!updates.canCheckForUpdates)
                    } label: {
                        if let lastChecked = updates.lastUpdateCheckDate {
                            SettingLabel(
                                title: "Manual check",
                                verbatimSubtitle: "Last checked \(lastChecked.formatted(date: .abbreviated, time: .shortened))"
                            )
                        } else {
                            SettingLabel(
                                title: "Manual check",
                                subtitle: updates.isSparkleAvailable ? "Uses Sparkle 2 over HTTPS" : "Available in packaged app builds"
                            )
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Actions & Helpers

    private func keycapTokens(for shortcut: HotkeyShortcut) -> [String] {
        var tokens: [String] = []
        if shortcut.carbonModifiers & UInt32(controlKey) != 0 { tokens.append("⌃") }
        if shortcut.carbonModifiers & UInt32(optionKey) != 0 { tokens.append("⌥") }
        if shortcut.carbonModifiers & UInt32(shiftKey) != 0 { tokens.append("⇧") }
        if shortcut.carbonModifiers & UInt32(cmdKey) != 0 { tokens.append("⌘") }
        tokens.append(HotkeyShortcut.keyName(for: shortcut.keyCode))
        return tokens
    }

    private func refreshStats() {
        guard let loadStats else { return }
        Task {
            let loaded = await loadStats()
            await MainActor.run {
                self.stats = loaded
            }
        }
    }

    private func rebuildIndex() {
        guard let onRebuildIndex, !isRebuildingIndex else { return }
        isRebuildingIndex = true
        indexFeedback = nil
        Task {
            let count = await onRebuildIndex()
            await MainActor.run {
                self.stats.indexedAppCount = count
                self.isRebuildingIndex = false
                self.indexFeedback = "Rebuilt (\(count))"
            }
        }
    }

    private func clearUnpinnedClipboard() {
        guard let onClearUnpinnedClipboard else { return }
        onClearUnpinnedClipboard()
        clipboardFeedback = "Cleared"
        refreshStats()
    }

    private func updateLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            launchAtLoginError = "Move Flit.app to /Applications to enable Launch at Login."
        }
    }

    @ViewBuilder
    private func optionalShortcutRow(
        title: LocalizedStringKey,
        slot: HotkeySlot,
        shortcut: HotkeyShortcut?,
        onClear: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                FlitOptionalShortcutField(
                    shortcut: shortcut,
                    isRecording: recordingSlot == slot
                ) {
                    if recordingSlot == slot {
                        stopRecording()
                    } else {
                        startRecording(for: slot)
                    }
                }

                Button(action: onClear) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .disabled(shortcut == nil)
                .opacity(shortcut == nil ? 0.35 : 1.0)
                .help("Clear shortcut")
                .accessibilityLabel("Clear shortcut for \(slot.displayName)")
            }
        } label: {
            SettingLabel(title: title)
        }
    }

    private func startRecording(for slot: HotkeySlot) {
        stopRecording()
        recordingSlot = slot
        HotkeyManager.shared.pauseForRecording()

        recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = Int(event.keyCode)

            if keyCode == kVK_Escape {
                stopRecording()
                return nil
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let carbonMods = HotkeyShortcut.carbonModifiers(from: flags)

            if carbonMods == 0,
               (keyCode == kVK_Delete || keyCode == kVK_ForwardDelete),
               slot != .launcher {
                switch slot {
                case .clipboard:
                    settings.clipboardShortcut = nil
                case .emoji:
                    settings.emojiShortcut = nil
                case .launcher:
                    break
                }
                stopRecording()
                return nil
            }

            guard carbonMods != 0 else {
                return nil
            }

            let recorded = HotkeyShortcut(keyCode: UInt32(keyCode), carbonModifiers: carbonMods)
            switch slot {
            case .launcher:
                settings.shortcut = recorded
            case .clipboard:
                settings.clipboardShortcut = recorded
            case .emoji:
                settings.emojiShortcut = recorded
            }
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor = recordingMonitor {
            NSEvent.removeMonitor(monitor)
            recordingMonitor = nil
        }
        if recordingSlot != nil {
            recordingSlot = nil
            HotkeyManager.shared.resumeAfterRecording()
        }
    }

    private func openAccessibilitySettings() {
        PasteController.requestAccessibilityPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openLocationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openKeyboardShortcutsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Corvanib-Style Native Helpers

private struct SettingLabel: View {
    let title: LocalizedStringKey
    var subtitle: Text?

    init(title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil) {
        self.title = title
        self.subtitle = subtitle.map { Text($0) }
    }

    init(title: LocalizedStringKey, verbatimSubtitle: String) {
        self.title = title
        self.subtitle = Text(verbatim: verbatimSubtitle)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let subtitle {
                subtitle
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct DotLabelStyle: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            configuration.title
        }
    }
}

private struct FlitKeycapBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct FlitShortcutField: View {
    let shortcut: HotkeyShortcut
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isRecording {
                    Text("Press a key…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                } else {
                    ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                        FlitKeycapBadge(label: token)
                    }
                    Text("Click to record")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isRecording ? Color.accentColor : .clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Recording shortcut, press a key" : "Record shortcut")
        .accessibilityValue(shortcut.displayString)
        .help(isRecording ? "Press a modifier + key combination. Esc cancels." : "Click, then press the shortcut you want.")
    }

    private var tokens: [String] {
        var result: [String] = []
        if shortcut.carbonModifiers & UInt32(controlKey) != 0 { result.append("⌃") }
        if shortcut.carbonModifiers & UInt32(optionKey) != 0 { result.append("⌥") }
        if shortcut.carbonModifiers & UInt32(shiftKey) != 0 { result.append("⇧") }
        if shortcut.carbonModifiers & UInt32(cmdKey) != 0 { result.append("⌘") }
        result.append(HotkeyShortcut.keyName(for: shortcut.keyCode))
        return result
    }
}

private struct FlitOptionalShortcutField: View {
    let shortcut: HotkeyShortcut?
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isRecording {
                    Text("Press a key…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                } else if let shortcut {
                    ForEach(Array(tokens(for: shortcut).enumerated()), id: \.offset) { _, token in
                        FlitKeycapBadge(label: token)
                    }
                    Text("Click to change")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                } else {
                    Text("Not set · Click to record")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isRecording ? Color.accentColor : .clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Recording shortcut, press a key" : "Record optional shortcut")
        .accessibilityValue(shortcut?.displayString ?? "Not set")
        .help(isRecording ? "Press a modifier + key combination. Esc cancels, Delete clears." : "Click, then press the shortcut you want.")
    }

    private func tokens(for shortcut: HotkeyShortcut) -> [String] {
        var result: [String] = []
        if shortcut.carbonModifiers & UInt32(controlKey) != 0 { result.append("⌃") }
        if shortcut.carbonModifiers & UInt32(optionKey) != 0 { result.append("⌥") }
        if shortcut.carbonModifiers & UInt32(shiftKey) != 0 { result.append("⇧") }
        if shortcut.carbonModifiers & UInt32(cmdKey) != 0 { result.append("⌘") }
        result.append(HotkeyShortcut.keyName(for: shortcut.keyCode))
        return result
    }
}

private struct ClipboardAppIconView: View {
    let app: ClipboardExcludedApp

    var body: some View {
        if let icon = resolvedIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
    }

    private var resolvedIcon: NSImage? {
        if let path = app.path, FileManager.default.fileExists(atPath: path) {
            return NSWorkspace.shared.icon(forFile: path)
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIdentifier) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return nil
    }
}

private struct ClipboardExcludedAppPickerSheet: View {
    @Binding var excludedApps: [ClipboardExcludedApp]
    let loadInstalledApps: (@Sendable () async -> [AppIndexProvider.IndexedEntry])?

    @Environment(\.dismiss) private var dismiss
    @State private var installedApps: [ClipboardExcludedApp] = []
    @State private var searchText: String = ""
    @State private var isLoading: Bool = false

    private var excludedIDs: Set<String> {
        Set(excludedApps.map { $0.bundleIdentifier.lowercased() })
    }

    private var filteredApps: [ClipboardExcludedApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return installedApps }
        return installedApps.filter {
            $0.name.lowercased().contains(query) || $0.bundleIdentifier.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Hide Apps from Clipboard")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("\(excludedApps.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField("Search apps…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            Divider()

            if isLoading && installedApps.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading installed apps…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredApps.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "app.dashed")
                        .font(.system(size: 24))
                        .foregroundStyle(.tertiary)
                    Text(installedApps.isEmpty ? "No apps found." : "No matching apps.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredApps) { app in
                    let isSelected = excludedIDs.contains(app.bundleIdentifier.lowercased())
                    Button {
                        toggle(app)
                    } label: {
                        HStack(spacing: 10) {
                            ClipboardAppIconView(app: app)
                                .frame(width: 24, height: 24)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                Text(app.bundleIdentifier)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Color.accentColor)
                            } else {
                                Image(systemName: "circle")
                                    .font(.system(size: 15))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
            }

            Divider()

            HStack {
                Button("Choose App File…") {
                    chooseAppFile()
                }
                .controlSize(.small)

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 420, height: 420)
        .onAppear {
            loadApps()
        }
    }

    private func loadApps() {
        guard let loadInstalledApps else { return }
        isLoading = true
        Task {
            let entries = await loadInstalledApps()
            var seen = Set<String>()
            var mapped: [ClipboardExcludedApp] = []
            for entry in entries where entry.kind == .app {
                guard let bid = entry.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !bid.isEmpty else { continue }
                let key = bid.lowercased()
                guard seen.insert(key).inserted else { continue }
                mapped.append(ClipboardExcludedApp(bundleIdentifier: bid, name: entry.name, path: entry.path))
            }
            mapped.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            await MainActor.run {
                self.installedApps = mapped
                self.isLoading = false
            }
        }
    }

    private func toggle(_ app: ClipboardExcludedApp) {
        let key = app.bundleIdentifier.lowercased()
        if let idx = excludedApps.firstIndex(where: { $0.bundleIdentifier.lowercased() == key }) {
            excludedApps.remove(at: idx)
        } else {
            excludedApps.append(app)
            excludedApps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    private func chooseAppFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = "Add App"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let bundle = Bundle(url: url)
        let bundleID = bundle?.bundleIdentifier
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleIdentifier") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let app = ClipboardExcludedApp(bundleIdentifier: bundleID, name: name, path: url.path)
        if !excludedIDs.contains(app.bundleIdentifier.lowercased()) {
            excludedApps.append(app)
            excludedApps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }
}

private struct FlitPermissionRow: View {
    let symbol: String
    let colors: [Color]
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let granted: Bool
    let onCheckAgain: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(
                    LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .accessibilityHidden(true)

            SettingLabel(title: title, subtitle: subtitle)

            Spacer(minLength: 8)

            if granted {
                Label("Granted", systemImage: "circle.fill")
                    .labelStyle(DotLabelStyle(color: .green))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.green)
            } else {
                HStack(spacing: 6) {
                    Button("Check Again", action: onCheckAgain)
                        .controlSize(.small)
                    Button("Open Settings", action: onOpenSettings)
                        .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct CompactCapsulePreviewRow: View {
    let palette: FlitPalette
    let isLight: Bool
    let shortcutDisplay: String

    var body: some View {
        ZStack {
            LinearGradient(
                colors: isLight
                    ? [
                        Color(.sRGB, red: 224/255, green: 229/255, blue: 238/255, opacity: 1),
                        Color(.sRGB, red: 206/255, green: 213/255, blue: 226/255, opacity: 1)
                    ]
                    : [
                        Color(.sRGB, red: 24/255, green: 25/255, blue: 30/255, opacity: 1),
                        Color(.sRGB, red: 12/255, green: 13/255, blue: 17/255, opacity: 1)
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                    Text("Open with")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                }
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 17, style: .continuous).fill(palette.pillLockedBg))
                .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(palette.pillLockedBorder, lineWidth: 1))

                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                    Text("Figma")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                    Image(systemName: "return")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(palette.badgeReadyBg))
                        .overlay(Circle().strokeBorder(palette.badgeReadyBorder, lineWidth: 1))
                }
                .padding(.leading, 11)
                .padding(.trailing, 7)
                .frame(width: 196, height: 34)
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: 17, style: .continuous)
                            .fill(palette.pillFocusBg)
                        BayerDitherView(style: .pillFocus, opacity: 1.0, animated: false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                }
                .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(palette.pillFocusBorder, lineWidth: 1))
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 23, style: .continuous).fill(palette.capsuleBg))
            .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous).strokeBorder(palette.capsuleBorder, lineWidth: 1))
            .overlay(SpecularTopHighlight(cornerRadius: 23, color: palette.capsuleSpecular))
            .shadow(color: palette.capsuleShadow.opacity(isLight ? 0.55 : 0.78), radius: 14, x: 0, y: 10)

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Text(shortcutDisplay)
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(isLight ? Color.black.opacity(0.45) : Color.white.opacity(0.40))
                        .padding(6)
                }
            }
        }
        .frame(height: 104)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
