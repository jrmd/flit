import AppKit
import Foundation

// MARK: - Permissions

/// Capability-based permission declared by a Flit plugin in `plugin.json`.
public enum PluginPermission: Sendable, Hashable, Codable {
    case urlOpen
    case fileOpen
    case clipboardRead
    case clipboardWrite
    case paste
    case fetch(domain: String)
    case fsRead(scope: String)
    case fsWrite(scope: String)
    case execLocal

    /// Canonical string representation used in `plugin.json` and approval records.
    public var rawValue: String {
        switch self {
        case .urlOpen:
            "url:open"
        case .fileOpen:
            "file:open"
        case .clipboardRead:
            "clipboard:read"
        case .clipboardWrite:
            "clipboard:write"
        case .paste:
            "paste"
        case .fetch(let domain):
            "fetch:\(domain)"
        case .fsRead(let scope):
            "fs:read:\(scope)"
        case .fsWrite(let scope):
            "fs:write:\(scope)"
        case .execLocal:
            "exec:local"
        }
    }

    /// True only for capabilities restricted to user-approved local plugins.
    public var isLocalOnly: Bool {
        switch self {
        case .execLocal:
            true
        default:
            false
        }
    }

    /// Human-readable label shown in Settings, permission prompts, and the marketplace.
    public var displayLabel: String {
        switch self {
        case .urlOpen:
            "Open URLs"
        case .fileOpen:
            "Open Files"
        case .clipboardRead:
            "Read Clipboard"
        case .clipboardWrite:
            "Write Clipboard"
        case .paste:
            "Paste Text"
        case .fetch(let domain):
            "Network: \(domain)"
        case .fsRead(let scope):
            "Read Files (\(scope))"
        case .fsWrite(let scope):
            "Write Files (\(scope))"
        case .execLocal:
            "Run Local Commands"
        }
    }

    /// Parses a raw permission string from `plugin.json`.
    public static func parse(_ raw: String) -> PluginPermission? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        switch trimmed {
        case "url:open":
            return .urlOpen
        case "file:open":
            return .fileOpen
        case "clipboard:read":
            return .clipboardRead
        case "clipboard:write":
            return .clipboardWrite
        case "paste":
            return .paste
        case "exec:local":
            return .execLocal
        default:
            break
        }

