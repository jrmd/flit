import CoreLocation
import Foundation
import os

/// Resolved geographic coordinates and display metadata returned by a `LocationProviding`
/// source or geocoding API.
public struct ResolvedCoordinates: Sendable, Equatable, Hashable {
    public let latitude: Double
    public let longitude: Double
    public let locationName: String
    public let country: String
    public let timeZoneIdentifier: String?

    public init(
        latitude: Double,
        longitude: Double,
        locationName: String,
        country: String = "",
        timeZoneIdentifier: String? = nil
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.locationName = locationName
        self.country = country
        self.timeZoneIdentifier = timeZoneIdentifier
    }
}

/// Abstraction over on-demand user location lookup so `WeatherProvider` can be unit tested
/// without touching CoreLocation or triggering permission prompts.
public protocol LocationProviding: Sendable {
    func currentLocation() async throws -> ResolvedCoordinates
}

/// On-demand CoreLocation provider that NEVER prompts on initialization — it only requests
/// location authorization when `currentLocation()` is explicitly invoked.
///
/// Uses `WorldLocationCatalog.nearestCity` for reverse naming (zero deprecated `CLGeocoder`).
public final class CoreLocationProvider: LocationProviding, Sendable {
    @MainActor
    private final class RequestCoordinator: NSObject, CLLocationManagerDelegate {
        private let manager: CLLocationManager
        private var continuation: CheckedContinuation<ResolvedCoordinates, any Error>?
        private var timeoutTask: Task<Void, Never>?
        private var hasRequestedLocation = false

        override init() {
            self.manager = CLLocationManager()
            super.init()
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyKilometer
        }

        func requestCurrentLocation(timeoutSeconds: TimeInterval = 10) async throws -> ResolvedCoordinates {
            let status = manager.authorizationStatus
            if status == .denied || status == .restricted {
                throw FlitActionError.permissionRequired(
                    "Location access is disabled. Enable Location Services for Flit in System Settings."
                )
            }

            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                self.hasRequestedLocation = false

                self.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    self?.finish(with: .failure(FlitActionError.executionFailed("Timed out determining your current location.")))
                }

                switch status {
                case .notDetermined:
                    manager.requestWhenInUseAuthorization()
                case .authorizedAlways, .authorizedWhenInUse:
                    hasRequestedLocation = true
                    manager.requestLocation()
                case .denied, .restricted:
                    finish(with: .failure(FlitActionError.permissionRequired(
                        "Location access is disabled. Enable Location Services for Flit in System Settings."
                    )))
                @unknown default:
                    hasRequestedLocation = true
                    manager.requestLocation()
                }
            }
        }

        nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
            let status = manager.authorizationStatus
            Task { @MainActor [weak self] in
                self?.handleAuthorizationChange(status)
            }
        }

        nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
            let coordinate = locations.last?.coordinate
            Task { @MainActor [weak self] in
                self?.handleLocationUpdate(coordinate)
            }
        }

        nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
            let isDenied = (error as? CLError)?.code == .denied
            let message = error.localizedDescription
            Task { @MainActor [weak self] in
                self?.handleFailure(isDenied: isDenied, message: message)
            }
        }

        private func handleAuthorizationChange(_ status: CLAuthorizationStatus) {
            guard continuation != nil else { return }
            switch status {
            case .authorizedAlways, .authorizedWhenInUse:
                if !hasRequestedLocation {
                    hasRequestedLocation = true
                    manager.requestLocation()
                }
            case .denied, .restricted:
                finish(with: .failure(FlitActionError.permissionRequired(
                    "Location access is disabled. Enable Location Services for Flit in System Settings."
                )))
            case .notDetermined:
                break
            @unknown default:
                break
            }
        }

        private func handleLocationUpdate(_ coordinate: CLLocationCoordinate2D?) {
            guard let coordinate else {
                finish(with: .failure(FlitActionError.executionFailed("Could not determine your current location.")))
                return
            }

            let lat = coordinate.latitude
            let lon = coordinate.longitude
            if let nearest = WorldLocationCatalog.nearestCity(latitude: lat, longitude: lon, maxKilometers: 80) {
                finish(with: .success(
                    ResolvedCoordinates(
                        latitude: lat,
                        longitude: lon,
                        locationName: nearest.city,
                        country: nearest.country,
                        timeZoneIdentifier: nearest.timeZoneIdentifier
                    )
                ))
            } else {
                finish(with: .success(
                    ResolvedCoordinates(
                        latitude: lat,
                        longitude: lon,
                        locationName: "Current Location",
                        country: "",
                        timeZoneIdentifier: TimeZone.current.identifier
                    )
                ))
            }
        }

        private func handleFailure(isDenied: Bool, message: String) {
            if isDenied {
                finish(with: .failure(FlitActionError.permissionRequired(
                    "Location access is disabled. Enable Location Services for Flit in System Settings."
                )))
                return
            }
            finish(with: .failure(FlitActionError.executionFailed(message)))
        }

        private func finish(with result: Result<ResolvedCoordinates, any Error>) {
            timeoutTask?.cancel()
            timeoutTask = nil
            manager.stopUpdatingLocation()
            guard let pending = continuation else { return }
            continuation = nil
            pending.resume(with: result)
        }
    }

    private let timeoutSeconds: TimeInterval

    public init(timeoutSeconds: TimeInterval = 10) {
        self.timeoutSeconds = timeoutSeconds
    }

    /// Reads current macOS location authorization state without prompting the user.
    public static func locationAuthorizationStatus() -> (isGranted: Bool, statusText: String) {
        let manager = CLLocationManager()
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            return (true, "Granted")
        case .notDetermined:
            return (false, "Ask on use")
        case .denied:
            return (false, "Denied")
        case .restricted:
            return (false, "Restricted")
        @unknown default:
            return (false, "Unknown")
        }
    }

    public func currentLocation() async throws -> ResolvedCoordinates {
        try await MainActor.run {
            RequestCoordinator()
        }.requestCurrentLocation(timeoutSeconds: timeoutSeconds)
    }
}

