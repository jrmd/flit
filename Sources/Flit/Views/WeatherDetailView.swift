import FlitCore
import SwiftUI

/// Flush 500×256 Liquid Glass weather detail card showing current conditions,
/// key metrics, and a 5-day forecast strip.
public struct WeatherDetailView: View {
    public static let popoverWidth: CGFloat = 500
    public static let popoverHeight: CGFloat = 256

    @Environment(\.colorScheme) private var colorScheme

    public let report: WeatherReport
    public let temperatureUnit: TemperatureUnit
    public let onToggleUnit: () -> Void
    public let onCopySummary: () -> Void
    public let onBack: (() -> Void)?

    public init(
        report: WeatherReport,
        temperatureUnit: TemperatureUnit,
        onToggleUnit: @escaping () -> Void,
        onCopySummary: @escaping () -> Void,
        onBack: (() -> Void)? = nil
    ) {
        self.report = report
        self.temperatureUnit = temperatureUnit
        self.onToggleUnit = onToggleUnit
        self.onCopySummary = onCopySummary
        self.onBack = onBack
    }

    private var todayForecast: DailyForecast? {
        report.daily.first
    }

    private var localTimeString: String? {
        guard let tz = TimeZone(identifier: report.timeZoneIdentifier) else {
            return nil
        }
        return WeatherViewFormatters.localTime(date: report.fetchedAt, in: tz)
    }

    private var windString: String {
        if temperatureUnit.resolvedUsesFahrenheit {
            let mph = Int((report.windSpeedKmh * 0.621371).rounded())
            return "\(mph) mph"
        }
        let kmh = Int(report.windSpeedKmh.rounded())
        return "\(kmh) km/h"
    }