        if trimmed.hasPrefix("fetch:") {
            let domain = String(trimmed.dropFirst("fetch:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return domain.isEmpty ? nil : .fetch(domain: domain)
        }
        if trimmed.hasPrefix("fs:read:") {
            let scope = String(trimmed.dropFirst("fs:read:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return scope.isEmpty ? nil : .fsRead(scope: scope)
        }
        if trimmed.hasPrefix("fs:write:") {
            let scope = String(trimmed.dropFirst("fs:write:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return scope.isEmpty ? nil : .fsWrite(scope: scope)
        }
        return nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = PluginPermission.parse(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown plugin permission: \"\(raw)\""
            )
        }
        self = parsed
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

// MARK: - Settings Schema

/// Input control type for a plugin setting field rendered in Settings.
public enum PluginSettingType: String, Codable, Sendable, Hashable {
    case string
    case folder
    case secret
    case toggle
    case select
}

/// Declarative definition of a user-configurable plugin setting.
public struct PluginSettingSchema: Codable, Sendable, Hashable, Identifiable {
    public var id: String { key }
    public let key: String
    public let label: String
    public let type: PluginSettingType
    public let required: Bool
    public let defaultValue: String?
    public let placeholder: String?
    public let options: [String]?
    public let helpText: String?

    public init(
        key: String,
        label: String,
        type: PluginSettingType = .string,
        required: Bool = false,
        defaultValue: String? = nil,
        placeholder: String? = nil,
        options: [String]? = nil,
        helpText: String? = nil
    ) {
        self.key = key
        self.label = label
        self.type = type
        self.required = required
        self.defaultValue = defaultValue
        self.placeholder = placeholder
        self.options = options
        self.helpText = helpText
    }

    private enum CodingKeys: String, CodingKey {
        case key, label, type, required, defaultValue, placeholder, options, helpText
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.key = try container.decode(String.self, forKey: .key)
        self.label = try container.decodeIfPresent(String.self, forKey: .label) ?? key
        self.type = try container.decodeIfPresent(PluginSettingType.self, forKey: .type) ?? .string
        self.required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? false
        self.defaultValue = try container.decodeIfPresent(String.self, forKey: .defaultValue)
        self.placeholder = try container.decodeIfPresent(String.self, forKey: .placeholder)
        self.options = try container.decodeIfPresent([String].self, forKey: .options)
        self.helpText = try container.decodeIfPresent(String.self, forKey: .helpText)
    }
}

// MARK: - Native Plugin UI Specs

/// Layout mode requested for a plugin step or sub-action.
public enum PluginViewKind: String, Codable, Sendable, Hashable {
    case list
    case listWithPreview
    case detail
    case form
}

/// Key-value row rendered inside previews and detail views.
public struct PluginMetadataRow: Codable, Sendable, Hashable, Identifiable {
    public var id: String { label }
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// Right-hand preview pane content attached to a plugin target item.
public struct PluginPreviewSpec: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case markdown
        case code
        case text
        case imagePath
        case keyValue
    }

    public let type: Kind
    public let title: String?
    public let content: String
    public let language: String?
    public let metadata: [PluginMetadataRow]

    public init(
        type: Kind = .markdown,
        title: String? = nil,
        content: String = "",
        language: String? = nil,
        metadata: [PluginMetadataRow] = []
    ) {
        self.type = type
        self.title = title
        self.content = content
        self.language = language
        self.metadata = metadata
    }

    private enum CodingKeys: String, CodingKey {
        case type, kind, title, content, language, metadata
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let explicitType = try container.decodeIfPresent(Kind.self, forKey: .type) {
            self.type = explicitType
        } else if let aliasKind = try container.decodeIfPresent(Kind.self, forKey: .kind) {
            self.type = aliasKind
        } else {
            self.type = .markdown
        }
        self.title = try container.decodeIfPresent(String.self, forKey: .title)
        self.content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        self.language = try container.decodeIfPresent(String.self, forKey: .language)
        self.metadata = try container.decodeIfPresent([PluginMetadataRow].self, forKey: .metadata) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(content, forKey: .content)
        try container.encodeIfPresent(language, forKey: .language)
        try container.encode(metadata, forKey: .metadata)
    }
}

/// Secondary action available in the `⌘K` actions popover or detail view footer.
public struct PluginSecondaryAction: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: Codable, Sendable, Hashable {
        case runStep(String)
        case openURL(String)
        case openFile(String)
        case revealInFinder(String)
        case copyText(String)

        private enum CodingKeys: String, CodingKey {
            case type, value, target
            case runStep, openURL, openFile, revealInFinder, copyText
        }

        private struct AssociatedValueWrapper: Codable {
            let _0: String
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)

            if let typeRaw = try container.decodeIfPresent(String.self, forKey: .type) {
                let value = try container.decodeIfPresent(String.self, forKey: .value)
                    ?? container.decodeIfPresent(String.self, forKey: .target)
                    ?? ""
                self = try Self.make(type: typeRaw, value: value, container: container)
                return
            }

            if let value = Self.decodeDirectOrWrapped(forKey: .runStep, in: container) {
                self = .runStep(value)
            } else if let value = Self.decodeDirectOrWrapped(forKey: .openURL, in: container) {
                self = .openURL(value)
            } else if let value = Self.decodeDirectOrWrapped(forKey: .openFile, in: container) {
                self = .openFile(value)
            } else if let value = Self.decodeDirectOrWrapped(forKey: .revealInFinder, in: container) {
                self = .revealInFinder(value)
            } else if let value = Self.decodeDirectOrWrapped(forKey: .copyText, in: container) {
                self = .copyText(value)
            } else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: decoder.codingPath,
                        debugDescription: "Unable to decode PluginSecondaryAction.Kind"
                    )
                )
            }
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .runStep(let value):
                try container.encode("runStep", forKey: .type)
                try container.encode(value, forKey: .value)
            case .openURL(let value):
                try container.encode("openURL", forKey: .type)
                try container.encode(value, forKey: .value)
            case .openFile(let value):
                try container.encode("openFile", forKey: .type)
                try container.encode(value, forKey: .value)
            case .revealInFinder(let value):
                try container.encode("revealInFinder", forKey: .type)
                try container.encode(value, forKey: .value)
            case .copyText(let value):
                try container.encode("copyText", forKey: .type)
                try container.encode(value, forKey: .value)
            }
        }

        private static func make(
            type: String,
            value: String,
            container: KeyedDecodingContainer<CodingKeys>
        ) throws -> Kind {
            switch type {
            case "runStep":
                return .runStep(value)
            case "openURL":
                return .openURL(value)
            case "openFile":
                return .openFile(value)
            case "revealInFinder":
                return .revealInFinder(value)
            case "copyText":
                return .copyText(value)
            default:
                throw DecodingError.dataCorruptedError(
                    forKey: .type,
                    in: container,
                    debugDescription: "Unknown PluginSecondaryAction.Kind type: \"\(type)\""
                )
            }
        }

