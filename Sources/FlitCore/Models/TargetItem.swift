import Foundation

/// Contiguous character-offset range within a candidate string, used to underline matched
/// prefixes and fuzzy characters inside the capsule pill and dropdown rows.
public struct MatchedRange: Sendable, Codable, Hashable {
    /// Inclusive starting character index (Swift `Character` offset, not UTF-16 code unit).
    public let lowerBound: Int
    /// Exclusive ending character index (Swift `Character` offset).
    public let upperBound: Int

    public var length: Int { max(0, upperBound - lowerBound) }
    public var isEmpty: Bool { lowerBound >= upperBound }

    public init(lowerBound: Int, upperBound: Int) {
        self.lowerBound = min(lowerBound, upperBound)
        self.upperBound = max(lowerBound, upperBound)
    }

    public init(_ range: Range<Int>) {
        self.lowerBound = range.lowerBound
        self.upperBound = range.upperBound
    }

    /// Converts this character-offset range to a `Range<String.Index>` if valid for `string`.
    public func stringIndexRange(in string: String) -> Range<String.Index>? {
        guard lowerBound >= 0, upperBound >= lowerBound else { return nil }
        guard let start = string.index(string.startIndex, offsetBy: lowerBound, limitedBy: string.endIndex),
              let end = string.index(string.startIndex, offsetBy: upperBound, limitedBy: string.endIndex),
              start < end else {
            return nil
        }
        return start..<end
    }
}

/// Built-in macOS system commands executed by `SystemCommandProvider`.
public enum SystemCommand: String, Sendable, Codable, Hashable, CaseIterable {
    case sleep
    case restart
    case shutDown
    case lockScreen
    case emptyTrash
    case toggleDarkMode
    case logOut
    case screenSaver
    case muteToggle
}

/// Duration option for Caffeinate keep-awake sessions.
public struct CaffeinateDuration: Sendable, Codable, Hashable {
    public let id: String
    public let title: String
    /// Duration in seconds; `nil` means indefinite (or stop when `isStopAction == true`).
    public let seconds: TimeInterval?
    public let isStopAction: Bool

    public init(id: String, title: String, seconds: TimeInterval?, isStopAction: Bool = false) {
        self.id = id
        self.title = title
        self.seconds = seconds
        self.isStopAction = isStopAction
    }
}

/// Rich metadata for an emoji target item.
public struct EmojiPayload: Sendable, Codable, Hashable {
    public let character: String
    public let name: String
    public let keywords: [String]
    public let category: EmojiCategory
    public let shortcode: String?
    public let skinToneVariants: [String]

    public init(
        character: String,
        name: String,
        keywords: [String] = [],
        category: EmojiCategory = .smileys,
        shortcode: String? = nil,
        skinToneVariants: [String] = []
    ) {
        self.character = character
        self.name = name
        self.keywords = keywords
        self.category = category
        self.shortcode = shortcode
        self.skinToneVariants = skinToneVariants
    }
}

/// Content classification for clipboard history entries.
public enum ClipboardContentKind: String, Sendable, Codable, Hashable, CaseIterable {
    case text
    case url
    case image
    case file
    case color
}

/// Rich metadata for a clipboard history entry.
public struct ClipboardItemPayload: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let kind: ClipboardContentKind
    public let text: String?
    public let url: URL?
    public let imageData: Data?
    public let imagePath: String?
    public let fileURLs: [URL]?
    public let sourceAppName: String?
    public let sourceBundleID: String?
    public let copiedAt: Date
    public let previewTitle: String
    public let previewSubtitle: String?
    public let byteCount: Int?
    public let isPinned: Bool

    public init(
        id: String,
        kind: ClipboardContentKind,
        text: String? = nil,
        url: URL? = nil,
        imageData: Data? = nil,
        imagePath: String? = nil,
        fileURLs: [URL]? = nil,
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        copiedAt: Date = .now,
        previewTitle: String,
        previewSubtitle: String? = nil,
        byteCount: Int? = nil,
        isPinned: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.url = url
        self.imageData = imageData
        self.imagePath = imagePath
        self.fileURLs = fileURLs
        self.sourceAppName = sourceAppName
        self.sourceBundleID = sourceBundleID
        self.copiedAt = copiedAt
        self.previewTitle = previewTitle
        self.previewSubtitle = previewSubtitle
        self.byteCount = byteCount
        self.isPinned = isPinned
    }
}

/// One day in a 5-day weather forecast rendered inside `WeatherDetailView`.
public struct DailyForecast: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let weekdayLabel: String
    public let weatherCode: Int
    public let sfSymbol: String
    public let highC: Double
    public let lowC: Double
    public let precipProbability: Int

    public init(
        id: String,
        weekdayLabel: String,
        weatherCode: Int,
        sfSymbol: String,
        highC: Double,
        lowC: Double,
        precipProbability: Int
    ) {
        self.id = id
        self.weekdayLabel = weekdayLabel
        self.weatherCode = weatherCode
        self.sfSymbol = sfSymbol
        self.highC = highC
        self.lowC = lowC
        self.precipProbability = precipProbability
    }
}

