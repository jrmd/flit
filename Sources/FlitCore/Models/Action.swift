import Foundation

/// Visual icon specification rendered by Flit capsule pills, dropdown rows, and rich previews.
public enum IconSpec: Sendable, Codable, Hashable {
    case sfSymbol(name: String, tintHex: String? = nil)
    case filePath(String)
    case appBundle(path: String)
    case emoji(String)
    case badgeText(String, tintHex: String? = nil)
    case imageData(Data)
}

/// High-level semantic category of a launcher action.
public enum ActionKind: String, Sendable, Codable, Hashable, CaseIterable {
    case launchApp
    case openFile
    case revealInFinder
    case openWith
    case terminal
    case systemCommand
    case caffeinate
    case emoji
    case clipboard
    case calculator
    case currency
    case timeZone
    case weather
    case plugin
    case custom
}

/// A first-stage action displayed and matched in Flit's primary Action pill.
public struct FlitAction: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let title: String
    public let aliases: [String]
    public let subtitle: String?
    public let kind: ActionKind
    public let icon: IconSpec
    public let requiresTarget: Bool
    public let supportsRichPrototype: PrototypeKind?
    public let placeholder: String
    public let providerID: String
    public let basePriority: Int
    /// Optional payload for standalone direct actions (such as direct app launches or calculator results)
    /// that execute without needing a second-stage target selection.
    public let directPayload: TargetPayload?

    public init(
        id: String,
        title: String,
        aliases: [String] = [],
        subtitle: String? = nil,
        kind: ActionKind,
        icon: IconSpec,
        requiresTarget: Bool = true,
        supportsRichPrototype: PrototypeKind? = nil,
        placeholder: String = "Search...",
        providerID: String = "",
        basePriority: Int = 0,
        directPayload: TargetPayload? = nil
    ) {
        self.id = id
        self.title = title
        self.aliases = aliases
        self.subtitle = subtitle
        self.kind = kind
        self.icon = icon
        self.requiresTarget = requiresTarget
        self.supportsRichPrototype = supportsRichPrototype
        self.placeholder = placeholder
        self.providerID = providerID
        self.basePriority = basePriority
        self.directPayload = directPayload
    }

    /// Returns a copy with `providerID` populated (used automatically by `ActionRegistry` if omitted).
    public func withProviderID(_ providerID: String) -> FlitAction {
        guard self.providerID.isEmpty else { return self }
        return FlitAction(
            id: id,
            title: title,
            aliases: aliases,
            subtitle: subtitle,
            kind: kind,
            icon: icon,
            requiresTarget: requiresTarget,
            supportsRichPrototype: supportsRichPrototype,
            placeholder: placeholder,
            providerID: providerID,
            basePriority: basePriority,
            directPayload: directPayload
        )
    }
}

/// Outcome metadata returned after executing an action.
public struct ExecutionFeedback: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable, Equatable {
        case success
        case copiedFallback
        case info
        case warning
        case error
    }

    public let message: String
    public let kind: Kind
    public let didCopyFallback: Bool
    public let shouldDismiss: Bool
    public let weatherReport: WeatherReport?
    public let pluginDetail: PluginDetailSpec?
    public let pluginForm: PluginFormSpec?
    public let pluginPushStep: PluginBreadcrumbStep?
    public let requiresPluginSetupID: String?

    public init(
        message: String,
        kind: Kind = .success,
        didCopyFallback: Bool = false,
        shouldDismiss: Bool = true,
        weatherReport: WeatherReport? = nil,
        pluginDetail: PluginDetailSpec? = nil,
        pluginForm: PluginFormSpec? = nil,
        pluginPushStep: PluginBreadcrumbStep? = nil,
        requiresPluginSetupID: String? = nil
    ) {
        self.message = message
        self.kind = kind
        self.didCopyFallback = didCopyFallback
        self.shouldDismiss = shouldDismiss
        self.weatherReport = weatherReport
        self.pluginDetail = pluginDetail
        self.pluginForm = pluginForm
        self.pluginPushStep = pluginPushStep
        self.requiresPluginSetupID = requiresPluginSetupID
    }

    public static func success(_ message: String, shouldDismiss: Bool = true) -> ExecutionFeedback {
        ExecutionFeedback(message: message, kind: .success, didCopyFallback: false, shouldDismiss: shouldDismiss)
    }

    public static func copiedFallback(_ message: String, shouldDismiss: Bool = true) -> ExecutionFeedback {
        ExecutionFeedback(message: message, kind: .copiedFallback, didCopyFallback: true, shouldDismiss: shouldDismiss)
    }

    public static func info(_ message: String, shouldDismiss: Bool = false) -> ExecutionFeedback {
        ExecutionFeedback(message: message, kind: .info, didCopyFallback: false, shouldDismiss: shouldDismiss)
    }

    public static func warning(_ message: String, shouldDismiss: Bool = false) -> ExecutionFeedback {
        ExecutionFeedback(message: message, kind: .warning, didCopyFallback: false, shouldDismiss: shouldDismiss)
    }

    public static func error(_ message: String, shouldDismiss: Bool = false) -> ExecutionFeedback {
        ExecutionFeedback(message: message, kind: .error, didCopyFallback: false, shouldDismiss: shouldDismiss)
    }
}