        private static func decodeDirectOrWrapped(
            forKey key: CodingKeys,
            in container: KeyedDecodingContainer<CodingKeys>
        ) -> String? {
            if let direct = try? container.decodeIfPresent(String.self, forKey: key) {
                return direct
            }
            if let wrapped = try? container.decodeIfPresent(AssociatedValueWrapper.self, forKey: key) {
                return wrapped._0
            }
            return nil
        }
    }

    public let id: String
    public let title: String
    public let icon: String?
    public let shortcut: String?
    public let kind: Kind

    public init(
        id: String,
        title: String,
        icon: String? = nil,
        shortcut: String? = nil,
        kind: Kind
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.shortcut = shortcut
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, icon, shortcut, kind
        case type, value, target
        case runStep, openURL, openFile, revealInFinder, copyText
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let title = try container.decode(String.self, forKey: .title)
        self.title = title
        self.icon = try container.decodeIfPresent(String.self, forKey: .icon)
        self.shortcut = try container.decodeIfPresent(String.self, forKey: .shortcut)

        let decodedKind: Kind
        if container.contains(.kind) {
            if let nested = try? container.decode(Kind.self, forKey: .kind) {
                decodedKind = nested
            } else if let kindType = try? container.decode(String.self, forKey: .kind) {
                let value = try container.decodeIfPresent(String.self, forKey: .value)
                    ?? container.decodeIfPresent(String.self, forKey: .target)
                    ?? ""
                decodedKind = try Self.makeFlatKind(type: kindType, value: value, codingPath: decoder.codingPath)
            } else {
                decodedKind = try container.decode(Kind.self, forKey: .kind)
            }
        } else if let flatType = try container.decodeIfPresent(String.self, forKey: .type) {
            let value = try container.decodeIfPresent(String.self, forKey: .value)
                ?? container.decodeIfPresent(String.self, forKey: .target)
                ?? ""
            decodedKind = try Self.makeFlatKind(type: flatType, value: value, codingPath: decoder.codingPath)
        } else if let value = try container.decodeIfPresent(String.self, forKey: .runStep) {
            decodedKind = .runStep(value)
        } else if let value = try container.decodeIfPresent(String.self, forKey: .openURL) {
            decodedKind = .openURL(value)
        } else if let value = try container.decodeIfPresent(String.self, forKey: .openFile) {
            decodedKind = .openFile(value)
        } else if let value = try container.decodeIfPresent(String.self, forKey: .revealInFinder) {
            decodedKind = .revealInFinder(value)
        } else if let value = try container.decodeIfPresent(String.self, forKey: .copyText) {
            decodedKind = .copyText(value)
        } else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "PluginSecondaryAction requires a kind, type/value, or action field (runStep/openURL/openFile/revealInFinder/copyText)."
                )
            )
        }

        self.kind = decodedKind
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? title
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encodeIfPresent(shortcut, forKey: .shortcut)
        try container.encode(kind, forKey: .kind)
    }

    private static func makeFlatKind(
        type: String,
        value: String,
        codingPath: [any CodingKey]
    ) throws -> Kind {
        switch type {
        case "runStep":
            return .runStep(value)
        case "openURL":
            return .openURL(value)
        case "openFile":
            return .openFile(value)
        case "revealInFinder":
            return .revealInFinder(value)
        case "copyText":
            return .copyText(value)
        default:
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Unknown PluginSecondaryAction type: \"\(type)\""
                )
            )
        }
    }
}

/// Full-pane detail view returned by a plugin step or execution result.
public struct PluginDetailSpec: Codable, Sendable, Hashable {
    public let title: String
    public let subtitle: String?
    public let icon: IconSpec?
    public let markdown: String
    public let metadata: [PluginMetadataRow]
    public let actions: [PluginSecondaryAction]

    public init(
        title: String,
        subtitle: String? = nil,
        icon: IconSpec? = nil,
        markdown: String = "",
        metadata: [PluginMetadataRow] = [],
        actions: [PluginSecondaryAction] = []
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.markdown = markdown
        self.metadata = metadata
        self.actions = actions
    }

