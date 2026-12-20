import AppKit
import SwiftUI

/// Loads and caches Flit's bespoke Nano Banana pixel-dithered weather icons (`128×128` RGBA PNGs)
/// safely across `.app` bundles and SwiftPM layouts without Swift 6 concurrency warnings.
@MainActor
public enum WeatherIconAssets {
    public static let allAssetNames: [String] = [
        "weather-clear-day",
        "weather-clear-night",
        "weather-partly-cloudy-day",
        "weather-partly-cloudy-night",
        "weather-cloudy",
        "weather-fog",
        "weather-drizzle",
        "weather-rain",
        "weather-heavy-rain",
        "weather-showers-day",
        "weather-showers-night",
        "weather-sleet",
        "weather-snow",
        "weather-thunderstorm"
    ]

    private static var cache: [String: NSImage] = [:]
    private static var missingNames: Set<String> = []

    /// Maps an Open-Meteo WMO weather code (1:1 with `OpenMeteoWeatherClient.mapWMOCode`)
    /// to its corresponding `weather-*` PNG base name.
    public static func assetName(
        forWeatherCode code: Int,
        isDay: Bool,
        fallbackSFSymbol: String? = nil
    ) -> String {
        switch code {
        case 0, 1:
            return isDay ? "weather-clear-day" : "weather-clear-night"
        case 2:
            return isDay ? "weather-partly-cloudy-day" : "weather-partly-cloudy-night"
        case 3:
            return "weather-cloudy"
        case 45, 48:
            return "weather-fog"
        case 51, 53, 55:
            return "weather-drizzle"
        case 56, 57, 66, 67:
            return "weather-sleet"
        case 61, 63:
            return "weather-rain"
        case 65, 82:
            return "weather-heavy-rain"
        case 71, 73, 75, 77, 85, 86:
            return "weather-snow"
        case 80, 81:
            return isDay ? "weather-showers-day" : "weather-showers-night"
        case 95, 96, 99:
            return "weather-thunderstorm"
        default:
            if let fallbackSFSymbol, let mapped = assetName(forSFSymbol: fallbackSFSymbol) {
                return mapped
            }
            return isDay ? "weather-partly-cloudy-day" : "weather-partly-cloudy-night"
        }
    }

    /// Fallback mapping from SF Symbol name to `weather-*` PNG base name.
    public static func assetName(forSFSymbol sfSymbol: String) -> String? {
        switch sfSymbol {
        case "sun.max.fill", "sun.max":
            return "weather-clear-day"
        case "moon.stars.fill", "moon.fill":
            return "weather-clear-night"
        case "cloud.sun.fill":
            return "weather-partly-cloudy-day"
        case "cloud.moon.fill":
            return "weather-partly-cloudy-night"
        case "cloud.fill":
            return "weather-cloudy"
        case "cloud.fog.fill":
            return "weather-fog"
        case "cloud.drizzle.fill":
            return "weather-drizzle"
        case "cloud.rain.fill":
            return "weather-rain"
        case "cloud.heavyrain.fill":
            return "weather-heavy-rain"
        case "cloud.sun.rain.fill":
            return "weather-showers-day"
        case "cloud.moon.rain.fill":
            return "weather-showers-night"
        case "cloud.sleet.fill":
            return "weather-sleet"
        case "cloud.snow.fill":
            return "weather-snow"
        case "cloud.bolt.rain.fill", "cloud.bolt.fill":
            return "weather-thunderstorm"
        default:
            return nil
        }
    }

    public static func image(
        forWeatherCode code: Int,
        isDay: Bool,
        fallbackSFSymbol: String? = nil
    ) -> NSImage? {
        let name = assetName(forWeatherCode: code, isDay: isDay, fallbackSFSymbol: fallbackSFSymbol)
        return image(named: name)
    }

    public static func image(named name: String) -> NSImage? {
        if let cached = cache[name] {
            return cached
        }
        if missingNames.contains(name) {
            return nil
        }

        if let loaded = loadPNG(named: name) {
            cache[name] = loaded
            return loaded
        }

        missingNames.insert(name)
        return nil
    }

    private static func loadPNG(named name: String) -> NSImage? {
        // 1. Direct lookup inside main app Resources/
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }

        // 2. SwiftPM resource bundle beside executable or inside Contents/Resources/
        let candidateBundleURLs: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent("Flit_Flit.bundle"),
            Bundle.main.bundleURL.appendingPathComponent("Flit_Flit.bundle")
        ]

        for bundleURL in candidateBundleURLs.compactMap({ $0 }) {
            guard let bundle = Bundle(url: bundleURL) else { continue }
            if let url = bundle.url(forResource: name, withExtension: "png", subdirectory: "Resources")
                ?? bundle.url(forResource: name, withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                return image
            }
        }

        return nil
    }
}

/// Renders Flit's pixel-dithered weather icon with crisp nearest-neighbor interpolation at hero
/// sizes (`>= 40pt`) and medium interpolation at compact forecast sizes to preserve fine pixels.
public struct WeatherIconView: View {
    public let weatherCode: Int
    public let isDay: Bool
    public let fallbackSFSymbol: String
    public let size: CGFloat

    public init(
        weatherCode: Int,
        isDay: Bool,
        fallbackSFSymbol: String,
        size: CGFloat
    ) {
        self.weatherCode = weatherCode
        self.isDay = isDay
        self.fallbackSFSymbol = fallbackSFSymbol
        self.size = size
    }

    public var body: some View {
        Group {
            if let image = WeatherIconAssets.image(
                forWeatherCode: weatherCode,
                isDay: isDay,
                fallbackSFSymbol: fallbackSFSymbol
            ) {
                Image(nsImage: image)
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(size >= 40 ? .none : .medium)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: fallbackSFSymbol)
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: max(14, size * 0.72), weight: .regular))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