    private var displayForecasts: [DailyForecast] {
        Array(report.daily.prefix(5))
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                BayerDitherView(style: .pillFocus, opacity: 0.45)
                    .frame(height: 92)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0.0),
                                .init(color: .black.opacity(0.6), location: 0.65),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }

                VStack(spacing: 0) {
                    heroRow(palette: palette)
                        .frame(height: 86)

                    metricsRow(palette: palette)
                        .frame(height: 32)
                }
            }

            Rectangle()
                .fill(palette.dropdownBorder)
                .frame(height: 1)

            forecastStrip(palette: palette)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(palette.dropdownBorder)
                .frame(height: 1)

            footerBar(palette: palette)
                .frame(height: 38)
        }
        .frame(width: Self.popoverWidth, height: Self.popoverHeight)
        .background {
            ZStack {
                LiquidGlassSurface(cornerRadius: FlitMetrics.dropdownRadius)
                RoundedRectangle(cornerRadius: FlitMetrics.dropdownRadius, style: .continuous)
                    .fill(palette.dropdownBg)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: FlitMetrics.dropdownRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: FlitMetrics.dropdownRadius, style: .continuous)
                .strokeBorder(palette.dropdownBorder, lineWidth: 1)
        }
        .overlay {
            SpecularTopHighlight(cornerRadius: FlitMetrics.dropdownRadius, color: palette.capsuleSpecular)
        }
        .shadow(
            color: palette.capsuleShadow,
            radius: 12,
            x: 0,
            y: 6
        )
    }

    // MARK: - Hero Row

    private func heroRow(palette: FlitPalette) -> some View {
        let unitLetter = temperatureUnit.resolvedUsesFahrenheit ? "F" : "C"
        let numericTemp = Int(temperatureUnit.convertedValue(fromCelsius: report.currentTempC).rounded())

        return HStack(alignment: .center, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                WeatherIconView(
                    weatherCode: report.weatherCode,
                    isDay: report.isDay,
                    fallbackSFSymbol: report.sfSymbol,
                    size: 54
                )

                HStack(alignment: .top, spacing: 1) {
                    Text("\(numericTemp)°")
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkPrimary)
                    Text(unitLetter)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.inkMuted)
                        .padding(.top, 8)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(report.locationName)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if !report.country.isEmpty,
                       report.country.caseInsensitiveCompare(report.locationName) != .orderedSame {
                        Text(report.country)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(palette.inkMuted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 6)

                    if let localTimeString {
                        Text(localTimeString)
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                    }
                }

                Text(report.conditionText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Text("Feels like \(temperatureUnit.format(celsius: report.feelsLikeC))")
                        .font(.system(size: 11.5, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkMuted)

                    if let today = todayForecast {
                        Text("·")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.inkMuted)

                        HStack(spacing: 6) {
                            Text("H:\(temperatureUnit.format(celsius: today.highC, includeUnit: false))")
                                .foregroundStyle(palette.inkSecondary)
                            Text("L:\(temperatureUnit.format(celsius: today.lowC, includeUnit: false))")
                                .foregroundStyle(palette.inkMuted)
                        }
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    // MARK: - Metrics Row

    private func metricsRow(palette: FlitPalette) -> some View {
        HStack(spacing: 10) {
            metricItem(
                icon: "humidity.fill",
                label: "Humidity",
                value: "\(report.humidityPercent)%",
                palette: palette
            )

            Rectangle()
                .fill(palette.dropdownBorder)
                .frame(width: 1, height: 12)

            metricItem(
                icon: "wind",
                label: "Wind",
                value: windString,
                palette: palette
            )

            Rectangle()
                .fill(palette.dropdownBorder)
                .frame(width: 1, height: 12)

            metricItem(
                icon: "umbrella.fill",
                label: "Rain",
                value: "\(report.precipitationProbability)%",
                palette: palette
            )

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    private func metricItem(
        icon: String,
        label: String,
        value: String,
        palette: FlitPalette
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.inkMuted)
            Text(label)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(palette.inkMuted)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.inkSecondary)
        }
    }

    // MARK: - 5-Day Forecast Strip

    private func forecastStrip(palette: FlitPalette) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(displayForecasts.enumerated()), id: \.element.id) { index, day in
                forecastColumn(day: day, isToday: index == 0, palette: palette)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func forecastColumn(
        day: DailyForecast,
        isToday: Bool,
        palette: FlitPalette
    ) -> some View {
        VStack(spacing: 6) {
            Text(day.weekdayLabel)
                .font(.system(size: 11, weight: isToday ? .semibold : .medium))
                .foregroundStyle(isToday ? palette.inkPrimary : palette.inkSecondary)
                .lineLimit(1)

            WeatherIconView(
                weatherCode: day.weatherCode,
                isDay: true,
                fallbackSFSymbol: day.sfSymbol,
                size: 28
            )

            HStack(spacing: 5) {
                Text(temperatureUnit.format(celsius: day.highC, includeUnit: false))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(palette.inkPrimary)

                Text(temperatureUnit.format(celsius: day.lowC, includeUnit: false))
                    .font(.system(size: 11.5, weight: .regular, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(palette.inkMuted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if isToday {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.badgeBg.opacity(0.65))
            }
        }
        .overlay {
            if isToday {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.badgeBorder.opacity(0.75), lineWidth: 1)
            }
        }
    }

    // MARK: - Footer

    private func footerBar(palette: FlitPalette) -> some View {
        HStack(spacing: 8) {
            Button(action: onCopySummary) {
                keyHint(keycap: "↵", label: "Copy", palette: palette)
            }
            .buttonStyle(.plain)
            .help("Copy weather summary")

            Text("·")
                .font(.system(size: 11))
                .foregroundStyle(palette.inkMuted)

            if let onBack {
                Button(action: onBack) {
                    keyHint(keycap: "Esc", label: "Back", palette: palette)
                }
                .buttonStyle(.plain)
                .help("Back to city search (Esc)")
            } else {
                keyHint(keycap: "Esc", label: "Back", palette: palette)
            }

            Spacer(minLength: 8)

            TemperatureUnitTogglePill(
                unit: temperatureUnit,
                palette: palette,
                action: onToggleUnit
            )
        }
        .padding(.horizontal, 14)
    }

    private func keyHint(keycap: String, label: String, palette: FlitPalette) -> some View {
        HStack(spacing: 4) {
            Text(keycap)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.inkSecondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(palette.badgeBg)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(palette.badgeBorder, lineWidth: 1)
                }

            Text(label)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(palette.inkMuted)
        }
    }
}

private struct TemperatureUnitTogglePill: View {
    let unit: TemperatureUnit
    let palette: FlitPalette
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let usesF = unit.resolvedUsesFahrenheit

        Button(action: action) {
            HStack(spacing: 5) {
                HStack(spacing: 2) {
                    Text("°C")
                        .font(.system(size: 10.5, weight: usesF ? .regular : .semibold, design: .rounded))
                        .foregroundStyle(usesF ? palette.inkMuted : palette.inkPrimary)
                    Text("/")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.inkMuted.opacity(0.65))
                    Text("°F")
                        .font(.system(size: 10.5, weight: usesF ? .semibold : .regular, design: .rounded))
                        .foregroundStyle(usesF ? palette.inkPrimary : palette.inkMuted)
                }

                Text("⌘U")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(isHovered ? palette.inkSecondary : palette.inkMuted)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(palette.badgeBg)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(palette.badgeBorder, lineWidth: 1)
                    }
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .padding(.vertical, 3)
            .background {
                Capsule(style: .continuous)
                    .fill(palette.dropdownBg.opacity(isHovered ? 0.96 : 0.72))
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        isHovered ? palette.pillFocusBorder.opacity(0.65) : palette.dropdownBorder,
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help("Toggle Celsius / Fahrenheit (⌘U)")
        .accessibilityLabel("Temperature unit: \(usesF ? "Fahrenheit" : "Celsius"). Press Command U to toggle.")
    }
}

@MainActor
private enum WeatherViewFormatters {
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm a"
        return formatter
    }()

    static func localTime(date: Date, in timeZone: TimeZone) -> String {
        timeFormatter.timeZone = timeZone
        return timeFormatter.string(from: date)
    }
}