    private enum CodingKeys: String, CodingKey {
        case title, subtitle, icon, markdown, metadata, actions
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        if let iconSpec = try? container.decodeIfPresent(IconSpec.self, forKey: .icon) {
            self.icon = iconSpec
        } else if let iconString = try? container.decodeIfPresent(String.self, forKey: .icon) {
            self.icon = PluginIconResolver.resolve(iconString, pluginDirectory: nil)
        } else {
            self.icon = nil
        }
        self.markdown = try container.decodeIfPresent(String.self, forKey: .markdown) ?? ""
        self.metadata = try container.decodeIfPresent([PluginMetadataRow].self, forKey: .metadata) ?? []
        self.actions = try container.decodeIfPresent([PluginSecondaryAction].self, forKey: .actions) ?? []
    }
}

/// Field definition inside a native plugin form.
public struct PluginFormField: Codable, Sendable, Hashable, Identifiable {
    public enum FieldType: String, Codable, Sendable, Hashable {
        case text
        case textarea
        case select
        case toggle
        case date
    }

    public let id: String
    public let label: String
    public let type: FieldType
    public let placeholder: String?
    public let defaultValue: String?
    public let required: Bool
    public let options: [String]?

    public init(
        id: String,
        label: String,
        type: FieldType = .text,
        placeholder: String? = nil,
        defaultValue: String? = nil,
        required: Bool = false,
        options: [String]? = nil
    ) {
        self.id = id
        self.label = label
        self.type = type
        self.placeholder = placeholder
        self.defaultValue = defaultValue
        self.required = required
        self.options = options
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, type, placeholder, defaultValue, required, options
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.label = try container.decodeIfPresent(String.self, forKey: .label) ?? id
        self.type = try container.decodeIfPresent(FieldType.self, forKey: .type) ?? .text
        self.placeholder = try container.decodeIfPresent(String.self, forKey: .placeholder)
        self.defaultValue = try container.decodeIfPresent(String.self, forKey: .defaultValue)
        self.required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? false
        self.options = try container.decodeIfPresent([String].self, forKey: .options)
    }
}

/// Native multi-field form rendered inside the Flit launcher panel.
public struct PluginFormSpec: Codable, Sendable, Hashable {
    public let title: String
    public let subtitle: String?
    public let submitLabel: String
    public let submitStepID: String
    public let fields: [PluginFormField]

    public init(
        title: String,
        subtitle: String? = nil,
        submitLabel: String = "Submit",
        submitStepID: String = "",
        fields: [PluginFormField] = []
    ) {
        self.title = title
        self.subtitle = subtitle
        self.submitLabel = submitLabel
        self.submitStepID = submitStepID
        self.fields = fields
    }

    private enum CodingKeys: String, CodingKey {
        case title, subtitle, submitLabel, submitStepID, fields
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        self.submitLabel = try container.decodeIfPresent(String.self, forKey: .submitLabel) ?? "Submit"
        self.submitStepID = try container.decodeIfPresent(String.self, forKey: .submitStepID) ?? ""
        self.fields = try container.decodeIfPresent([PluginFormField].self, forKey: .fields) ?? []
    }
}

// MARK: - Manifest

/// Second-stage sub-action declared inside a plugin action.
public struct PluginSubActionManifest: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let aliases: [String]
    public let icon: String?
    public let hasItems: Bool
    public let acceptsFreeText: Bool
    public let promoteToRoot: Bool
    public let urlTemplate: String?
    public let view: PluginViewKind?
    public let form: PluginFormSpec?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        aliases: [String] = [],
        icon: String? = nil,
        hasItems: Bool = false,
        acceptsFreeText: Bool = false,
        promoteToRoot: Bool = false,
        urlTemplate: String? = nil,
        view: PluginViewKind? = nil,
        form: PluginFormSpec? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.aliases = aliases
        self.icon = icon
        self.hasItems = hasItems
        self.acceptsFreeText = acceptsFreeText
        self.promoteToRoot = promoteToRoot
        self.urlTemplate = urlTemplate
        self.view = view
        self.form = form
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, aliases, icon, hasItems, acceptsFreeText, promoteToRoot, urlTemplate, view, form
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        self.aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
        self.icon = try container.decodeIfPresent(String.self, forKey: .icon)
        self.hasItems = try container.decodeIfPresent(Bool.self, forKey: .hasItems) ?? false
        self.acceptsFreeText = try container.decodeIfPresent(Bool.self, forKey: .acceptsFreeText) ?? false
        self.promoteToRoot = try container.decodeIfPresent(Bool.self, forKey: .promoteToRoot) ?? false
        self.urlTemplate = try container.decodeIfPresent(String.self, forKey: .urlTemplate)
        self.view = try container.decodeIfPresent(PluginViewKind.self, forKey: .view)
        self.form = try container.decodeIfPresent(PluginFormSpec.self, forKey: .form)
    }
}