/// Abstraction over remote weather fetching and geocoding so `WeatherProvider` can be unit tested
/// deterministically without network access.
public protocol WeatherFetching: Sendable {
    func fetchWeather(
        latitude: Double,
        longitude: Double,
        locationName: String,
        country: String,
        timeZoneIdentifier: String?
    ) async throws -> WeatherReport

    func geocode(query: String) async throws -> ResolvedCoordinates
}

/// Open-Meteo Forecast + Geocoding HTTP client (6-second timeout, zero API key required).
public struct OpenMeteoWeatherClient: WeatherFetching, Sendable {
    private let session: URLSession
    private let nowProvider: @Sendable () -> Date

    public init(
        session: URLSession? = nil,
        nowProvider: @escaping @Sendable () -> Date = { .now }
    ) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 6
            configuration.timeoutIntervalForResource = 6
            self.session = URLSession(configuration: configuration)
        }
        self.nowProvider = nowProvider
    }

    public func fetchWeather(
        latitude: Double,
        longitude: Double,
        locationName: String,
        country: String,
        timeZoneIdentifier: String?
    ) async throws -> WeatherReport {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,weather_code,is_day,precipitation_probability"),
            URLQueryItem(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"),
            URLQueryItem(name: "forecast_days", value: "5"),
            URLQueryItem(name: "timezone", value: timeZoneIdentifier ?? "auto")
        ]

        guard let url = components.url else {
            throw FlitActionError.executionFailed("Invalid weather request URL.")
        }

        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw FlitActionError.executionFailed("Weather service returned HTTP \(code).")
        }

        let decoded: ForecastResponse
        do {
            decoded = try JSONDecoder().decode(ForecastResponse.self, from: data)
        } catch {
            throw FlitActionError.executionFailed("Could not parse weather response.")
        }

        let resolvedTZ = timeZoneIdentifier ?? decoded.timezone ?? TimeZone.current.identifier
        let isDay = (decoded.current.isDay ?? 1) != 0
        let currentCode = decoded.current.weatherCode
        let currentMapped = Self.mapWMOCode(currentCode, isDay: isDay)

        let dailyItems = Self.buildDailyForecast(from: decoded.daily, timeZoneIdentifier: resolvedTZ)
        let currentPrecip = decoded.current.precipitationProbability ?? dailyItems.first?.precipProbability ?? 0

        return WeatherReport(
            locationName: locationName,
            country: country,
            latitude: latitude,
            longitude: longitude,
            timeZoneIdentifier: resolvedTZ,
            currentTempC: decoded.current.temperature2m,
            feelsLikeC: decoded.current.apparentTemperature ?? decoded.current.temperature2m,
            humidityPercent: Int((decoded.current.relativeHumidity2m ?? 0).rounded()),
            windSpeedKmh: decoded.current.windSpeed10m ?? 0,
            precipitationProbability: max(0, min(100, currentPrecip)),
            weatherCode: currentCode,
            conditionText: currentMapped.condition,
            sfSymbol: currentMapped.sfSymbol,
            isDay: isDay,
            fetchedAt: nowProvider(),
            daily: dailyItems
        )
    }

    public func geocode(query: String) async throws -> ResolvedCoordinates {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FlitActionError.executionFailed("Enter a city or country name.")
        }

        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [
            URLQueryItem(name: "name", value: trimmed),
            URLQueryItem(name: "count", value: "1"),
            URLQueryItem(name: "language", value: "en"),
            URLQueryItem(name: "format", value: "json")
        ]

        guard let url = components.url else {
            throw FlitActionError.executionFailed("Invalid geocoding request URL.")
        }

        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw FlitActionError.executionFailed("Location lookup returned HTTP \(code).")
        }

        let decoded: GeocodingResponse
        do {
            decoded = try JSONDecoder().decode(GeocodingResponse.self, from: data)
        } catch {
            throw FlitActionError.executionFailed("Could not parse location lookup response.")
        }

        guard let first = decoded.results?.first else {
            throw FlitActionError.executionFailed("No location found for \"\(trimmed)\".")
        }

        return ResolvedCoordinates(
            latitude: first.latitude,
            longitude: first.longitude,
            locationName: first.name,
            country: first.country ?? first.admin1 ?? "",
            timeZoneIdentifier: first.timezone
        )
    }

    /// Maps WMO weather interpretation codes to concise display text and multicolor SF Symbols.
    public static func mapWMOCode(_ code: Int, isDay: Bool) -> (condition: String, sfSymbol: String) {
        switch code {
        case 0:
            return ("Clear sky", isDay ? "sun.max.fill" : "moon.stars.fill")
        case 1:
            return ("Mainly clear", isDay ? "sun.max.fill" : "moon.stars.fill")
        case 2:
            return ("Partly cloudy", isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        case 3:
            return ("Overcast", "cloud.fill")
        case 45, 48:
            return ("Fog", "cloud.fog.fill")
        case 51:
            return ("Light drizzle", "cloud.drizzle.fill")
        case 53:
            return ("Drizzle", "cloud.drizzle.fill")
        case 55:
            return ("Dense drizzle", "cloud.drizzle.fill")
        case 56, 57:
            return ("Freezing drizzle", "cloud.sleet.fill")
        case 61:
            return ("Light rain", "cloud.rain.fill")
        case 63:
            return ("Rain", "cloud.rain.fill")
        case 65:
            return ("Heavy rain", "cloud.heavyrain.fill")
        case 66, 67:
            return ("Freezing rain", "cloud.sleet.fill")
        case 71:
            return ("Light snow", "cloud.snow.fill")
        case 73:
            return ("Snow", "cloud.snow.fill")
        case 75:
            return ("Heavy snow", "cloud.snow.fill")
        case 77:
            return ("Snow grains", "cloud.snow.fill")
        case 80:
            return ("Light showers", isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill")
        case 81:
            return ("Rain showers", isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill")
        case 82:
            return ("Heavy showers", "cloud.heavyrain.fill")
        case 85, 86:
            return ("Snow showers", "cloud.snow.fill")
        case 95:
            return ("Thunderstorm", "cloud.bolt.rain.fill")
        case 96, 99:
            return ("Thunderstorm & hail", "cloud.bolt.rain.fill")
        default:
            return ("Unknown", isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        }
    }

    // MARK: - Private Decoding Helpers

    private struct ForecastResponse: Decodable {
        let timezone: String?
        let current: CurrentBlock
        let daily: DailyBlock?
    }

    private struct CurrentBlock: Decodable {
        let temperature2m: Double
        let apparentTemperature: Double?
        let relativeHumidity2m: Double?
        let windSpeed10m: Double?
        let weatherCode: Int
        let isDay: Int?
        let precipitationProbability: Int?

        enum CodingKeys: String, CodingKey {
            case temperature2m = "temperature_2m"
            case apparentTemperature = "apparent_temperature"
            case relativeHumidity2m = "relative_humidity_2m"
            case windSpeed10m = "wind_speed_10m"
            case weatherCode = "weather_code"
            case isDay = "is_day"
            case precipitationProbability = "precipitation_probability"
        }
    }

    private struct DailyBlock: Decodable {
        let time: [String]
        let weatherCode: [Int]
        let temperature2mMax: [Double]
        let temperature2mMin: [Double]
        let precipitationProbabilityMax: [Int?]?

        enum CodingKeys: String, CodingKey {
            case time
            case weatherCode = "weather_code"
            case temperature2mMax = "temperature_2m_max"
            case temperature2mMin = "temperature_2m_min"
            case precipitationProbabilityMax = "precipitation_probability_max"
        }
    }

    private struct GeocodingResponse: Decodable {
        let results: [GeocodingResult]?
    }

    private struct GeocodingResult: Decodable {
        let name: String
        let country: String?
        let admin1: String?
        let latitude: Double
        let longitude: Double
        let timezone: String?
    }

    private static func buildDailyForecast(
        from daily: DailyBlock?,
        timeZoneIdentifier: String
    ) -> [DailyForecast] {
        guard let daily else { return [] }
        let count = min(
            5,
            min(
                daily.time.count,
                min(daily.weatherCode.count, min(daily.temperature2mMax.count, daily.temperature2mMin.count))
            )
        )
        guard count > 0 else { return [] }

        let tz = TimeZone(identifier: timeZoneIdentifier) ?? .current
        let inputFormatter = DateFormatter()
        inputFormatter.locale = Locale(identifier: "en_US_POSIX")
        inputFormatter.timeZone = tz
        inputFormatter.dateFormat = "yyyy-MM-dd"

        let weekdayFormatter = DateFormatter()
        weekdayFormatter.locale = Locale(identifier: "en_US_POSIX")
        weekdayFormatter.timeZone = tz
        weekdayFormatter.dateFormat = "EEE"

        var items: [DailyForecast] = []
        items.reserveCapacity(count)

        for idx in 0..<count {
            let dateString = daily.time[idx]
            let label: String
            if idx == 0 {
                label = "Today"
            } else if let date = inputFormatter.date(from: dateString) {
                label = weekdayFormatter.string(from: date)
            } else {
                label = dateString
            }

            let code = daily.weatherCode[idx]
            let mapped = mapWMOCode(code, isDay: true)
            let precip = daily.precipitationProbabilityMax?[safe: idx].flatMap { $0 } ?? 0

            items.append(
                DailyForecast(
                    id: dateString,
                    weekdayLabel: label,
                    weatherCode: code,
                    sfSymbol: mapped.sfSymbol,
                    highC: daily.temperature2mMax[idx],
                    lowC: daily.temperature2mMin[idx],
                    precipProbability: max(0, min(100, precip))
                )
            )
        }

        return items
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// Two-stage `Weather` action provider returning current conditions and 5-day forecasts
/// from Open-Meteo (with on-demand CoreLocation support and a 10-minute coordinate/query cache).
public final class WeatherProvider: ActionProvider, Sendable {
    public static let providerID = "WeatherProvider"
    public static let actionID = "weather"
    public static let defaultCacheTTL: TimeInterval = 10 * 60

    private static let currentLocationID = "weather:current"
    private static let currentLocationTitle = "Current Location"
    private static let currentLocationAliases = ["current", "here", "local", "my", "my location", "gps", "nearby"]
    private static let preparedCurrentTitle = PreparedSearchEntry(currentLocationTitle)
    private static let preparedCurrentAliases = currentLocationAliases.map(PreparedSearchEntry.init)

    private struct CacheEntry: Sendable {
        let report: WeatherReport
        let cachedAt: Date
    }

    public let id: String = WeatherProvider.providerID

    private let weatherClient: any WeatherFetching
    private let locationProvider: any LocationProviding
    private let cacheTTL: TimeInterval
    private let nowProvider: @Sendable () -> Date
    private let cache: OSAllocatedUnfairLock<[String: CacheEntry]>

    public init(
        weatherClient: any WeatherFetching = OpenMeteoWeatherClient(),
        locationProvider: any LocationProviding = CoreLocationProvider(),
        cacheTTL: TimeInterval = WeatherProvider.defaultCacheTTL,
        nowProvider: @escaping @Sendable () -> Date = { .now }
    ) {
        self.weatherClient = weatherClient
        self.locationProvider = locationProvider
        self.cacheTTL = max(0, cacheTTL)
        self.nowProvider = nowProvider
        self.cache = OSAllocatedUnfairLock(initialState: [:])
    }

    // MARK: - ActionProvider

    public func actions() -> [FlitAction] {
        [
            FlitAction(
                id: Self.actionID,
                title: "Weather",
                aliases: ["forecast", "temp", "temperature", "rain", "climate"],
                subtitle: "Check current weather and 5-day forecast",
                kind: .weather,
                icon: .sfSymbol(name: "cloud.sun.fill"),
                requiresTarget: true,
                placeholder: "City, country, or current location...",
                providerID: id,
                basePriority: 80
            )
        ]
    }

    public func targetsSync(for action: FlitAction, query: String) -> [TargetItem]? {
        guard action.id == Self.actionID else { return nil }
        return buildTargets(query: query)
    }

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        guard action.id == Self.actionID else { return [] }
        return buildTargets(query: query)
    }

    public func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        guard action.id == Self.actionID else {
            throw FlitActionError.actionNotFound(actionID: action.id)
        }
        guard let target else {
            throw FlitActionError.missingTarget(actionTitle: action.title)
        }

        let report: WeatherReport
        switch target.payload {
        case .currentLocationWeather:
            let coords = try await locationProvider.currentLocation()
            report = try await fetchOrCache(coords: coords, extraQueryKey: nil)

        case .worldLocation(let location):
            let coords = ResolvedCoordinates(
                latitude: location.latitude,
                longitude: location.longitude,
                locationName: location.city,
                country: location.country,
                timeZoneIdentifier: location.timeZoneIdentifier
            )
            report = try await fetchOrCache(coords: coords, extraQueryKey: nil)

        case .customWeatherQuery(let rawQuery):
            let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw FlitActionError.missingTarget(actionTitle: action.title)
            }
            let queryKey = Self.queryCacheKey(trimmed)
            if let cached = cachedReport(for: queryKey) {
                report = cached
            } else {
                let coords = try await weatherClient.geocode(query: trimmed)
                report = try await fetchOrCache(coords: coords, extraQueryKey: queryKey)
            }

        default:
            throw FlitActionError.invalidPayload(expected: "currentLocationWeather, worldLocation, or customWeatherQuery")
        }

        return ExecutionFeedback(
            message: "\(report.locationName): \(report.conditionText)",
            kind: .info,
            didCopyFallback: false,
            shouldDismiss: false,
            weatherReport: report
        )
    }

    // MARK: - Target Building

    private func buildTargets(query: String) -> [TargetItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var items: [TargetItem] = []

        if trimmed.isEmpty {
            items.append(makeCurrentLocationItem(score: 10_000, matchedRanges: []))
            let popular = WorldLocationCatalog.popularLocations
            for (index, location) in popular.enumerated() {
                items.append(
                    makeLocationItem(
                        location,
                        score: Double(popular.count - index),
                        matchedRanges: []
                    )
                )
            }
            return items
        }

        let preparedQuery = FuzzyMatcher.prepareQuery(trimmed)
        let lower = trimmed.lowercased()
        let keywordMatch = lower == "current"
            || lower == "here"
            || lower == "local"
            || lower == "my"
            || lower == "gps"
            || lower.hasPrefix("current ")
            || lower.hasPrefix("my ")

        if keywordMatch {
            let match = FuzzyMatcher.matchBest(
                preparedQuery: preparedQuery,
                title: Self.preparedCurrentTitle,
                aliases: Self.preparedCurrentAliases
            )
            items.append(
                makeCurrentLocationItem(
                    score: 1_500,
                    matchedRanges: match?.matchedTitle == true ? (match?.result.matchedRanges ?? []) : []
                )
            )
        } else if let currentMatch = FuzzyMatcher.matchBest(
            preparedQuery: preparedQuery,
            title: Self.preparedCurrentTitle,
            aliases: Self.preparedCurrentAliases
        ), currentMatch.result.score >= 500 {
            items.append(
                makeCurrentLocationItem(
                    score: currentMatch.result.score,
                    matchedRanges: currentMatch.matchedTitle ? currentMatch.result.matchedRanges : []
                )
            )
        }

        let matches = WorldLocationCatalog.search(query: trimmed, limit: 25)
        var hasExactMatch = false
        for (index, location) in matches.enumerated() {
            let titleMatch = FuzzyMatcher.match(preparedQuery: preparedQuery, in: PreparedSearchEntry(location.city))
            if location.city.caseInsensitiveCompare(trimmed) == .orderedSame
                || location.country.caseInsensitiveCompare(trimmed) == .orderedSame
                || location.aliases.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                hasExactMatch = true
            }
            let score = (titleMatch?.score ?? 400) - Double(index) * 0.5
            items.append(
                makeLocationItem(
                    location,
                    score: score,
                    matchedRanges: titleMatch?.matchedRanges ?? []
                )
            )
        }

        if trimmed.count >= 2 && !hasExactMatch && !keywordMatch {
            items.append(
                TargetItem(
                    id: "weather:search:\(lower)",
                    title: "Search \"\(trimmed)\"",
                    subtitle: "Look up weather online",
                    kindHint: "Search",
                    icon: .sfSymbol(name: "magnifyingglass"),
                    payload: .customWeatherQuery(trimmed),
                    matchScore: 100,
                    matchedRanges: []
                )
            )
        }

        items.sort { lhs, rhs in
            if lhs.matchScore != rhs.matchScore {
                return lhs.matchScore > rhs.matchScore
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        return items
    }

    private func makeCurrentLocationItem(score: Double, matchedRanges: [MatchedRange]) -> TargetItem {
        TargetItem(
            id: Self.currentLocationID,
            title: Self.currentLocationTitle,
            subtitle: "Use your current location",
            kindHint: "Local",
            icon: .sfSymbol(name: "location.fill"),
            payload: .currentLocationWeather,
            matchScore: score,
            matchedRanges: matchedRanges
        )
    }

    private func makeLocationItem(
        _ location: WorldLocation,
        score: Double,
        matchedRanges: [MatchedRange]
    ) -> TargetItem {
        TargetItem(
            id: "weather:\(location.id)",
            title: location.city,
            subtitle: location.country,
            kindHint: location.countryCode,
            icon: .sfSymbol(name: "mappin.and.ellipse"),
            payload: .worldLocation(location),
            matchScore: score,
            matchedRanges: matchedRanges
        )
    }

    // MARK: - 10-Minute Cache

    private func fetchOrCache(coords: ResolvedCoordinates, extraQueryKey: String?) async throws -> WeatherReport {
        let coordKey = Self.coordinateCacheKey(latitude: coords.latitude, longitude: coords.longitude)
        if let cached = cachedReport(for: coordKey) {
            if let extraQueryKey {
                storeReport(cached, forKeys: [extraQueryKey])
            }
            return cached
        }

        let report = try await weatherClient.fetchWeather(
            latitude: coords.latitude,
            longitude: coords.longitude,
            locationName: coords.locationName,
            country: coords.country,
            timeZoneIdentifier: coords.timeZoneIdentifier
        )

        var keys = [coordKey]
        if let extraQueryKey {
            keys.append(extraQueryKey)
        }
        storeReport(report, forKeys: keys)
        return report
    }

    private func cachedReport(for key: String) -> WeatherReport? {
        let now = nowProvider()
        return cache.withLock { storage in
            guard let entry = storage[key] else { return nil }
            if now.timeIntervalSince(entry.cachedAt) < cacheTTL {
                return entry.report
            }
            storage.removeValue(forKey: key)
            return nil
        }
    }

    private func storeReport(_ report: WeatherReport, forKeys keys: [String]) {
        let now = nowProvider()
        let entry = CacheEntry(report: report, cachedAt: now)
        cache.withLock { storage in
            for key in keys {
                storage[key] = entry
            }
        }
    }

    public static func coordinateCacheKey(latitude: Double, longitude: Double) -> String {
        let latBucket = (latitude / 0.05).rounded() * 0.05
        let lonBucket = (longitude / 0.05).rounded() * 0.05
        return String(format: "coord:%.2f,%.2f", latBucket, lonBucket)
    }

    public static func queryCacheKey(_ query: String) -> String {
        "query:\(query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }
}
