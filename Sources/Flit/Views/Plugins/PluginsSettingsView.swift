import AppKit
import FlitCore
import SwiftUI

/// Native macOS Preferences pane for managing installed Flit plugins and
/// browsing/installing verified extensions from the plugin marketplace.
public struct PluginsSettingsView: View {
    public let pluginManager: PluginManager?
    public let pluginRegistryClient: PluginRegistryClient?
    public let pluginSettingsStore: PluginSettingsStore?
    @Binding public var focusedPluginID: String?

    private enum PaneSection: String, CaseIterable, Identifiable {
        case installed = "Installed"
        case marketplace = "Marketplace"
        var id: String { rawValue }
    }

    @State private var activeSection: PaneSection = .installed

    // Installed state
    @State private var expandedSettingsIDs: Set<String> = []
    @State private var settingsRevision: Int = 0
    @State private var pluginPendingUninstall: InstalledPluginRecord?
    @State private var actionError: String?
    @State private var statusBanner: String?

    // Marketplace state
    @State private var registryIndex: PluginRegistryIndex?
    @State private var isLoadingRegistry: Bool = false
    @State private var isCheckingUpdates: Bool = false
    @State private var registryError: String?
    @State private var searchText: String = ""
    @State private var selectedCategory: String = "All"
    @State private var pendingInstallEntry: PluginRegistryEntry?
    @State private var installingPluginID: String?
    @State private var hasAttemptedMarketplaceLoad: Bool = false

    public init(
        pluginManager: PluginManager? = nil,
        pluginRegistryClient: PluginRegistryClient? = nil,
        pluginSettingsStore: PluginSettingsStore? = nil,
        focusedPluginID: Binding<String?> = .constant(nil)
    ) {
        self.pluginManager = pluginManager
        self.pluginRegistryClient = pluginRegistryClient
        self.pluginSettingsStore = pluginSettingsStore
        self._focusedPluginID = focusedPluginID
    }

    private var installedPlugins: [InstalledPluginRecord] {
        pluginManager?.installedPlugins ?? []
    }

