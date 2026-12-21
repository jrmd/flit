import Foundation

/// Stage-1 zero-JS action provider wrapping an installed Flit plugin.
///
/// Tier-1 declarative plugins (`manifest.entry == nil`) never allocate a `JSContext` or
/// `JavaScriptPluginRuntime`. Tier-2 JS plugins invoke `runtime` only during Stage-2/3
/// target loading and execution.
public final class PluginActionProvider: ActionProvider, Sendable {
    public let record: InstalledPluginRecord
    public let runtime: JavaScriptPluginRuntime?
    public let settingsStore: PluginSettingsStore
    public let cacheStore: PluginCacheStore
    public let hostBridge: any PluginHostBridge
    public let protectedWritePaths: [URL]
    public let id: String

    private let manifest: PluginManifest
    private let rootActionByID: [String: PluginActionManifest]
    private let promotedSubActionByID: [String: (action: PluginActionManifest, subAction: PluginSubActionManifest)]
    private let subActionByStepID: [String: (action: PluginActionManifest, subAction: PluginSubActionManifest)]
    private let cachedActions: [FlitAction]

    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    public static func providerID(for pluginID: String) -> String {
        "plugin.\(pluginID)"
    }

    public static func actionID(pluginID: String, actionID: String) -> String {
        "plugin.\(pluginID).\(actionID)"
    }

    public static func promotedSubActionID(pluginID: String, actionID: String, subActionID: String) -> String {
        "plugin.\(pluginID).\(actionID).\(subActionID)"
    }

    public init(
        record: InstalledPluginRecord,
        runtime: JavaScriptPluginRuntime? = nil,
        settingsStore: PluginSettingsStore,
        cacheStore: PluginCacheStore,
        hostBridge: any PluginHostBridge = DefaultPluginHostBridge(),
        protectedWritePaths: [URL] = PluginCapabilityGuard.defaultProtectedWritePaths
    ) {
        self.record = record
        // Enforce Tier-1 invariant: never keep a JS runtime for a manifest without `entry`.
        self.runtime = record.manifest.entry != nil ? runtime : nil
        self.settingsStore = settingsStore
        self.cacheStore = cacheStore
        self.hostBridge = hostBridge
        self.protectedWritePaths = protectedWritePaths
        self.id = Self.providerID(for: record.id)
        self.manifest = record.manifest

        var rootMap: [String: PluginActionManifest] = [:]
        var promotedMap: [String: (action: PluginActionManifest, subAction: PluginSubActionManifest)] = [:]
        var stepMap: [String: (action: PluginActionManifest, subAction: PluginSubActionManifest)] = [:]
        var builtActions: [FlitAction] = []

        for actionManifest in record.manifest.actions {
            let rootID = Self.actionID(pluginID: record.id, actionID: actionManifest.id)
            rootMap[rootID] = actionManifest

            let rootIcon = PluginIconResolver.resolve(
                actionManifest.icon ?? record.manifest.icon,
                pluginDirectory: record.directoryURL
            )
            let rootRequiresTarget = !actionManifest.subActions.isEmpty || actionManifest.acceptsFreeText
            let rootSubtitle: String? = {
                if let sub = actionManifest.subtitle, !sub.isEmpty { return sub }
                if !record.manifest.description.isEmpty { return record.manifest.description }
                return record.manifest.name
            }()
            let rootPlaceholder: String = {
                if let placeholder = actionManifest.placeholder, !placeholder.isEmpty { return placeholder }
                return actionManifest.acceptsFreeText ? "Type query..." : "Search..."
            }()

            builtActions.append(
                FlitAction(
                    id: rootID,
                    title: actionManifest.title,
                    aliases: actionManifest.aliases,
                    subtitle: rootSubtitle,
                    kind: .plugin,
                    icon: rootIcon,
                    requiresTarget: rootRequiresTarget,
                    placeholder: rootPlaceholder,
                    providerID: self.id,
                    basePriority: 40
                )
            )

            for sub in actionManifest.subActions {
                stepMap[sub.id] = (action: actionManifest, subAction: sub)

                if sub.promoteToRoot {
                    let promotedID = Self.promotedSubActionID(
                        pluginID: record.id,
                        actionID: actionManifest.id,
                        subActionID: sub.id
                    )
                    promotedMap[promotedID] = (action: actionManifest, subAction: sub)

                    let subIcon = PluginIconResolver.resolve(
                        sub.icon ?? actionManifest.icon ?? record.manifest.icon,
                        pluginDirectory: record.directoryURL
                    )
                    let subRequiresTarget = sub.hasItems || sub.acceptsFreeText || sub.form != nil
                    let subSubtitle: String = {
                        if let subtitle = sub.subtitle, !subtitle.isEmpty { return subtitle }
                        return "\(record.manifest.name) · \(actionManifest.title)"
                    }()
                    let subPlaceholder = sub.acceptsFreeText ? "Type query..." : "Search..."

                    builtActions.append(
                        FlitAction(
                            id: promotedID,
                            title: sub.title,
                            aliases: sub.aliases,
                            subtitle: subSubtitle,
                            kind: .plugin,
                            icon: subIcon,
                            requiresTarget: subRequiresTarget,
                            placeholder: subPlaceholder,
                            providerID: self.id,
                            basePriority: 40
                        )
                    )
                }
            }
        }

        self.rootActionByID = rootMap
        self.promotedSubActionByID = promotedMap
        self.subActionByStepID = stepMap
        self.cachedActions = builtActions
    }

