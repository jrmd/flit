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

/// Temperature display preference used by `WeatherDetailView` and Settings (`⌘U` toggles live).
public enum TemperatureUnit: String, CaseIterable, Identifiable, Sendable, Codable {
    case automatic
    case celsius
    case fahrenheit

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .automatic: "Automatic"
        case .celsius: "Celsius (°C)"
        case .fahrenheit: "Fahrenheit (°F)"
        }
    }

    public var resolvedUsesFahrenheit: Bool {
        switch self {
        case .fahrenheit:
            true
        case .celsius:
            false
        case .automatic:
            Locale.current.measurementSystem == .us
        }
    }

    public var shortSymbol: String {
        resolvedUsesFahrenheit ? "°F" : "°C"
    }

    public var toggled: TemperatureUnit {
        resolvedUsesFahrenheit ? .celsius : .fahrenheit
    }

    public func convertedValue(fromCelsius celsius: Double) -> Double {
        resolvedUsesFahrenheit ? (celsius * 9.0 / 5.0 + 32.0) : celsius
    }

    public func format(celsius: Double, includeUnit: Bool = true) -> String {
        let rounded = Int(convertedValue(fromCelsius: celsius).rounded())
        return includeUnit ? "\(rounded)\(shortSymbol)" : "\(rounded)°"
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
