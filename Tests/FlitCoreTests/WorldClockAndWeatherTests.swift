import AppKit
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

    @Test("Weather state survives pauseForHide/resumeOnShow, unwinds via 3 Escapes, and clears on resetForDismiss")
    @MainActor
    func weatherStatePreservationAndEscapeUnwind() async {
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
            .appendingPathComponent("flit-weather-preserve-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let frecency = FrecencyStore(fileURL: tempDir.appendingPathComponent("frecency.json"), autoSave: false)

        var dismissed = 0
        let vm = LauncherViewModel(registry: registry, frecency: frecency)
        vm.onDismiss = { dismissed += 1 }

        let action = weather.actions()[0]
        vm.lockAction(action)
        let currentLocTarget = vm.targetMatches.first!
        _ = await vm.executeAction(action, target: currentLocTarget)

        #expect(vm.activeWeatherReport?.locationName == "London")
        #expect(vm.selectedAction?.id == WeatherProvider.actionID)
        #expect(vm.selectedTarget?.id == currentLocTarget.id)
        #expect(vm.state == .readyToRun)

        let focusBeforeHide = vm.focusRequestID
        vm.pauseForHide()
        vm.resumeOnShow(previousApp: nil)

        #expect(vm.activeWeatherReport?.locationName == "London")
        #expect(vm.selectedAction?.id == WeatherProvider.actionID)
        #expect(vm.selectedTarget?.id == currentLocTarget.id)
        #expect(vm.state == .readyToRun)
        #expect(vm.focusRequestID > focusBeforeHide)
        #expect(dismissed == 0)

        // Three consecutive Escapes unwind: Weather card -> targetFilter -> idleAction -> onDismiss.
        vm.handleEscape()
        #expect(vm.activeWeatherReport == nil)
        #expect(vm.state == .targetFilter)
        #expect(vm.selectedAction?.id == WeatherProvider.actionID)
        #expect(dismissed == 0)

        vm.handleEscape()
        #expect(vm.state == .idleAction)
        #expect(vm.selectedAction == nil)
        #expect(dismissed == 0)

        vm.handleEscape()
        #expect(dismissed == 1)

        // resetForDismiss clears everything back to idleAction with empty queries.
        vm.lockAction(action)
        vm.targetQuery = "Tokyo"
        vm.resetForDismiss()
        #expect(vm.state == .idleAction)
        #expect(vm.actionQuery.isEmpty)
        #expect(vm.targetQuery.isEmpty)
        #expect(vm.selectedAction == nil)
        #expect(vm.selectedTarget == nil)
        #expect(vm.activeWeatherReport == nil)
    }

    @Test("Weather report never populates lastFeedback and backing out or editing clears stale feedback")
    @MainActor
    func weatherFeedbackNeverSticksOnBackOut() async {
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
            .appendingPathComponent("flit-weather-feedback-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let frecency = FrecencyStore(fileURL: tempDir.appendingPathComponent("frecency.json"), autoSave: false)

        let vm = LauncherViewModel(registry: registry, frecency: frecency)
        let action = weather.actions()[0]
        vm.lockAction(action)
        let currentLocTarget = vm.targetMatches.first!

        // 1. Backing out via handleEscape()
        _ = await vm.executeAction(action, target: currentLocTarget)
        #expect(vm.activeWeatherReport != nil)
        #expect(vm.lastFeedback == nil)
        vm.handleEscape()
        #expect(vm.activeWeatherReport == nil)
        #expect(vm.lastFeedback == nil)
        #expect(vm.state == .targetFilter)

        // 2. Backing out via handleBackspaceOnEmptyTarget()
        _ = await vm.executeAction(action, target: currentLocTarget)
        #expect(vm.activeWeatherReport != nil)
        #expect(vm.lastFeedback == nil)
        vm.handleBackspaceOnEmptyTarget()
        #expect(vm.activeWeatherReport == nil)
        #expect(vm.lastFeedback == nil)
        #expect(vm.state == .targetFilter)

        // 3. Backing out via moveSelectionDown()
        _ = await vm.executeAction(action, target: currentLocTarget)
        #expect(vm.activeWeatherReport != nil)
        #expect(vm.lastFeedback == nil)
        vm.moveSelectionDown()
        #expect(vm.activeWeatherReport == nil)
        #expect(vm.lastFeedback == nil)
        #expect(vm.state == .targetFilter)

        // 4. Backing out via unlockTargetToAction()
        _ = await vm.executeAction(action, target: currentLocTarget)
        #expect(vm.activeWeatherReport != nil)
        #expect(vm.lastFeedback == nil)
        vm.unlockTargetToAction()
        #expect(vm.activeWeatherReport == nil)
        #expect(vm.lastFeedback == nil)
        #expect(vm.state == .idleAction)

        // 5. Error feedback clears on handleEscape() and on typing in targetQuery
        let denied = WeatherProvider(
            weatherClient: client,
            locationProvider: MockLocationProvider(.failure(FlitActionError.permissionRequired("Location Services")))
        )
        let deniedRegistry = ActionRegistry(providers: [denied])
        let deniedVM = LauncherViewModel(registry: deniedRegistry, frecency: frecency)
        let deniedAction = denied.actions()[0]
        deniedVM.lockAction(deniedAction)
        let deniedTarget = deniedVM.targetMatches.first!

        _ = await deniedVM.executeAction(deniedAction, target: deniedTarget)
        #expect(deniedVM.lastFeedback?.kind == .error)
        deniedVM.handleEscape()
        #expect(deniedVM.lastFeedback == nil)

        deniedVM.lockAction(deniedAction)
        _ = await deniedVM.executeAction(deniedAction, target: deniedTarget)
        #expect(deniedVM.lastFeedback?.kind == .error)
        deniedVM.targetQuery = "Tokyo"
        #expect(deniedVM.lastFeedback == nil)
    }

    @Test("Bundled Flit.app Info.plist contains Location usage descriptions")
    func infoPlistLocationKeys() throws {
        let plistURL = URL(fileURLWithPath: "/Users/jerome/Work/flit/build/Flit.app/Contents/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect((plist?["NSLocationUsageDescription"] as? String)?.isEmpty == false)
        #expect((plist?["NSLocationWhenInUseUsageDescription"] as? String)?.isEmpty == false)
    }

    @Test("All 14 pixel-dithered weather icons exist, are 128x128 transparent PNGs, and cover all WMO codes")
    func weatherIconAssetsAndWMOMapping() throws {
        let expectedFiles = [
            "weather-clear-day.png",
            "weather-clear-night.png",
            "weather-partly-cloudy-day.png",
            "weather-partly-cloudy-night.png",
            "weather-cloudy.png",
            "weather-fog.png",
            "weather-drizzle.png",
            "weather-rain.png",
            "weather-heavy-rain.png",
            "weather-showers-day.png",
            "weather-showers-night.png",
            "weather-sleet.png",
            "weather-snow.png",
            "weather-thunderstorm.png",
        ]

        let sourceDir = URL(fileURLWithPath: "/Users/jerome/Work/flit/Sources/Flit/Resources", isDirectory: true)
        let bundleDir = URL(fileURLWithPath: "/Users/jerome/Work/flit/build/Flit.app/Contents/Resources", isDirectory: true)

        for name in expectedFiles {
            let sourceURL = sourceDir.appendingPathComponent(name)
            let bundleURL = bundleDir.appendingPathComponent(name)
            #expect(FileManager.default.fileExists(atPath: sourceURL.path), "Missing source icon: \(name)")
            #expect(FileManager.default.fileExists(atPath: bundleURL.path), "Missing bundled icon: \(name)")

            let data = try Data(contentsOf: bundleURL)
            // Verify PNG magic signature.
            #expect(Array(data.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], "Not a valid PNG: \(name)")

            guard let rep = NSBitmapImageRep(data: data) else {
                Issue.record("Failed to decode NSBitmapImageRep for \(name)")
                continue
            }
            #expect(rep.pixelsWide == 128, "Expected width 128 for \(name), got \(rep.pixelsWide)")
            #expect(rep.pixelsHigh == 128, "Expected height 128 for \(name), got \(rep.pixelsHigh)")

            // Confirm image contains transparent pixels (alpha == 0) and non-transparent pixels.
            var hasTransparent = false
            var hasOpaque = false
            for y in stride(from: 0, to: 128, by: 4) {
                for x in stride(from: 0, to: 128, by: 4) {
                    let alpha = rep.colorAt(x: x, y: y)?.alphaComponent ?? 1.0
                    if alpha == 0 { hasTransparent = true }
                    if alpha > 0.5 { hasOpaque = true }
                    if hasTransparent && hasOpaque { break }
                }
                if hasTransparent && hasOpaque { break }
            }
            #expect(hasTransparent, "Expected transparent background pixels in \(name)")
            #expect(hasOpaque, "Expected opaque artwork pixels in \(name)")
        }

        let wmoCodes = [0, 1, 2, 3, 45, 48, 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 71, 73, 75, 77, 80, 81, 82, 85, 86, 95, 96, 99]
        for code in wmoCodes {
            for isDay in [true, false] {
                let mapped = OpenMeteoWeatherClient.mapWMOCode(code, isDay: isDay)
                #expect(!mapped.condition.isEmpty, "Empty condition for WMO \(code) isDay=\(isDay)")
                #expect(!mapped.sfSymbol.isEmpty, "Empty sfSymbol for WMO \(code) isDay=\(isDay)")
            }
        }
    }
}