    private var installedByID: [String: InstalledPluginRecord] {
        Dictionary(installedPlugins.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var marketplaceCategories: [String] {
        let preferred = ["Productivity", "Developer", "Web", "Utilities", "System"]
        let present = Set((registryIndex?.plugins ?? []).map(\.category).filter { !$0.isEmpty })
        var ordered = ["All"]
        for category in preferred where present.contains(category) {
            ordered.append(category)
        }
        for category in present.sorted() where !ordered.contains(category) {
            ordered.append(category)
        }
        return ordered
    }

    private var filteredMarketplaceEntries: [PluginRegistryEntry] {
        let entries = registryIndex?.plugins ?? []
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return entries.filter { entry in
            if selectedCategory != "All" && entry.category != selectedCategory {
                return false
            }
            if query.isEmpty {
                return true
            }
            return entry.name.lowercased().contains(query)
                || entry.id.lowercased().contains(query)
                || entry.description.lowercased().contains(query)
                || entry.author.lowercased().contains(query)
                || entry.category.lowercased().contains(query)
                || entry.actions.contains { $0.lowercased().contains(query) }
        }
    }

    private var registryBaseURL: URL? {
        guard let raw = registryIndex?.baseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return URL(string: raw)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Segmented pane switcher
            HStack {
                Spacer()
                Picker("Plugins section", selection: $activeSection) {
                    ForEach(PaneSection.allCases) { section in
                        Text(section.rawValue).tag(section)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 240)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()

            Group {
                switch activeSection {
                case .installed:
                    installedTab
                case .marketplace:
                    marketplaceTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            syncExpandedSettingsForFocusAndRequirements()
        }
        .onChange(of: focusedPluginID) { _, newValue in
            guard let newValue, !newValue.isEmpty else { return }
            activeSection = .installed
            expandedSettingsIDs.insert(newValue)
        }
        .onChange(of: installedPlugins.map(\.id)) { _, _ in
            syncExpandedSettingsForFocusAndRequirements()
        }
        .onChange(of: activeSection) { _, section in
            if section == .marketplace && !hasAttemptedMarketplaceLoad {
                loadRegistry(forceRefresh: false)
            }
        }
        .sheet(item: $pendingInstallEntry) { entry in
            PluginInstallConfirmationSheet(
                entry: entry,
                isInstalling: installingPluginID == entry.id,
                errorMessage: actionError,
                onCancel: {
                    actionError = nil
                    pendingInstallEntry = nil
                },
                onConfirm: {
                    installMarketplaceEntry(entry)
                }
            )
        }
        .alert(
            "Uninstall Plugin?",
            isPresented: Binding(
                get: { pluginPendingUninstall != nil },
                set: { if !$0 { pluginPendingUninstall = nil } }
            ),
            presenting: pluginPendingUninstall
        ) { record in
            Button("Cancel", role: .cancel) {
                pluginPendingUninstall = nil
            }
            Button("Uninstall", role: .destructive) {
                uninstall(record)
            }
        } message: { record in
            Text("This removes \"\(record.manifest.name)\", its saved settings, and any Keychain secrets stored for it.")
        }
    }

    // MARK: - Installed Tab

    private var installedTab: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 8) {
                let count = installedPlugins.count
                Text(count == 1 ? "1 plugin installed" : "\(count) plugins installed")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    reloadAllPlugins()
                } label: {
                    Label("Reload All", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(pluginManager == nil)

                Button {
                    openPluginsFolder()
                } label: {
                    Label("Open Plugins Folder", systemImage: "folder")
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            Divider()

            if let managerError = pluginManager?.lastError, !managerError.isEmpty {
                inlineNoticeBanner(text: managerError, isError: true) {
                    // Display only; clears on next manager reload
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            } else if let actionError, pendingInstallEntry == nil {
                inlineNoticeBanner(text: actionError, isError: true) {
                    self.actionError = nil
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            } else if let statusBanner {
                inlineNoticeBanner(text: statusBanner, isError: false) {
                    self.statusBanner = nil
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

            if pluginManager == nil {
                emptyStateView(
                    symbol: "puzzlepiece.extension",
                    title: "Plugin Manager Unavailable",
                    message: "Open Preferences from the Flit menu bar icon to manage plugins."
                )
            } else if installedPlugins.isEmpty {
                emptyStateView(
                    symbol: "puzzlepiece.extension",
                    title: "No Plugins Installed",
                    message: "Browse the Marketplace to install zero-build JSON and JavaScript plugins, or drop a plugin folder into your Plugins directory.",
                    primaryTitle: "Browse Marketplace",
                    primaryAction: { activeSection = .marketplace }
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(installedPlugins) { record in
                                pluginCard(for: record)
                                    .id(record.id)
                            }
                        }
                        .padding(16)
                    }
                    .onAppear {
                        if let focusedPluginID,
                           installedPlugins.contains(where: { $0.id == focusedPluginID }) {
                            DispatchQueue.main.async {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo(focusedPluginID, anchor: .top)
                                }
                            }
                        }
                    }
                    .onChange(of: focusedPluginID) { _, newValue in
                        guard let newValue,
                              installedPlugins.contains(where: { $0.id == newValue }) else { return }
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(newValue, anchor: .top)
                        }
                    }
                }
            }
        }
    }

    private func pluginCard(for record: InstalledPluginRecord) -> some View {
        // Read settingsRevision so UI badges & fields stay synchronized after edits.
        let _ = settingsRevision
        let missingRequired = pluginSettingsStore?.missingRequiredSettings(for: record.manifest) ?? []
        let hasSettings = !record.manifest.settings.isEmpty
        let hasMissing = !missingRequired.isEmpty
        let isSettingsExpanded = expandedSettingsIDs.contains(record.id) || focusedPluginID == record.id || hasMissing
        let isLocal = isLocalSource(record.source)
        let declaresExecLocal = record.manifest.permissions.contains { PluginPermission.parse($0)?.isLocalOnly == true }
        let isFocused = focusedPluginID == record.id

        return VStack(alignment: .leading, spacing: 10) {
            // Header row
            HStack(alignment: .top, spacing: 10) {
                FlitIconView(
                    spec: PluginIconResolver.resolve(record.manifest.icon, pluginDirectory: record.directoryURL),
                    size: 22,
                    tint: .primary
                )
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(record.manifest.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)

                        Text("v\(record.manifest.version)")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)

                        sourceBadge(for: record.source)

                        if hasMissing {
                            HStack(spacing: 3) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 9))
                                Text("Setup required")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                        }
                    }

                    if !record.manifest.description.isEmpty {
                        Text(record.manifest.description)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)

                Toggle(
                    "Enable \(record.manifest.name)",
                    isOn: Binding(
                        get: { record.isEnabled },
                        set: { pluginManager?.setEnabled(id: record.id, $0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            // Permission chips
            if !record.manifest.permissions.isEmpty {
                PluginPermissionFlow(permissions: record.manifest.permissions)
            }

            // Optional L1 app suppression toggle when plugin replaces built-in apps
            let hiddenApps = PluginManager.effectiveHiddenApps(for: record.manifest)
            if !hiddenApps.isEmpty {
                Toggle(
                    isOn: Binding(
                        get: { record.hideAppsInFirstSearch },
                        set: { pluginManager?.setHideAppsInFirstSearch(id: record.id, $0) }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Hide matching apps from first search")
                            .font(.system(size: 11.5, weight: .medium))
                        Text("Suppresses \(hiddenApps.joined(separator: ", ")) in stage-1 search while keeping them in Open.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.vertical, 2)
            }

            // Pending update approval banner
            if let pending = record.pendingUpdate {
                pendingUpdateBanner(record: record, pending: pending)
            }

            // Local shell execution opt-in
            if isLocal && declaresExecLocal {
                HStack(spacing: 8) {
                    Toggle(
                        isOn: Binding(
                            get: { record.localExecApproved },
                            set: { pluginManager?.setLocalExecApproved(id: record.id, $0) }
                        )
                    ) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Allow local shell commands (exec:local)")
                                .font(.system(size: 11.5, weight: .medium))
                            Text("Only enable for local plugins you wrote and trust.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
                )
            }

            // Inline settings form
            if hasSettings {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        toggleSettingsExpanded(for: record.id, currentlyExpanded: isSettingsExpanded)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isSettingsExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Settings")
                                .font(.system(size: 11.5, weight: .semibold))
                            if hasMissing {
                                Text("(\(missingRequired.count) required)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.orange)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)

                    if isSettingsExpanded {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(record.manifest.settings) { schema in
                                pluginSettingRow(record: record, schema: schema)
                            }
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.035))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
                        )
                    }
                }
            }

            // Footer row
            HStack(spacing: 10) {
                if !record.manifest.author.isEmpty {
                    Text("by \(record.manifest.author)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }

                Text(record.manifest.entry != nil ? "JavaScript" : "Declarative")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())

                Spacer()

                if isLocal {
                    Button("Reload") {
                        pluginManager?.reloadPlugin(id: record.id)
                        statusBanner = "Reloaded \(record.manifest.name)."
                    }
                    .controlSize(.small)
                }

                Button("Uninstall", role: .destructive) {
                    pluginPendingUninstall = record
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isFocused ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.10),
                    lineWidth: isFocused ? 1.5 : 1
                )
        )
    }

    private func pendingUpdateBanner(
        record: InstalledPluginRecord,
        pending: PluginPendingUpdate
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .foregroundStyle(.orange)
                Text("Update v\(pending.version) requires permission approval")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
            }

            if !pending.addedPermissions.isEmpty {
                Text("New permissions requested:")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                PluginPermissionFlow(permissions: pending.addedPermissions)
            }

            HStack(spacing: 8) {
                Button("Approve & Update") {
                    approvePendingUpdate(for: record)
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)

                Button("Dismiss") {
                    pluginManager?.setPendingUpdate(id: record.id, nil)
                }
                .controlSize(.small)

                Spacer()
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func pluginSettingRow(
        record: InstalledPluginRecord,
        schema: PluginSettingSchema
    ) -> some View {
        let currentValue = pluginSettingsStore?.value(
            forKey: schema.key,
            pluginID: record.id,
            schema: schema
        ) ?? ""
        let isEmptyRequired = schema.required && currentValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(schema.label)
                    .font(.system(size: 11.5, weight: .medium))
                if schema.required {
                    Text("*")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(isEmptyRequired ? Color.orange : Color.secondary)
                }
                if isEmptyRequired {
                    Text("Required")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.orange)
                }
                Spacer()
                if schema.type == .secret && !currentValue.isEmpty {
                    Label("Saved in Keychain", systemImage: "key.fill")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.green)
                }
            }

            switch schema.type {
            case .string:
                TextField(
                    schema.placeholder ?? "",
                    text: stringSettingBinding(pluginID: record.id, schema: schema, isSecret: false)
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)

            case .folder:
                HStack(spacing: 6) {
                    TextField(
                        schema.placeholder ?? "/path/to/folder",
                        text: stringSettingBinding(pluginID: record.id, schema: schema, isSecret: false)
                    )
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)

                    Button("Choose…") {
                        chooseFolder(for: record.id, schema: schema, currentPath: currentValue)
                    }
                    .controlSize(.small)
                }

            case .secret:
                HStack(spacing: 6) {
                    SecureField(
                        schema.placeholder ?? "Enter secret token",
                        text: stringSettingBinding(pluginID: record.id, schema: schema, isSecret: true)
                    )
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)

                    if !currentValue.isEmpty {
                        Button("Clear") {
                            saveSetting(nil, pluginID: record.id, key: schema.key, isSecret: true)
                        }
                        .controlSize(.small)
                    }
                }

            case .toggle:
                Toggle(
                    schema.placeholder ?? schema.label,
                    isOn: Binding(
                        get: {
                            let normalized = currentValue.lowercased()
                            return normalized == "true" || normalized == "1" || normalized == "yes"
                        },
                        set: { newValue in
                            saveSetting(newValue ? "true" : "false", pluginID: record.id, key: schema.key, isSecret: false)
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)

            case .select:
                let options = schema.options ?? []
                Picker(schema.label, selection: stringSettingBinding(pluginID: record.id, schema: schema, isSecret: false)) {
                    if !options.contains(currentValue) && !currentValue.isEmpty {
                        Text(currentValue).tag(currentValue)
                    }
                    ForEach(options, id: \.self) { option in
                        Text(option).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: 260, alignment: .leading)
            }

            if let helpText = schema.helpText, !helpText.isEmpty {
                Text(helpText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Marketplace Tab

    private var marketplaceTab: some View {
        VStack(spacing: 0) {
            // Search & refresh toolbar
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField("Search plugins…", text: $searchText)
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
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )

                    Button {
                        checkForUpdatesAndRefresh()
                    } label: {
                        HStack(spacing: 4) {
                            if isCheckingUpdates || isLoadingRegistry {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text(installedPlugins.contains { !isLocalSource($0.source) } ? "Check for Updates" : "Refresh")
                        }
                    }
                    .controlSize(.small)
                    .disabled(pluginRegistryClient == nil || isLoadingRegistry || isCheckingUpdates)
                }

                // Category filter pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(marketplaceCategories, id: \.self) { category in
                            let isSelected = selectedCategory == category
                            Button {
                                selectedCategory = category
                            } label: {
                                Text(category)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.07))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            Divider()

            if let statusBanner {
                inlineNoticeBanner(text: statusBanner, isError: false) {
                    self.statusBanner = nil
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

            if pluginRegistryClient == nil {
                emptyStateView(
                    symbol: "wifi.slash",
                    title: "Marketplace Unavailable",
                    message: "No registry client is configured for this Preferences window."
                )
            } else if isLoadingRegistry && registryIndex == nil {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Loading plugin catalog…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let registryError, registryIndex == nil {
                emptyStateView(
                    symbol: "wifi.exclamationmark",
                    title: "Unable to Load Marketplace",
                    message: registryError,
                    primaryTitle: "Retry",
                    primaryAction: { loadRegistry(forceRefresh: true) }
                )
            } else if filteredMarketplaceEntries.isEmpty {
                emptyStateView(
                    symbol: "magnifyingglass",
                    title: (registryIndex?.plugins.isEmpty ?? true) ? "Catalog Is Empty" : "No Matching Plugins",
                    message: (registryIndex?.plugins.isEmpty ?? true)
                        ? "No marketplace plugins were returned by the registry."
                        : "Try clearing your search query or choosing another category.",
                    primaryTitle: (searchText.isEmpty && selectedCategory == "All") ? "Refresh" : "Clear Filters",
                    primaryAction: {
                        if searchText.isEmpty && selectedCategory == "All" {
                            loadRegistry(forceRefresh: true)
                        } else {
                            searchText = ""
                            selectedCategory = "All"
                        }
                    }
                )
            } else {
                if let registryError {
                    inlineNoticeBanner(text: "Showing cached catalog — \(registryError)", isError: true) {
                        self.registryError = nil
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                }

                ScrollView {
                    LazyVStack(spacing: 9) {
                        ForEach(filteredMarketplaceEntries) { entry in
                            marketplaceRow(entry)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func marketplaceRow(_ entry: PluginRegistryEntry) -> some View {
        let installed = installedByID[entry.id]
        let hasUpdateAvailable = installed.map {
            PluginRegistryClient.isNewerVersion(entry.version, than: $0.manifest.version)
        } ?? false

        return HStack(alignment: .top, spacing: 11) {
            FlitIconView(
                spec: PluginIconResolver.resolve(entry.icon, pluginDirectory: nil),
                size: 22,
                tint: .primary
            )
            .frame(width: 34, height: 34)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    Text("v\(entry.version)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)

                    if entry.hasJS {
                        Text("JS")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                    }

                    Text(entry.category)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                if !entry.description.isEmpty {
                    Text(entry.description)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    if !entry.author.isEmpty {
                        Text("by \(entry.author)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                    if !entry.permissions.isEmpty {
                        PluginPermissionFlow(permissions: entry.permissions)
                    } else {
                        Text("No special permissions")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.green)
                    }
                }
                .padding(.top, 1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 6) {
                if let installed {
                    if installed.pendingUpdate != nil {
                        Button("Review Update") {
                            activeSection = .installed
                            focusedPluginID = installed.id
                        }
                        .controlSize(.small)
                    } else if hasUpdateAvailable {
                        Button("Update") {
                            actionError = nil
                            pendingInstallEntry = entry
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .disabled(pluginManager == nil)
                    } else {
                        Label("Installed", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.green)
                    }
                } else {
                    Button("Install") {
                        actionError = nil
                        pendingInstallEntry = entry
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(pluginManager == nil)
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
    }

    // MARK: - Subviews

    private func sourceBadge(for source: PluginInstallSource) -> some View {
        let isLocal = isLocalSource(source)
        return Text(isLocal ? "Local" : "Marketplace")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(isLocal ? Color.secondary : Color.accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                (isLocal ? Color.primary.opacity(0.07) : Color.accentColor.opacity(0.14)),
                in: Capsule()
            )
    }

    private func inlineNoticeBanner(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.orange : Color.green)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill((isError ? Color.orange : Color.green).opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder((isError ? Color.orange : Color.green).opacity(0.28), lineWidth: 1)
        )
    }

    private func emptyStateView(
        symbol: String,
        title: String,
        message: String,
        primaryTitle: String? = nil,
        primaryAction: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if let primaryTitle, let primaryAction {
                Button(primaryTitle, action: primaryAction)
                    .controlSize(.small)
                    .padding(.top, 2)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions & Bindings

    private func isLocalSource(_ source: PluginInstallSource) -> Bool {
        if case .local = source { return true }
        return false
    }

    private func syncExpandedSettingsForFocusAndRequirements() {
        if let focusedPluginID, !focusedPluginID.isEmpty {
            expandedSettingsIDs.insert(focusedPluginID)
        }
        guard let pluginSettingsStore else { return }
        for record in installedPlugins {
            if !pluginSettingsStore.missingRequiredSettings(for: record.manifest).isEmpty {
                expandedSettingsIDs.insert(record.id)
            }
        }
    }

    private func toggleSettingsExpanded(for pluginID: String, currentlyExpanded: Bool) {
        if currentlyExpanded {
            expandedSettingsIDs.remove(pluginID)
            if focusedPluginID == pluginID {
                focusedPluginID = nil
            }
        } else {
            expandedSettingsIDs.insert(pluginID)
        }
    }

    private func stringSettingBinding(
        pluginID: String,
        schema: PluginSettingSchema,
        isSecret: Bool
    ) -> Binding<String> {
        Binding(
            get: {
                _ = settingsRevision
                return pluginSettingsStore?.value(
                    forKey: schema.key,
                    pluginID: pluginID,
                    schema: schema
                ) ?? ""
            },
            set: { newValue in
                let trimmedOrValue = newValue.isEmpty ? nil : newValue
                saveSetting(trimmedOrValue, pluginID: pluginID, key: schema.key, isSecret: isSecret)
            }
        )
    }

    private func saveSetting(_ value: String?, pluginID: String, key: String, isSecret: Bool) {
        guard let pluginSettingsStore else { return }
        do {
            try pluginSettingsStore.setValue(value, forKey: key, pluginID: pluginID, isSecret: isSecret)
            settingsRevision &+= 1
            pluginManager?.reloadPlugin(id: pluginID)
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func chooseFolder(for pluginID: String, schema: PluginSettingSchema, currentPath: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Select folder for \(schema.label)"
        if !currentPath.isEmpty {
            let expanded = (currentPath as NSString).expandingTildeInPath
            panel.directoryURL = URL(fileURLWithPath: expanded, isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            saveSetting(url.path, pluginID: pluginID, key: schema.key, isSecret: false)
        }
    }

    private func reloadAllPlugins() {
        guard let pluginManager else { return }
        actionError = nil
        pluginManager.loadAll()
        statusBanner = "Reloaded \(pluginManager.installedPlugins.count) plugin(s)."
        settingsRevision &+= 1
    }

    private func openPluginsFolder() {
        let dir = pluginManager?.pluginsDirectory ?? PluginManager.defaultPluginsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    private func approvePendingUpdate(for record: InstalledPluginRecord) {
        guard let pluginManager else { return }
        do {
            try pluginManager.approvePendingUpdate(id: record.id)
            actionError = nil
            statusBanner = "Updated \(record.manifest.name)."
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func uninstall(_ record: InstalledPluginRecord) {
        pluginPendingUninstall = nil
        guard let pluginManager else { return }
        do {
            try pluginManager.uninstallPlugin(id: record.id)
            expandedSettingsIDs.remove(record.id)
            if focusedPluginID == record.id {
                focusedPluginID = nil
            }
            actionError = nil
            statusBanner = "Uninstalled \(record.manifest.name)."
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func loadRegistry(forceRefresh: Bool) {
        guard let pluginRegistryClient else { return }
        hasAttemptedMarketplaceLoad = true
        isLoadingRegistry = true
        registryError = nil

        Task {
            do {
                let index = try await pluginRegistryClient.fetchIndex(forceRefresh: forceRefresh)
                self.registryIndex = index
                self.isLoadingRegistry = false
            } catch {
                self.registryError = error.localizedDescription
                self.isLoadingRegistry = false
            }
        }
    }

    private func checkForUpdatesAndRefresh() {
        guard let pluginRegistryClient else { return }
        guard let pluginManager else {
            loadRegistry(forceRefresh: true)
            return
        }

        hasAttemptedMarketplaceLoad = true
        isCheckingUpdates = true
        registryError = nil
        statusBanner = nil

        Task {
            do {
                let index = try await pluginRegistryClient.fetchIndex(forceRefresh: true)
                self.registryIndex = index
            } catch {
                self.registryError = error.localizedDescription
            }

            let report = await pluginRegistryClient.checkForUpdates(manager: pluginManager)
            self.isCheckingUpdates = false

            var parts: [String] = []
            if !report.autoUpdated.isEmpty {
                parts.append("\(report.autoUpdated.count) updated")
            }
            if !report.awaitingApproval.isEmpty {
                parts.append("\(report.awaitingApproval.count) awaiting permission approval")
            }
            if !report.upToDate.isEmpty && parts.isEmpty {
                parts.append("All installed marketplace plugins are up to date")
            }
            if let regFailure = report.failed["_registry"] {
                self.registryError = regFailure
            } else if !report.failed.isEmpty {
                parts.append("\(report.failed.count) failed")
            }
            if !parts.isEmpty {
                self.statusBanner = parts.joined(separator: " · ")
            }
        }
    }

    private func installMarketplaceEntry(_ entry: PluginRegistryEntry) {
        guard let pluginRegistryClient, let pluginManager else { return }
        installingPluginID = entry.id
        actionError = nil

        let baseURL = registryBaseURL
        Task {
            do {
                _ = try await pluginRegistryClient.install(entry: entry, baseURL: baseURL, into: pluginManager)
                self.installingPluginID = nil
                self.pendingInstallEntry = nil
                self.statusBanner = "Installed \(entry.name) v\(entry.version)."
                if let installed = pluginManager.record(for: entry.id),
                   let store = pluginSettingsStore,
                   !store.missingRequiredSettings(for: installed.manifest).isEmpty {
                    self.activeSection = .installed
                    self.focusedPluginID = installed.id
                    self.expandedSettingsIDs.insert(installed.id)
                }
            } catch {
                self.installingPluginID = nil
                self.actionError = error.localizedDescription
            }
        }
    }
}

// MARK: - Permission Chips & Flow Layout

private struct PluginPermissionFlow: View {
    let permissions: [String]

    var body: some View {
        PermissionWrappingLayout(spacing: 5) {
            ForEach(permissions, id: \.self) { raw in
                PluginPermissionChip(rawPermission: raw)
            }
        }
    }
}

private struct PluginPermissionChip: View {
    let rawPermission: String

    private var parsed: PluginPermission? {
        PluginPermission.parse(rawPermission)
    }

    private var label: String {
        parsed?.displayLabel ?? rawPermission
    }

    private var isLocalExec: Bool {
        parsed?.isLocalOnly == true
    }

    private var tint: Color {
        guard let parsed else { return .secondary }
        switch parsed {
        case .execLocal:
            return .orange
        case .fsRead, .fsWrite:
            return .orange
        case .fetch:
            return .blue
        case .clipboardRead, .clipboardWrite, .paste:
            return .purple
        case .urlOpen, .fileOpen:
            return .green
        }
    }

    private var symbol: String {
        guard let parsed else { return "lock.shield" }
        switch parsed {
        case .execLocal: return "terminal.fill"
        case .fsRead: return "doc.text.magnifyingglass"
        case .fsWrite: return "square.and.pencil"
        case .fetch: return "network"
        case .clipboardRead, .clipboardWrite: return "doc.on.clipboard"
        case .paste: return "keyboard"
        case .urlOpen: return "arrow.up.right.square"
        case .fileOpen: return "folder"
        }
    }

    var body: some View {
        HStack(spacing: 3.5) {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .semibold))
            Text(label)
                .font(.system(size: 10, weight: isLocalExec ? .semibold : .medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2.5)
        .background(tint.opacity(isLocalExec ? 0.18 : 0.11), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(tint.opacity(isLocalExec ? 0.45 : 0.22), lineWidth: 0.75)
        )
        .help(rawPermission)
    }
}

private struct PermissionWrappingLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            currentX += size.width + (currentX > 0 ? spacing : 0)
            totalWidth = max(totalWidth, currentX)
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(width: proposal.width ?? totalWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Install Confirmation Sheet

private struct PluginInstallConfirmationSheet: View {
    let entry: PluginRegistryEntry
    let isInstalling: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                FlitIconView(
                    spec: PluginIconResolver.resolve(entry.icon, pluginDirectory: nil),
                    size: 28,
                    tint: .primary
                )
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text("Install \(entry.name)?")
                        .font(.system(size: 15, weight: .semibold))
                    Text("v\(entry.version) · by \(entry.author.isEmpty ? "Community" : entry.author)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    if !entry.description.isEmpty {
                        Text(entry.description)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Requested Permissions")
                    .font(.system(size: 12, weight: .semibold))

                if entry.permissions.isEmpty {
                    Label("This plugin requires no special permissions.", systemImage: "checkmark.shield.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.green)
                } else {
                    PluginPermissionFlow(permissions: entry.permissions)
                    Text("Flit enforces these capabilities at runtime. Your approval covers this permission set; future updates adding new permissions will pause for review.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !entry.actions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Actions")
                        .font(.system(size: 12, weight: .semibold))
                    Text(entry.actions.joined(separator: " · "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isInstalling)

                Button {
                    onConfirm()
                } label: {
                    if isInstalling {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Installing…")
                        }
                    } else {
                        Text("Install")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(isInstalling)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 420)
    }
}