/// Top-level action exposed by a plugin in Flit's Stage 1 Action pill.
public struct PluginActionManifest: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let aliases: [String]
    public let subtitle: String?
    public let icon: String?
    public let placeholder: String?
    public let promoteToRoot: Bool
    public let urlTemplate: String?
    public let acceptsFreeText: Bool
    public let subActions: [PluginSubActionManifest]

    public init(
        id: String,
        title: String,
        aliases: [String] = [],
        subtitle: String? = nil,
        icon: String? = nil,
        placeholder: String? = nil,
        promoteToRoot: Bool = false,
        urlTemplate: String? = nil,
        acceptsFreeText: Bool = false,
        subActions: [PluginSubActionManifest] = []
    ) {
        self.id = id
        self.title = title
        self.aliases = aliases
        self.subtitle = subtitle
        self.icon = icon
        self.placeholder = placeholder
        self.promoteToRoot = promoteToRoot
        self.urlTemplate = urlTemplate
        self.acceptsFreeText = acceptsFreeText
        self.subActions = subActions
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, aliases, subtitle, icon, placeholder, promoteToRoot, urlTemplate, acceptsFreeText, subActions
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        self.icon = try container.decodeIfPresent(String.self, forKey: .icon)
        self.placeholder = try container.decodeIfPresent(String.self, forKey: .placeholder)
        self.promoteToRoot = try container.decodeIfPresent(Bool.self, forKey: .promoteToRoot) ?? false
        self.urlTemplate = try container.decodeIfPresent(String.self, forKey: .urlTemplate)
        self.acceptsFreeText = try container.decodeIfPresent(Bool.self, forKey: .acceptsFreeText) ?? false
        self.subActions = try container.decodeIfPresent([PluginSubActionManifest].self, forKey: .subActions) ?? []
    }
}

/// Decoded contents of a plugin's `plugin.json` manifest.
public struct PluginManifest: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let version: String
    public let description: String
    public let author: String
    public let category: String
    public let icon: String
    public let entry: String?
    public let permissions: [String]
    public let settings: [PluginSettingSchema]
    public let actions: [PluginActionManifest]
    public let hiddenApps: [String]
    public let hasExplicitHiddenApps: Bool

    public init(
        id: String,
        name: String,
        version: String,
        description: String = "",
        author: String = "",
        category: String = "General",
        icon: String = "sf:puzzlepiece.extension",
        entry: String? = nil,
        permissions: [String] = [],
        settings: [PluginSettingSchema] = [],
        actions: [PluginActionManifest] = [],
        hiddenApps: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.author = author
        self.category = category
        self.icon = icon
        self.entry = entry
        self.permissions = permissions
        self.settings = settings
        self.actions = actions
        self.hiddenApps = hiddenApps ?? []
        self.hasExplicitHiddenApps = (hiddenApps != nil)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, description, author, category, icon, entry, permissions, settings, actions
        case hiddenApps, suppressedApps
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.version = try container.decode(String.self, forKey: .version)
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.author = try container.decodeIfPresent(String.self, forKey: .author) ?? ""
        self.category = try container.decodeIfPresent(String.self, forKey: .category) ?? "General"
        self.icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? "sf:puzzlepiece.extension"
        self.entry = try container.decodeIfPresent(String.self, forKey: .entry)
        self.permissions = try container.decodeIfPresent([String].self, forKey: .permissions) ?? []
        self.settings = try container.decodeIfPresent([PluginSettingSchema].self, forKey: .settings) ?? []
        self.actions = try container.decodeIfPresent([PluginActionManifest].self, forKey: .actions) ?? []
        if container.contains(.hiddenApps) {
            self.hiddenApps = try container.decode([String].self, forKey: .hiddenApps)
            self.hasExplicitHiddenApps = true
        } else if container.contains(.suppressedApps) {
            self.hiddenApps = try container.decode([String].self, forKey: .suppressedApps)
            self.hasExplicitHiddenApps = true
        } else {
            self.hiddenApps = []
            self.hasExplicitHiddenApps = false
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(version, forKey: .version)
        try container.encode(description, forKey: .description)
        try container.encode(author, forKey: .author)
        try container.encode(category, forKey: .category)
        try container.encode(icon, forKey: .icon)
        try container.encodeIfPresent(entry, forKey: .entry)
        try container.encode(permissions, forKey: .permissions)
        try container.encode(settings, forKey: .settings)
        try container.encode(actions, forKey: .actions)
        if hasExplicitHiddenApps || !hiddenApps.isEmpty {
            try container.encode(hiddenApps, forKey: .hiddenApps)
        }
    }
}

