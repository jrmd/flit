import Foundation
import Testing
@testable import FlitCore

// MARK: - Test Doubles

private final class MockLocationProvider: LocationProviding, @unchecked Sendable {
    private let result: Result<ResolvedCoordinates, Error>
    private let lock = NSLock()
    private var _calls = 0
    var calls: Int { lock.withLock { _calls } }

    init(_ result: Result<ResolvedCoordinates, Error>) {
        self.result = result
    }

    func currentLocation() async throws -> ResolvedCoordinates {
        lock.withLock { _calls += 1 }
        return try result.get()
    }
}

private final class MockWeatherClient: WeatherFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var _fetchCalls = 0
    private var _geocodeCalls = 0
    var fetchCalls: Int { lock.withLock { _fetchCalls } }
    var geocodeCalls: Int { lock.withLock { _geocodeCalls } }

    func fetchWeather(
        latitude: Double,
        longitude: Double,
        locationName: String,
        country: String,
        timeZoneIdentifier: String?
    ) async throws -> WeatherReport {
        lock.withLock { _fetchCalls += 1 }
        return WeatherReport(
            locationName: locationName,
            country: country,
            latitude: latitude,
            longitude: longitude,
            timeZoneIdentifier: timeZoneIdentifier ?? "UTC",
            currentTempC: 18.0,
            feelsLikeC: 17.0,
            humidityPercent: 62,
            windSpeedKmh: 14.0,
            precipitationProbability: 20,
            weatherCode: 2,
            conditionText: "Partly Cloudy",
            sfSymbol: "cloud.sun.fill",
            isDay: true,
            fetchedAt: Date(timeIntervalSince1970: 1_768_478_400),
            daily: (0..<5).map { i in
                DailyForecast(
                    id: "day-\(i)",
                    weekdayLabel: ["Thu", "Fri", "Sat", "Sun", "Mon"][i],
                    weatherCode: 2,
                    sfSymbol: "cloud.sun.fill",
                    highC: Double(19 + i),
                    lowC: Double(10 + i),
                    precipProbability: i * 10
                )
            }
        )
    }

    func geocode(query: String) async throws -> ResolvedCoordinates {
        lock.withLock { _geocodeCalls += 1 }
        return ResolvedCoordinates(
            latitude: 64.1466,
            longitude: -21.9426,
            locationName: query.capitalized,
            country: "Iceland",
            timeZoneIdentifier: "Atlantic/Reykjavik"
        )
    }
}