    // MARK: - Stage 1 (Zero-JS)

    public func actions() -> [FlitAction] {
        cachedActions
    }

    // MARK: - Stage 2 / 3 Targets

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        await targets(for: action, step: nil, query: query)
    }

    public func targets(for action: FlitAction, step: PluginBreadcrumbStep?, query: String) async -> [TargetItem] {
        if let step {
            // Tier-1 free-text URL template sub-action pushed onto the breadcrumb stack.
            if let entry = subActionByStepID[step.stepID],
               let template = entry.subAction.urlTemplate,
               !entry.subAction.hasItems {
                return [makeLiveURLTemplateItem(
                    id: "\(step.stepID):query",
                    stepID: step.stepID,
                    title: query.isEmpty ? entry.subAction.title : query,
                    subtitle: entry.subAction.subtitle ?? manifest.name,
                    iconSpec: entry.subAction.icon ?? entry.action.icon ?? manifest.icon,
                    template: template,
                    query: query,
                    viewKind: entry.subAction.view
                )]
            }

            if runtime != nil {
                let viewOverride = subActionByStepID[step.stepID]?.subAction.view
                return await loadJSItems(stepID: step.stepID, query: query, viewOverride: viewOverride)
            }
            return []
        }

        // Promoted sub-action invoked directly from Stage 1.
        if let entry = promotedSubActionByID[action.id] {
            let sub = entry.subAction
            if sub.hasItems, runtime != nil {
                return await loadJSItems(stepID: sub.id, query: query, viewOverride: sub.view)
            }
            if sub.acceptsFreeText, let template = sub.urlTemplate {
                return [makeLiveURLTemplateItem(
                    id: "\(sub.id):query",
                    stepID: sub.id,
                    title: query.isEmpty ? sub.title : query,
                    subtitle: sub.subtitle ?? manifest.name,
                    iconSpec: sub.icon ?? entry.action.icon ?? manifest.icon,
                    template: template,
                    query: query,
                    viewKind: sub.view
                )]
            }
            if sub.acceptsFreeText, runtime != nil {
                return await loadJSItems(stepID: sub.id, query: query, viewOverride: sub.view)
            }
            if let form = sub.form {
                return [makeFormTargetItem(
                    id: "\(sub.id):form",
                    stepID: sub.id,
                    title: form.title,
                    subtitle: form.subtitle ?? sub.subtitle,
                    iconSpec: sub.icon ?? entry.action.icon ?? manifest.icon,
                    form: form,
                    viewKind: sub.view ?? .form
                )]
            }
            if let template = sub.urlTemplate {
                return [makeLiveURLTemplateItem(
                    id: "\(sub.id):url",
                    stepID: sub.id,
                    title: sub.title,
                    subtitle: sub.subtitle ?? manifest.name,
                    iconSpec: sub.icon ?? entry.action.icon ?? manifest.icon,
                    template: template,
                    query: query,
                    viewKind: sub.view
                )]
            }
            return []
        }

        // Root action invoked from Stage 1.
        guard let actionManifest = rootActionByID[action.id] else {
            return []
        }

        if !actionManifest.subActions.isEmpty {
            return rankedSubActionTargets(for: actionManifest, query: query)
        }

        if actionManifest.acceptsFreeText, let template = actionManifest.urlTemplate {
            return [makeLiveURLTemplateItem(
                id: "\(actionManifest.id):query",
                stepID: actionManifest.id,
                title: query.isEmpty ? actionManifest.title : query,
                subtitle: actionManifest.subtitle ?? manifest.name,
                iconSpec: actionManifest.icon ?? manifest.icon,
                template: template,
                query: query,
                viewKind: nil
            )]
        }

        if runtime != nil {
            return await loadJSItems(stepID: actionManifest.id, query: query, viewOverride: nil)
        }

        if let template = actionManifest.urlTemplate {
            return [makeLiveURLTemplateItem(
                id: "\(actionManifest.id):url",
                stepID: actionManifest.id,
                title: actionManifest.title,
                subtitle: actionManifest.subtitle ?? manifest.name,
                iconSpec: actionManifest.icon ?? manifest.icon,
                template: template,
                query: query,
                viewKind: nil
            )]
        }

        return []
    }

    // MARK: - Execution

    public func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        try await execute(action: action, step: nil, target: target, formValues: nil)
    }

    public func execute(
        action: FlitAction,
        step: PluginBreadcrumbStep?,
        target: TargetItem?,
        formValues: [String: String]?
    ) async throws -> ExecutionFeedback {
        // 1. Ensure all required plugin settings are configured before executing.
        let missing = settingsStore.missingRequiredSettings(for: manifest)
        if !missing.isEmpty {
            return ExecutionFeedback(
                message: "Configure \(manifest.name) in Flit Settings",
                kind: .warning,
                shouldDismiss: false,
                requiresPluginSetupID: record.id
            )
        }

        let itemPayload: PluginItemPayload? = {
            guard let target, case .pluginItem(let payload) = target.payload else {
                return nil
            }
            return payload
        }()

        // 2. Surface native form before executing if the item or promoted action requires one.
        if formValues == nil {
            if let form = itemPayload?.form {
                return ExecutionFeedback(
                    message: "",
                    kind: .info,
                    shouldDismiss: false,
                    pluginForm: form
                )
            }
            if target == nil, let promoted = promotedSubActionByID[action.id], let form = promoted.subAction.form {
                return ExecutionFeedback(
                    message: "",
                    kind: .info,
                    shouldDismiss: false,
                    pluginForm: form
                )
            }
        }

        // 3. Surface breadcrumb drill-down push when the selected item opens a child step.
        if formValues == nil, let pushStepID = itemPayload?.pushesStepID, !pushStepID.isEmpty {
            let pushStep = PluginBreadcrumbStep(
                pluginID: record.id,
                actionID: action.id,
                stepID: pushStepID,
                title: itemPayload?.pushTitle ?? target?.title ?? action.title,
                placeholder: itemPayload?.pushPlaceholder ?? "Search...",
                icon: target?.icon ?? action.icon
            )
            return ExecutionFeedback(
                message: "",
                kind: .info,
                shouldDismiss: false,
                pluginPushStep: pushStep
            )
        }

        let settings = settingsStore.allValues(for: manifest)
        let guardChecker = makeCapabilityGuard(settings: settings)

        // 4. Tier-1 URL template substitution & launch (also handles direct URL sub-actions inside JS plugins).
        let resolvedTemplate: String? = {
            if let template = itemPayload?.urlTemplate, !template.isEmpty {
                return template
            }
            if target == nil {
                if let promoted = promotedSubActionByID[action.id],
                   let template = promoted.subAction.urlTemplate,
                   !template.isEmpty {
                    return template
                }
                if let root = rootActionByID[action.id],
                   let template = root.urlTemplate,
                   !template.isEmpty {
                    return template
                }
            }
            return nil
        }()

        if formValues == nil, let template = resolvedTemplate {
            let query = itemPayload?.data["query"] ?? ""
            let substituted = Self.substituteURLTemplate(
                template,
                query: query,
                settings: settings,
                itemData: itemPayload?.data ?? [:]
            )
            guard let url = URL(string: substituted) else {
                throw PluginCapabilityError.invalidURL(substituted)
            }
            try guardChecker.checkURLOpen(url)
            try await hostBridge.openURL(url)
            return .success("Opened \(target?.title ?? action.title)", shouldDismiss: true)
        }

        // 5. Tier-2 JavaScript execution.
        if let runtime {
            let effectiveStepID: String = {
                if let stepID = step?.stepID, !stepID.isEmpty {
                    return stepID
                }
                if let submitStepID = itemPayload?.form?.submitStepID, !submitStepID.isEmpty, formValues != nil {
                    return submitStepID
                }
                if let itemStepID = itemPayload?.stepID, !itemStepID.isEmpty {
                    return itemStepID
                }
                if let promoted = promotedSubActionByID[action.id] {
                    return promoted.subAction.id
                }
                if let root = rootActionByID[action.id] {
                    return root.id
                }
                return action.id
            }()

            let query = itemPayload?.data["query"] ?? ""
            let result = try await runtime.callRun(
                stepID: effectiveStepID,
                item: itemPayload,
                query: query,
                formValues: formValues,
                contextData: itemPayload?.data ?? [:]
            )

            if let rawURL = result.openURL, !rawURL.isEmpty {
                guard let url = URL(string: rawURL) else {
                    throw PluginCapabilityError.invalidURL(rawURL)
                }
                try guardChecker.checkURLOpen(url)
                try await hostBridge.openURL(url)
            }

            if let copyText = result.copyText {
                try guardChecker.checkClipboardWrite()
                try await hostBridge.writeClipboard(copyText)
            }

            if let pasteText = result.pasteText {
                try guardChecker.checkPaste()
                try await hostBridge.pasteText(pasteText)
            }

            if let pushStepID = result.pushStepID, !pushStepID.isEmpty {
                let pushStep = PluginBreadcrumbStep(
                    pluginID: record.id,
                    actionID: action.id,
                    stepID: pushStepID,
                    title: result.pushTitle ?? target?.title ?? action.title,
                    placeholder: result.pushPlaceholder ?? "Search...",
                    icon: target?.icon ?? action.icon
                )
                return ExecutionFeedback(
                    message: result.message ?? "",
                    kind: .info,
                    shouldDismiss: false,
                    pluginPushStep: pushStep
                )
            }

            if let detail = result.detail {
                return ExecutionFeedback(
                    message: result.message ?? "",
                    kind: .info,
                    shouldDismiss: false,
                    pluginDetail: detail
                )
            }

            if let form = result.form {
                return ExecutionFeedback(
                    message: result.message ?? "",
                    kind: .info,
                    shouldDismiss: false,
                    pluginForm: form
                )
            }

            return ExecutionFeedback(
                message: result.message ?? "Done",
                kind: .success,
                shouldDismiss: result.shouldDismiss
            )
        }

        throw FlitActionError.executionFailed("No runnable handler for \"\(action.title)\".")
    }

    public func executeSecondaryAction(
        _ secondary: PluginSecondaryAction,
        action: FlitAction,
        target: TargetItem
    ) async throws -> ExecutionFeedback {
        let missing = settingsStore.missingRequiredSettings(for: manifest)
        if !missing.isEmpty {
            return ExecutionFeedback(
                message: "Configure \(manifest.name) in Flit Settings",
                kind: .warning,
                shouldDismiss: false,
                requiresPluginSetupID: record.id
            )
        }

        let guardChecker = makeCapabilityGuard()

        switch secondary.kind {
        case .openURL(let rawURL):
            guard let url = URL(string: rawURL) else {
                throw PluginCapabilityError.invalidURL(rawURL)
            }
            try guardChecker.checkURLOpen(url)
            try await hostBridge.openURL(url)
            return .success("Opened \(secondary.title)", shouldDismiss: true)

        case .openFile(let rawPath):
            try guardChecker.checkFileOpen(rawPath)
            try await hostBridge.openFile(rawPath)
            return .success("Opened \(secondary.title)", shouldDismiss: true)

        case .revealInFinder(let rawPath):
            try guardChecker.checkFileOpen(rawPath)
            try await hostBridge.revealInFinder(rawPath)
            return .success("Revealed in Finder", shouldDismiss: true)

        case .copyText(let text):
            try guardChecker.checkClipboardWrite()
            try await hostBridge.writeClipboard(text)
            return .success("Copied to clipboard", shouldDismiss: true)

        case .runStep(let stepID):
            let step = PluginBreadcrumbStep(
                pluginID: record.id,
                actionID: action.id,
                stepID: stepID,
                title: secondary.title,
                placeholder: "Search...",
                icon: target.icon
            )
            return try await execute(action: action, step: step, target: target, formValues: nil)
        }
    }

    // MARK: - URL Template Substitution

    /// Safely substitutes `{{query}}`, `{{settings.<key>}}`, and `{{item.<field>}}`
    /// placeholders with RFC 3986 percent-encoding. Also accepts single-brace forms
    /// (`{query}`, `{settings.<key>}`, `{item.<field>}`) for backward compatibility,
    /// while leaving unrecognized single-brace tokens literal.
    public static func substituteURLTemplate(
        _ template: String,
        query: String,
        settings: [String: String] = [:],
        itemData: [String: String] = [:]
    ) -> String {
        var result = ""
        result.reserveCapacity(template.count + query.count)

        var index = template.startIndex
        while index < template.endIndex {
            guard template[index] == "{" else {
                result.append(template[index])
                index = template.index(after: index)
                continue
            }

            let afterOpen = template.index(after: index)
            if afterOpen < template.endIndex, template[afterOpen] == "{",
               let closeRange = template.range(of: "}}", range: template.index(after: afterOpen)..<template.endIndex) {
                let rawKey = template[template.index(after: afterOpen)..<closeRange.lowerBound]
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let replacement: String
                if rawKey == "query" {
                    replacement = percentEncode(query)
                } else if rawKey.hasPrefix("settings.") {
                    let settingKey = String(rawKey.dropFirst("settings.".count))
                    replacement = percentEncode(settings[settingKey] ?? "")
                } else if rawKey.hasPrefix("item.") {
                    let fieldKey = String(rawKey.dropFirst("item.".count))
                    replacement = percentEncode(itemData[fieldKey] ?? "")
                } else {
                    replacement = ""
                }

                result.append(replacement)
                index = closeRange.upperBound
                continue
            }

            // Tolerate single-brace known placeholders ({query}, {settings.<key>}, {item.<field>}).
            if afterOpen < template.endIndex, template[afterOpen] != "{" {
                var scan = afterOpen
                var closeIndex: String.Index?
                while scan < template.endIndex {
                    let ch = template[scan]
                    if ch == "{" {
                        break
                    }
                    if ch == "}" {
                        closeIndex = scan
                        break
                    }
                    scan = template.index(after: scan)
                }

                if let closeIndex {
                    let rawKey = template[afterOpen..<closeIndex]
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if rawKey == "query" {
                        result.append(percentEncode(query))
                        index = template.index(after: closeIndex)
                        continue
                    } else if rawKey.hasPrefix("settings.") {
                        let settingKey = String(rawKey.dropFirst("settings.".count))
                        result.append(percentEncode(settings[settingKey] ?? ""))
                        index = template.index(after: closeIndex)
                        continue
                    } else if rawKey.hasPrefix("item.") {
                        let fieldKey = String(rawKey.dropFirst("item.".count))
                        result.append(percentEncode(itemData[fieldKey] ?? ""))
                        index = template.index(after: closeIndex)
                        continue
                    }
                }
            }

            result.append(template[index])
            index = afterOpen
        }

        return result
    }

    private static func percentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? value
    }

    // MARK: - Helpers

    private func makeCapabilityGuard(settings: [String: String]? = nil) -> PluginCapabilityGuard {
        let resolvedSettings = settings ?? settingsStore.allValues(for: manifest)
        return PluginCapabilityGuard(
            pluginID: record.id,
            rawPermissions: record.approvedPermissions,
            source: record.source,
            localExecApproved: record.localExecApproved,
            settings: resolvedSettings,
            protectedWritePaths: protectedWritePaths
        )
    }

    private func rankedSubActionTargets(
        for actionManifest: PluginActionManifest,
        query: String
    ) -> [TargetItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var scored: [(item: TargetItem, score: Double, order: Int)] = []
        scored.reserveCapacity(actionManifest.subActions.count)

        for (index, sub) in actionManifest.subActions.enumerated() {
            let matchResult: FuzzyMatchResult
            let matchedRanges: [MatchedRange]

            if trimmed.isEmpty {
                matchResult = FuzzyMatchResult(
                    score: 0,
                    matchedRanges: [],
                    matchedOffsets: [],
                    isExact: false,
                    isPrefix: false
                )
                matchedRanges = []
            } else if let best = FuzzyMatcher.matchBest(
                query: trimmed,
                title: sub.title,
                aliases: sub.aliases,
                subtitle: sub.subtitle
            ) {
                matchResult = best.result
                matchedRanges = best.matchedTitle ? best.result.matchedRanges : []
            } else {
                continue
            }

            let icon = PluginIconResolver.resolve(
                sub.icon ?? actionManifest.icon ?? manifest.icon,
                pluginDirectory: record.directoryURL
            )
            let kindHint: String? = {
                if sub.hasItems { return "List" }
                if sub.form != nil { return "Form" }
                if sub.acceptsFreeText && sub.urlTemplate != nil { return "Search" }
                if sub.urlTemplate != nil { return "Open" }
                return nil
            }()

            let pushesStepID: String? = {
                if sub.hasItems { return sub.id }
                if sub.acceptsFreeText && sub.urlTemplate != nil { return sub.id }
                if sub.acceptsFreeText && runtime != nil { return sub.id }
                return nil
            }()

            let payload = PluginItemPayload(
                pluginID: record.id,
                stepID: sub.id,
                itemID: sub.id,
                data: [:],
                pushesStepID: pushesStepID,
                pushTitle: sub.title,
                pushPlaceholder: sub.acceptsFreeText ? "Type query..." : "Search...",
                urlTemplate: sub.urlTemplate,
                preview: nil,
                secondaryActions: [],
                form: sub.form,
                viewKind: sub.view
            )

            let item = TargetItem(
                id: Self.promotedSubActionID(
                    pluginID: record.id,
                    actionID: actionManifest.id,
                    subActionID: sub.id
                ),
                title: sub.title,
                subtitle: sub.subtitle,
                kindHint: kindHint,
                icon: icon,
                payload: .pluginItem(payload),
                matchScore: matchResult.score,
                matchedRanges: matchedRanges
            )
            scored.append((item: item, score: matchResult.score, order: index))
        }

        if !trimmed.isEmpty {
            scored.sort { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.order < rhs.order
            }
        }

        return scored.map(\.item)
    }

    private func loadJSItems(
        stepID: String,
        query: String,
        viewOverride: PluginViewKind?
    ) async -> [TargetItem] {
        guard let runtime else { return [] }

        let missing = settingsStore.missingRequiredSettings(for: manifest)
        if !missing.isEmpty {
            let missingLabels = missing.map(\.label).joined(separator: ", ")
            let payload = PluginItemPayload(
                pluginID: record.id,
                stepID: stepID,
                itemID: "__setup_required__",
                data: ["query": query]
            )
            return [
                TargetItem(
                    id: "\(record.id).setup",
                    title: "Configure \(manifest.name)",
                    subtitle: "Required: \(missingLabels)",
                    kindHint: "Settings",
                    icon: .sfSymbol(name: "gearshape"),
                    payload: .pluginItem(payload)
                )
            ]
        }

        do {
            let response = try await runtime.callItems(
                stepID: stepID,
                query: query,
                contextData: [:]
            )
            let guardChecker = makeCapabilityGuard()
            var deniedPreviewPaths: [String] = []
            let resolvedView = viewOverride ?? response.view
            var mapped = response.items.map { dto -> TargetItem in
                var itemData = dto.data
                if itemData["query"] == nil, !query.isEmpty {
                    itemData["query"] = query
                }
                let validatedPreview: PluginPreviewSpec?
                if let preview = dto.preview, preview.type == .imagePath {
                    do {
                        let canonicalURL = try guardChecker.checkImagePreviewPath(
                            preview.content,
                            pluginDirectory: record.directoryURL
                        )
                        validatedPreview = PluginPreviewSpec(
                            type: preview.type,
                            title: preview.title,
                            content: canonicalURL.path,
                            language: preview.language,
                            metadata: preview.metadata
                        )
                    } catch {
                        deniedPreviewPaths.append(preview.content)
                        validatedPreview = PluginPreviewSpec(
                            type: preview.type,
                            title: preview.title,
                            content: "",
                            language: preview.language,
                            metadata: preview.metadata
                        )
                    }
                } else {
                    validatedPreview = dto.preview
                }
                let payload = PluginItemPayload(
                    pluginID: record.id,
                    stepID: stepID,
                    itemID: dto.id,
                    data: itemData,
                    pushesStepID: dto.pushesStepID,
                    pushTitle: dto.pushTitle,
                    pushPlaceholder: dto.pushPlaceholder,
                    urlTemplate: nil,
                    preview: validatedPreview,
                    secondaryActions: dto.secondaryActions,
                    form: response.form,
                    viewKind: resolvedView
                )
                return TargetItem(
                    id: dto.id,
                    title: dto.title,
                    subtitle: dto.subtitle,
                    kindHint: dto.kindHint,
                    icon: PluginIconResolver.resolve(
                        dto.icon ?? manifest.icon,
                        pluginDirectory: record.directoryURL
                    ),
                    payload: .pluginItem(payload)
                )
            }

            for deniedPath in deniedPreviewPaths {
                await hostBridge.log(
                    level: "warn",
                    message: "Plugin '\(record.id)' denied unauthorized image preview path: '\(deniedPath)'"
                )
            }

            if mapped.isEmpty, let detail = response.detail {
                let payload = PluginItemPayload(
                    pluginID: record.id,
                    stepID: stepID,
                    itemID: "__detail__",
                    data: ["query": query],
                    secondaryActions: detail.actions,
                    viewKind: .detail
                )
                mapped.append(
                    TargetItem(
                        id: "\(stepID):detail",
                        title: detail.title,
                        subtitle: detail.subtitle,
                        kindHint: "Detail",
                        icon: detail.icon ?? PluginIconResolver.resolve(manifest.icon, pluginDirectory: record.directoryURL),
                        payload: .pluginItem(payload)
                    )
                )
            }

            return mapped
        } catch {
            await hostBridge.log(level: "error", message: "Plugin '\(record.id)' items(\(stepID)) failed: \(error.localizedDescription)")
            return []
        }
    }

    private func makeLiveURLTemplateItem(
        id: String,
        stepID: String,
        title: String,
        subtitle: String?,
        iconSpec: String,
        template: String,
        query: String,
        viewKind: PluginViewKind?
    ) -> TargetItem {
        let payload = PluginItemPayload(
            pluginID: record.id,
            stepID: stepID,
            itemID: id,
            data: ["query": query],
            urlTemplate: template,
            viewKind: viewKind
        )
        return TargetItem(
            id: id,
            title: title,
            subtitle: subtitle,
            kindHint: "Open",
            icon: PluginIconResolver.resolve(iconSpec, pluginDirectory: record.directoryURL),
            payload: .pluginItem(payload)
        )
    }

    private func makeFormTargetItem(
        id: String,
        stepID: String,
        title: String,
        subtitle: String?,
        iconSpec: String,
        form: PluginFormSpec,
        viewKind: PluginViewKind?
    ) -> TargetItem {
        let payload = PluginItemPayload(
            pluginID: record.id,
            stepID: stepID,
            itemID: id,
            form: form,
            viewKind: viewKind
        )
        return TargetItem(
            id: id,
            title: title,
            subtitle: subtitle,
            kindHint: "Form",
            icon: PluginIconResolver.resolve(iconSpec, pluginDirectory: record.directoryURL),
            payload: .pluginItem(payload)
        )
    }
}