// MARK: - Navigation & Runtime DTOs

/// One navigation frame in the multi-step plugin drill-down breadcrumb stack.
public struct PluginBreadcrumbStep: Codable, Sendable, Hashable {
    public let pluginID: String
    public let actionID: String
    public let stepID: String
    public let title: String
    public let placeholder: String
    public let icon: IconSpec

    public init(
        pluginID: String,
        actionID: String,
        stepID: String,
        title: String,
        placeholder: String = "Search...",
        icon: IconSpec = .sfSymbol(name: "puzzlepiece.extension")
    ) {
        self.pluginID = pluginID
        self.actionID = actionID
        self.stepID = stepID
        self.title = title
        self.placeholder = placeholder
        self.icon = icon
    }
}

/// Payload carried by `TargetPayload.pluginItem` inside `TargetItem`.
public struct PluginItemPayload: Codable, Sendable, Hashable {
    public let pluginID: String
    public let stepID: String
    public let itemID: String
    public let data: [String: String]
    public let pushesStepID: String?
    public let pushTitle: String?
    public let pushPlaceholder: String?
    public let urlTemplate: String?
    public let preview: PluginPreviewSpec?
    public let secondaryActions: [PluginSecondaryAction]
    public let form: PluginFormSpec?
    public let viewKind: PluginViewKind?

    public init(
        pluginID: String,
        stepID: String,
        itemID: String,
        data: [String: String] = [:],
        pushesStepID: String? = nil,
        pushTitle: String? = nil,
        pushPlaceholder: String? = nil,
        urlTemplate: String? = nil,
        preview: PluginPreviewSpec? = nil,
        secondaryActions: [PluginSecondaryAction] = [],
        form: PluginFormSpec? = nil,
        viewKind: PluginViewKind? = nil
    ) {
        self.pluginID = pluginID
        self.stepID = stepID
        self.itemID = itemID
        self.data = data
        self.pushesStepID = pushesStepID
        self.pushTitle = pushTitle
        self.pushPlaceholder = pushPlaceholder
        self.urlTemplate = urlTemplate
        self.preview = preview
        self.secondaryActions = secondaryActions
        self.form = form
        self.viewKind = viewKind
    }
}

/// JSON transfer object returned by a JavaScript plugin's `items()` function.
public struct PluginListItemDTO: Codable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let kindHint: String?
    public let icon: String?
    public let data: [String: String]
    public let pushesStepID: String?
    public let pushTitle: String?
    public let pushPlaceholder: String?
    public let preview: PluginPreviewSpec?
    public let secondaryActions: [PluginSecondaryAction]

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        kindHint: String? = nil,
        icon: String? = nil,
        data: [String: String] = [:],
        pushesStepID: String? = nil,
        pushTitle: String? = nil,
        pushPlaceholder: String? = nil,
        preview: PluginPreviewSpec? = nil,
        secondaryActions: [PluginSecondaryAction] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kindHint = kindHint
        self.icon = icon
        self.data = data
        self.pushesStepID = pushesStepID
        self.pushTitle = pushTitle
        self.pushPlaceholder = pushPlaceholder
        self.preview = preview
        self.secondaryActions = secondaryActions
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, kindHint, icon, data
        case pushesStepID, pushTitle, pushPlaceholder, preview, secondaryActions
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        self.kindHint = try container.decodeIfPresent(String.self, forKey: .kindHint)
        self.icon = try container.decodeIfPresent(String.self, forKey: .icon)
        self.data = try container.decodeIfPresent([String: String].self, forKey: .data) ?? [:]
        self.pushesStepID = try container.decodeIfPresent(String.self, forKey: .pushesStepID)
        self.pushTitle = try container.decodeIfPresent(String.self, forKey: .pushTitle)
        self.pushPlaceholder = try container.decodeIfPresent(String.self, forKey: .pushPlaceholder)
        self.preview = try container.decodeIfPresent(PluginPreviewSpec.self, forKey: .preview)
        self.secondaryActions = try container.decodeIfPresent([PluginSecondaryAction].self, forKey: .secondaryActions) ?? []
    }
}

/// Response returned from a plugin step query.
public struct PluginStepResponse: Codable, Sendable, Hashable {
    public let view: PluginViewKind
    public let showPreview: Bool
    public let items: [PluginListItemDTO]
    public let detail: PluginDetailSpec?
    public let form: PluginFormSpec?
    public let message: String?