private final class MutableDateClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ start: Date) { self.value = start }
    var now: Date { lock.withLock { value } }
    func advance(by seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

@Suite("WorldClockAndWeather")
struct WorldClockAndWeatherTests {
    @Test("WorldLocationCatalog has 120+ locations, nearestCity resolves hubs, and search stays <0.5ms")
    func catalogCoverageNearestAndLatency() {
        #expect(WorldLocationCatalog.allLocations.count >= 120)
        #expect(!WorldLocationCatalog.popularLocations.isEmpty)

        // London coordinates -> London.
        let nearLondon = WorldLocationCatalog.nearestCity(latitude: 51.5074, longitude: -0.1278)
        #expect(nearLondon?.city == "London")

        // Middle of Pacific -> nil within 80km.
        let ocean = WorldLocationCatalog.nearestCity(latitude: 0.0, longitude: -150.0, maxKilometers: 80)
        #expect(ocean == nil)

        // Alias search (UK / NYC / Tokyo).
        #expect(WorldLocationCatalog.search(query: "nyc").first?.city == "New York")
        #expect(WorldLocationCatalog.search(query: "tokyo").first?.city == "Tokyo")
        #expect(WorldLocationCatalog.search(query: "uk").contains(where: { $0.city == "London" }))

        let queries = ["lon", "tok", "nyc", "sf", "par", "syd", "berlin", "india"]
        let clock = ContinuousClock()
        let start = clock.now
        var hits = 0
        for _ in 0..<10 {
            for q in queries {
                hits += WorldLocationCatalog.search(query: q, limit: 25).count
            }
        }
        let elapsed = start.duration(to: clock.now)
        let totalMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        let avgMs = totalMs / Double(10 * queries.count)
        #expect(hits > 0)
        #if DEBUG
        let thresholdMs = 5.0
        #else
        let thresholdMs = 0.5
        #endif
        #expect(avgMs < thresholdMs, "WorldLocationCatalog.search avg took \(avgMs)ms (limit: \(thresholdMs)ms)")
    }

    @Test("Time two-stage action provides live time + offset targetsSync and copies formatted time on execute")
    func worldTimeTwoStageAction() async throws {
        actor Box {
            var copied: [String] = []
            func add(_ s: String) { copied.append(s) }
            func all() -> [String] { copied }
        }
        let box = Box()
        let fixedNow = Date(timeIntervalSince1970: 1_768_478_400) // 2026-01-15T12:00:00Z
        let provider = TimeZoneConverterProvider(
            localTimeZoneProvider: { TimeZone(secondsFromGMT: 0)! },
            nowProvider: { fixedNow },
            copyHandler: { await box.add($0) }
        )

        let timeAction = provider.actions().first(where: { $0.id == TimeZoneConverterProvider.worldTimeActionID })
        #expect(timeAction != nil)
        #expect(timeAction?.requiresTarget == true)

        let targets = provider.targetsSync(for: timeAction!, query: "tokyo")
        #expect(targets?.first?.title.contains("Tokyo") == true)
        #expect(targets?.first?.kindHint?.contains("+9h") == true)

        let feedback = try await provider.execute(action: timeAction!, target: targets?.first)
        #expect(feedback.kind == .success)
        #expect(feedback.shouldDismiss == true)
        let copied = await box.all()
        #expect(copied.count == 1)
        #expect(copied[0].hasPrefix("Tokyo: "))
    }

    @Test("Weather action returns Current Location #0, caches 10 min, supports geocoding fallback, and handles permission denial")
    func weatherProviderLifecycle() async throws {
        let baseDate = Date(timeIntervalSince1970: 1_768_478_400)
        let clock = MutableDateClock(baseDate)
        let client = MockWeatherClient()
        let location = MockLocationProvider(.success(ResolvedCoordinates(
            latitude: 51.5074,
            longitude: -0.1278,
            locationName: "London",
            country: "United Kingdom",
            timeZoneIdentifier: "Europe/London"
        )))
        let provider = WeatherProvider(
            weatherClient: client,
            locationProvider: location,
            cacheTTL: 600,
            nowProvider: { clock.now }
        )

        let action = provider.actions()[0]
        #expect(action.id == WeatherProvider.actionID)
        #expect(action.kind == .weather)

        // Empty query puts Current Location at index 0.
        let emptyTargets = provider.targetsSync(for: action, query: "")
        #expect(emptyTargets?.first?.payload == .currentLocationWeather)

        // First fetch hits location + weather client.
        let fb1 = try await provider.execute(action: action, target: emptyTargets?.first)
        #expect(fb1.shouldDismiss == false)
        #expect(fb1.weatherReport?.locationName == "London")
        #expect(fb1.weatherReport?.daily.count == 5)
        #expect(client.fetchCalls == 1)

        // Second fetch within 10 min hits cache.
        clock.advance(by: 300)
        let fb2 = try await provider.execute(action: action, target: emptyTargets?.first)
        #expect(fb2.weatherReport?.locationName == "London")
        #expect(client.fetchCalls == 1)

        // After TTL expires, refreshes from weather client.
        clock.advance(by: 400)
        _ = try await provider.execute(action: action, target: emptyTargets?.first)
        #expect(client.fetchCalls == 2)

        // Unlisted query includes customWeatherQuery fallback and invokes geocoder.
        let customTargets = provider.targetsSync(for: action, query: "Akureyri")
        let customItem = customTargets?.first(where: {
            if case .customWeatherQuery = $0.payload { return true }
            return false
        })
        #expect(customItem != nil)
        let customFB = try await provider.execute(action: action, target: customItem)
        #expect(customFB.weatherReport?.country == "Iceland")
        #expect(client.geocodeCalls == 1)

        // Denied permission throws FlitActionError.permissionRequired.
        let denied = WeatherProvider(
            weatherClient: client,
            locationProvider: MockLocationProvider(.failure(FlitActionError.permissionRequired("Location Services"))),
            nowProvider: { clock.now }
        )
        var caughtPermission = false
        do {
            _ = try await denied.execute(action: action, target: emptyTargets?.first)
        } catch FlitActionError.permissionRequired {
            caughtPermission = true
        }
        #expect(caughtPermission == true)
    }

    @Test("LauncherViewModel displays weather card, toggles °C/°F, steps back on Esc, and copies summary on Return")
    @MainActor
    func launcherViewModelWeatherFlow() async {
        actor Box {
            var copied: [String] = []
            func add(_ s: String) { copied.append(s) }
            func all() -> [String] { copied }
        }
        let box = Box()
        let client = MockWeatherClient()
        let location = MockLocationProvider(.success(ResolvedCoordinates(
            latitude: 51.5074,
            longitude: -0.1278,
            locationName: "London",
            country: "United Kingdom",
            timeZoneIdentifier: "Europe/London"
        )))
        let weather = WeatherProvider(weatherClient: client, locationProvider: location)
        let registry = ActionRegistry(providers: [weather])

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-weather-vm-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let frecency = FrecencyStore(fileURL: tempDir.appendingPathComponent("frecency.json"), autoSave: false)

        var dismissed = 0
        let vm = LauncherViewModel(registry: registry, frecency: frecency)
        vm.temperatureUnit = .celsius
        vm.weatherCopyHandler = { await box.add($0) }
        vm.onDismiss = { dismissed += 1 }

        let action = weather.actions()[0]
        vm.lockAction(action)
        let currentLocTarget = vm.targetMatches.first!
        _ = await vm.executeAction(action, target: currentLocTarget)

        #expect(vm.activeWeatherReport?.locationName == "London")
        #expect(vm.state == .readyToRun)
        #expect(dismissed == 0)

        // ⌘U toggles unit.
        vm.toggleTemperatureUnit()
        #expect(vm.temperatureUnit == .fahrenheit)
        vm.toggleTemperatureUnit()
        #expect(vm.temperatureUnit == .celsius)

        // Esc clears weather card and steps back to targetFilter without unlocking Weather action.
        vm.handleEscape()
        #expect(vm.activeWeatherReport == nil)
        #expect(vm.state == .targetFilter)
        #expect(vm.selectedAction?.id == WeatherProvider.actionID)

        // Re-fetch and Return copies summary + clears + dismisses.
        _ = await vm.executeAction(action, target: currentLocTarget)
        #expect(vm.activeWeatherReport != nil)
        let copyFB = await vm.handleReturn()
        #expect(copyFB?.kind == .success)
        #expect(vm.activeWeatherReport == nil)
        #expect(dismissed == 1)
        let copied = await box.all()
        #expect(copied.count == 1)
        #expect(copied[0].contains("London"))
    }

    @Test("Bundled Flit.app Info.plist contains Location usage descriptions")
    func infoPlistLocationKeys() throws {
        let plistURL = URL(fileURLWithPath: "/Users/jerome/Work/flit/build/Flit.app/Contents/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect((plist?["NSLocationUsageDescription"] as? String)?.isEmpty == false)
        #expect((plist?["NSLocationWhenInUseUsageDescription"] as? String)?.isEmpty == false)
    }
}