/// Errors thrown during action dispatch or execution.
public enum FlitActionError: Error, LocalizedError, Sendable, Equatable {
    case missingTarget(actionTitle: String)
    case providerNotFound(providerID: String)
    case actionNotFound(actionID: String)
    case invalidPayload(expected: String)
    case executionFailed(String)
    case permissionRequired(String)

    public var errorDescription: String? {
        switch self {
        case .missingTarget(let actionTitle):
            "Select a target before running \"\(actionTitle)\"."
        case .providerNotFound(let providerID):
            "No provider registered with id \"\(providerID)\"."
        case .actionNotFound(let actionID):
            "No action registered with id \"\(actionID)\"."
        case .invalidPayload(let expected):
            "Expected target payload of type \(expected)."
        case .executionFailed(let message):
            message
        case .permissionRequired(let permission):
            "Permission required: \(permission)."
        }
    }
}

/// Protocol implemented by Flit action providers (apps, Finder context, system commands,
/// caffeinate, emoji catalog, clipboard history, etc.).
public protocol ActionProvider: Sendable {
    /// Stable identifier used to route target queries and execution back to this provider.
    var id: String { get }

    /// Actions exposed in Flit's primary Action pill.
    func actions() -> [FlitAction]

    /// Candidate targets for the given action and live target query string.
    func targets(for action: FlitAction, query: String) async -> [TargetItem]

    /// Candidate targets for the given action, optional breadcrumb step, and live target query string.
    func targets(for action: FlitAction, step: PluginBreadcrumbStep?, query: String) async -> [TargetItem]

    /// Optional synchronous fast path returning cached in-memory targets on the same keystroke frame
    /// (<0.5ms, zero disk I/O). Return `nil` when targets are not yet loaded or require async work.
    func targetsSync(for action: FlitAction, query: String) -> [TargetItem]?

    /// Synchronous direct action matches surfaced straight in stage 1 (e.g. calculator results
    /// or direct app launches). Implementations must be fast (<0.5ms) with zero disk I/O.
    func directActions(for query: String, limit: Int) -> [ActionMatch]

    /// Executes the selected action against the optional target.
    func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback

    /// Executes the selected action with an optional breadcrumb step and submitted plugin form values.
    func execute(action: FlitAction, step: PluginBreadcrumbStep?, target: TargetItem?, formValues: [String: String]?) async throws -> ExecutionFeedback

    /// Executes a secondary action (`⌘K` popover or detail footer) for the given plugin target.
    func executeSecondaryAction(_ secondary: PluginSecondaryAction, action: FlitAction, target: TargetItem) async throws -> ExecutionFeedback
}

public extension ActionProvider {
    var id: String { String(describing: Self.self) }

    func targets(for action: FlitAction, step: PluginBreadcrumbStep?, query: String) async -> [TargetItem] {
        await targets(for: action, query: query)
    }

    func targetsSync(for action: FlitAction, query: String) -> [TargetItem]? {
        nil
    }

    func directActions(for query: String, limit: Int) -> [ActionMatch] {
        []
    }

    func execute(action: FlitAction, step: PluginBreadcrumbStep?, target: TargetItem?, formValues: [String: String]?) async throws -> ExecutionFeedback {
        try await execute(action: action, target: target)
    }

    func executeSecondaryAction(_ secondary: PluginSecondaryAction, action: FlitAction, target: TargetItem) async throws -> ExecutionFeedback {
        throw FlitActionError.executionFailed("Unsupported secondary action")
    }
}