    public init(
        view: PluginViewKind = .list,
        showPreview: Bool = false,
        items: [PluginListItemDTO] = [],
        detail: PluginDetailSpec? = nil,
        form: PluginFormSpec? = nil,
        message: String? = nil
    ) {
        self.view = view
        self.showPreview = showPreview
        self.items = items
        self.detail = detail
        self.form = form
        self.message = message
    }

    private enum CodingKeys: String, CodingKey {
        case view, showPreview, items, detail, form, message
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let view = try container.decodeIfPresent(PluginViewKind.self, forKey: .view) ?? .list
        self.view = view
        self.showPreview = try container.decodeIfPresent(Bool.self, forKey: .showPreview) ?? (view == .listWithPreview)
        self.items = try container.decodeIfPresent([PluginListItemDTO].self, forKey: .items) ?? []
        self.detail = try container.decodeIfPresent(PluginDetailSpec.self, forKey: .detail)
        self.form = try container.decodeIfPresent(PluginFormSpec.self, forKey: .form)
        self.message = try container.decodeIfPresent(String.self, forKey: .message)
    }
}

/// Result returned by a plugin's `run()` function.
public struct PluginExecutionResult: Codable, Sendable, Hashable {
    public let message: String?
    public let shouldDismiss: Bool
    public let pushStepID: String?
    public let pushTitle: String?
    public let pushPlaceholder: String?
    public let detail: PluginDetailSpec?
    public let form: PluginFormSpec?
    public let openURL: String?
    public let copyText: String?
    public let pasteText: String?

    public init(
        message: String? = nil,
        shouldDismiss: Bool = true,
        pushStepID: String? = nil,
        pushTitle: String? = nil,
        pushPlaceholder: String? = nil,
        detail: PluginDetailSpec? = nil,
        form: PluginFormSpec? = nil,
        openURL: String? = nil,
        copyText: String? = nil,
        pasteText: String? = nil
    ) {
        self.message = message
        self.shouldDismiss = shouldDismiss
        self.pushStepID = pushStepID
        self.pushTitle = pushTitle
        self.pushPlaceholder = pushPlaceholder
        self.detail = detail
        self.form = form
        self.openURL = openURL
        self.copyText = copyText
        self.pasteText = pasteText
    }

    private enum CodingKeys: String, CodingKey {
        case message, shouldDismiss, pushStepID, pushTitle, pushPlaceholder
        case detail, form, openURL, copyText, pasteText
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.message = try container.decodeIfPresent(String.self, forKey: .message)
        let pushStepID = try container.decodeIfPresent(String.self, forKey: .pushStepID)
        let detail = try container.decodeIfPresent(PluginDetailSpec.self, forKey: .detail)
        let form = try container.decodeIfPresent(PluginFormSpec.self, forKey: .form)
        self.pushStepID = pushStepID
        self.pushTitle = try container.decodeIfPresent(String.self, forKey: .pushTitle)
        self.pushPlaceholder = try container.decodeIfPresent(String.self, forKey: .pushPlaceholder)
        self.detail = detail
        self.form = form
        self.openURL = try container.decodeIfPresent(String.self, forKey: .openURL)
        self.copyText = try container.decodeIfPresent(String.self, forKey: .copyText)
        self.pasteText = try container.decodeIfPresent(String.self, forKey: .pasteText)
        let staysOpen = pushStepID != nil || detail != nil || form != nil
        self.shouldDismiss = try container.decodeIfPresent(Bool.self, forKey: .shouldDismiss) ?? !staysOpen
    }
}

// MARK: - Installation Records

/// Origin of an installed plugin bundle.
public enum PluginInstallSource: Codable, Sendable, Hashable {
    case local
    case marketplace(sha256: String)
}

/// Staged marketplace update awaiting user approval because permissions expanded.
public struct PluginPendingUpdate: Codable, Sendable, Hashable {
    public let version: String
    public let addedPermissions: [String]
    public let sha256: String
    public let files: [String: String]

    public init(
        version: String,
        addedPermissions: [String],
        sha256: String,
        files: [String: String]
    ) {
        self.version = version
        self.addedPermissions = addedPermissions
        self.sha256 = sha256
        self.files = files
    }
}

