import Foundation

/// Rich prototype views that support switching between Tuna's compact 4-row dropdown
/// and an expanded visual picker via Command+G.
public enum PrototypeKind: String, Sendable, Codable, Hashable, CaseIterable {
    case emoji
    case clipboard
}

/// Presentation mode for actions that support a rich prototype (Emoji / Clipboard).
public enum PrototypePresentationMode: String, Sendable, Codable, Hashable, CaseIterable {
    case compact
    case rich

    public var toggled: PrototypePresentationMode {
        switch self {
        case .compact: .rich
        case .rich: .compact
        }
    }

    public var displayName: String {
        switch self {
        case .compact: "Compact"
        case .rich: "Rich"
        }
    }
}

/// Presentation mode cycled via Command+G for the primary `Open` action.
public enum OpenPrototypeMode: String, Sendable, Codable, CaseIterable, Identifiable {
    case smartCompact
    case expandedList
    case appGrid

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smartCompact: "Smart"
        case .expandedList: "List"
        case .appGrid: "Grid"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .smartCompact: "rectangle.stack"
        case .expandedList: "list.bullet"
        case .appGrid: "square.grid.3x3"
        }
    }

    public var next: OpenPrototypeMode {
        switch self {
        case .smartCompact: .expandedList
        case .expandedList: .appGrid
        case .appGrid: .smartCompact
        }
    }
}

/// Filter pill selection shown in `OpenExpandedListView` and `OpenAppGridView` when the search field is empty.
public enum OpenTargetFilter: String, Sendable, Codable, CaseIterable, Identifiable {
    case notRunning
    case all
    case running
    case files

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .notRunning: "Not Running"
        case .all: "All"
        case .running: "Running"
        case .files: "Files"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .notRunning: "app.dashed"
        case .all: "square.grid.2x2"
        case .running: "bolt.circle"
        case .files: "doc"
        }
    }
}

/// User-selectable appearance override used in Flit Settings.
public enum AppearancePreference: String, Sendable, Codable, Hashable, CaseIterable {
    case system
    case dark
    case light

    public var displayName: String {
        switch self {
        case .system: "System"
        case .dark: "Dark"
        case .light: "Light"
        }
    }
}

/// Category filter tabs shown in the rich Emoji Grid prototype.
public enum EmojiCategory: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case all
    case recent
    case smileys
    case people
    case animals
    case food
    case travel
    case activities
    case objects
    case symbols
    case flags

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: "All"
        case .recent: "Recent"
        case .smileys: "Smileys"
        case .people: "People"
        case .animals: "Animals"
        case .food: "Food"
        case .travel: "Travel"
        case .activities: "Activities"
        case .objects: "Objects"
        case .symbols: "Symbols"
        case .flags: "Flags"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .recent: "clock"
        case .smileys: "face.smiling"
        case .people: "person"
        case .animals: "pawprint"
        case .food: "fork.knife"
        case .travel: "airplane"
        case .activities: "sportscourt"
        case .objects: "lightbulb"
        case .symbols: "star"
        case .flags: "flag"
        }
    }
}

/// Snapshot of the active Caffeinate keep-awake session shown in the menu bar and capsule hints.
public struct CaffeinateStatus: Sendable, Codable, Equatable, Hashable {
    public var isActive: Bool
    public var endsAt: Date?
    public var label: String?

    public static let inactive = CaffeinateStatus(isActive: false, endsAt: nil, label: nil)

    public init(isActive: Bool, endsAt: Date? = nil, label: String? = nil) {
        self.isActive = isActive
        self.endsAt = endsAt
        self.label = label
    }

    public func remainingSeconds(relativeTo now: Date = .now) -> TimeInterval? {
        guard isActive, let endsAt else { return nil }
        return max(0, endsAt.timeIntervalSince(now))
    }

    public func formattedRemaining(relativeTo now: Date = .now) -> String? {
        guard isActive else { return nil }
        guard let remaining = remainingSeconds(relativeTo: now) else {
            return "Indefinite"
        }
        let total = Int(remaining.rounded(.up))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%dh %02dm", hours, minutes)
        } else if minutes > 0 {
            return String(format: "%dm %02ds", minutes, seconds)
        } else {
            return "\(seconds)s"
        }
    }
}