/// Complete current-weather and 5-day forecast snapshot returned by `WeatherProvider`.
public struct WeatherReport: Equatable, Hashable, Codable, Sendable {
    public let locationName: String
    public let country: String
    public let latitude: Double
    public let longitude: Double
    public let timeZoneIdentifier: String
    public let currentTempC: Double
    public let feelsLikeC: Double
    public let humidityPercent: Int
    public let windSpeedKmh: Double
    public let precipitationProbability: Int
    public let weatherCode: Int
    public let conditionText: String
    public let sfSymbol: String
    public let isDay: Bool
    public let fetchedAt: Date
    public let daily: [DailyForecast]

    public init(
        locationName: String,
        country: String,
        latitude: Double,
        longitude: Double,
        timeZoneIdentifier: String,
        currentTempC: Double,
        feelsLikeC: Double,
        humidityPercent: Int,
        windSpeedKmh: Double,
        precipitationProbability: Int,
        weatherCode: Int,
        conditionText: String,
        sfSymbol: String,
        isDay: Bool,
        fetchedAt: Date = .now,
        daily: [DailyForecast]
    ) {
        self.locationName = locationName
        self.country = country
        self.latitude = latitude
        self.longitude = longitude
        self.timeZoneIdentifier = timeZoneIdentifier
        self.currentTempC = currentTempC
        self.feelsLikeC = feelsLikeC
        self.humidityPercent = humidityPercent
        self.windSpeedKmh = windSpeedKmh
        self.precipitationProbability = precipitationProbability
        self.weatherCode = weatherCode
        self.conditionText = conditionText
        self.sfSymbol = sfSymbol
        self.isDay = isDay
        self.fetchedAt = fetchedAt
        self.daily = daily
    }

    public func summaryText(unit: TemperatureUnit) -> String {
        let temp = unit.format(celsius: currentTempC)
        let feels = unit.format(celsius: feelsLikeC)
        let wind = unit.resolvedUsesFahrenheit
            ? "\(Int((windSpeedKmh * 0.621371).rounded())) mph"
            : "\(Int(windSpeedKmh.rounded())) km/h"
        let location = country.isEmpty || locationName.caseInsensitiveCompare(country) == .orderedSame
            ? locationName
            : "\(locationName), \(country)"
        var parts = ["\(location): \(temp), \(conditionText)", "Feels like \(feels)", "Humidity \(humidityPercent)%", "Wind \(wind)"]
        if let today = daily.first {
            parts.append("H \(unit.format(celsius: today.highC, includeUnit: false)) / L \(unit.format(celsius: today.lowC, includeUnit: false))")
        }
        return parts.joined(separator: " · ")
    }
}

/// Typed payload carried by a `TargetItem`.
public enum TargetPayload: Sendable, Codable, Hashable {
    case appURL(URL)
    case fileURL(URL)
    case folderURL(URL)
    case systemCommand(SystemCommand)
    case caffeinateDuration(CaffeinateDuration)
    case emoji(EmojiPayload)
    case clipboardItem(ClipboardItemPayload)
    case worldLocation(WorldLocation)
    case currentLocationWeather
    case customWeatherQuery(String)
    case pluginItem(PluginItemPayload)
    case text(String)
}

/// A second-stage candidate item rendered in the target dropdown or rich prototype view.
public struct TargetItem: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let kindHint: String?
    public let icon: IconSpec
    public let payload: TargetPayload
    public var matchScore: Double
    public var matchedRanges: [MatchedRange]

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        kindHint: String? = nil,
        icon: IconSpec,
        payload: TargetPayload,
        matchScore: Double = 0,
        matchedRanges: [MatchedRange] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kindHint = kindHint
        self.icon = icon
        self.payload = payload
        self.matchScore = matchScore
        self.matchedRanges = matchedRanges
    }
}

/// Ranked primary action match returned by `ActionRegistry.matchActions`.
public struct ActionMatch: Identifiable, Sendable, Hashable {
    public var id: String { action.id }
    public let action: FlitAction
    public let score: Double
    /// Matched character ranges within `action.title` (empty when matched solely via alias).
    public let matchedRanges: [MatchedRange]
    /// The alias that produced the best match, when not matched directly on `action.title`.
    public let matchedAlias: String?

    public init(
        action: FlitAction,
        score: Double,
        matchedRanges: [MatchedRange] = [],
        matchedAlias: String? = nil
    ) {
        self.action = action
        self.score = score
        self.matchedRanges = matchedRanges
        self.matchedAlias = matchedAlias
    }
}