/// Persisted metadata record for a plugin installed on disk.
public struct InstalledPluginRecord: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let manifest: PluginManifest
    public let directoryURL: URL
    public let source: PluginInstallSource
    public var isEnabled: Bool
    public var localExecApproved: Bool
    public var approvedPermissions: [String]
    public var pendingUpdate: PluginPendingUpdate?
    public var hideAppsInFirstSearch: Bool

    public init(
        id: String,
        manifest: PluginManifest,
        directoryURL: URL,
        source: PluginInstallSource,
        isEnabled: Bool = true,
        localExecApproved: Bool = false,
        approvedPermissions: [String] = [],
        pendingUpdate: PluginPendingUpdate? = nil,
        hideAppsInFirstSearch: Bool = true
    ) {
        self.id = id
        self.manifest = manifest
        self.directoryURL = directoryURL
        self.source = source
        self.isEnabled = isEnabled
        self.localExecApproved = localExecApproved
        self.approvedPermissions = approvedPermissions
        self.pendingUpdate = pendingUpdate
        self.hideAppsInFirstSearch = hideAppsInFirstSearch
    }

    private enum CodingKeys: String, CodingKey {
        case id, manifest, directoryURL, source, isEnabled, localExecApproved, approvedPermissions, pendingUpdate
        case hideAppsInFirstSearch
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.manifest = try container.decode(PluginManifest.self, forKey: .manifest)
        self.directoryURL = try container.decode(URL.self, forKey: .directoryURL)
        self.source = try container.decode(PluginInstallSource.self, forKey: .source)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.localExecApproved = try container.decodeIfPresent(Bool.self, forKey: .localExecApproved) ?? false
        self.approvedPermissions = try container.decodeIfPresent([String].self, forKey: .approvedPermissions) ?? []
        self.pendingUpdate = try container.decodeIfPresent(PluginPendingUpdate.self, forKey: .pendingUpdate)
        self.hideAppsInFirstSearch = try container.decodeIfPresent(Bool.self, forKey: .hideAppsInFirstSearch) ?? true
    }
}

// MARK: - Icon Resolver

/// Resolves compact plugin icon strings (`sf:`, `emoji:`, `app:`, `file:`, `badge:`) into `IconSpec`.
public enum PluginIconResolver {
    public static func resolve(_ spec: String?, pluginDirectory: URL? = nil) -> IconSpec {
        guard let trimmed = spec?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return .sfSymbol(name: "puzzlepiece.extension")
        }

        if trimmed.hasPrefix("sf:") {
            let body = String(trimmed.dropFirst("sf:".count))
            let (name, tintHex) = splitValueAndTint(body)
            guard !name.isEmpty else {
                return .sfSymbol(name: "puzzlepiece.extension")
            }
            return .sfSymbol(name: name, tintHex: tintHex)
        }

        if trimmed.hasPrefix("emoji:") {
            let emoji = String(trimmed.dropFirst("emoji:".count))
            return emoji.isEmpty ? .sfSymbol(name: "puzzlepiece.extension") : .emoji(emoji)
        }

        if trimmed.hasPrefix("app:") {
            let appName = String(trimmed.dropFirst("app:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !appName.isEmpty else {
                return .sfSymbol(name: "app.dashed")
            }
            return resolveApplication(appName)
        }

        if trimmed.hasPrefix("file:") {
            let rawPath = String(trimmed.dropFirst("file:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawPath.isEmpty else {
                return .sfSymbol(name: "puzzlepiece.extension")
            }
            let expanded = (rawPath as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") {
                return .filePath(expanded)
            }
            if let pluginDirectory {
                return .filePath(pluginDirectory.appendingPathComponent(expanded).path)
            }
            return .filePath(expanded)
        }

        if trimmed.hasPrefix("badge:") {
            let body = String(trimmed.dropFirst("badge:".count))
            let (text, tintHex) = splitValueAndTint(body)
            guard !text.isEmpty else {
                return .sfSymbol(name: "puzzlepiece.extension")
            }
            return .badgeText(text, tintHex: tintHex)
        }

        return .sfSymbol(name: "puzzlepiece.extension")
    }

    private static func splitValueAndTint(_ body: String) -> (String, String?) {
        guard let separator = body.firstIndex(of: ":") else {
            return (body.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }
        let value = String(body[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTint = String(body[body.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (value, rawTint.isEmpty ? nil : rawTint)
    }

    private static func resolveApplication(_ appName: String) -> IconSpec {
        let fm = FileManager.default
        let bundleName = appName.hasSuffix(".app") ? appName : "\(appName).app"
        let searchDirectories = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            NSHomeDirectory() + "/Applications"
        ]

        for directory in searchDirectories {
            let candidate = "\(directory)/\(bundleName)"
            if fm.fileExists(atPath: candidate) {
                return .appBundle(path: candidate)
            }
        }

        if appName.contains("."), !appName.hasSuffix(".app"),
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appName) {
            return .appBundle(path: appURL.path)
        }

        return .sfSymbol(name: "app.dashed")
    }
}
