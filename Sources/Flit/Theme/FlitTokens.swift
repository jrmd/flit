import SwiftUI

/// Exact geometry and spacing metrics from the Flit Elyx specification (`tokens/metrics.elyx`).
public enum FlitMetrics {
    public static let capsuleHeight: CGFloat = 64
    public static let capsuleRadius: CGFloat = 32
    public static let capsulePadding: CGFloat = 8
    public static let capsuleItemGap: CGFloat = 8

    public static let actionCapsuleWidth: CGFloat = 340
    public static let actionPillWidth: CGFloat = 324
    public static let dualCapsuleWidth: CGFloat = 500
    public static let targetPillWidth: CGFloat = 356

    public static let pillHeight: CGFloat = 48
    public static let pillRadius: CGFloat = 24
    public static let pillActivePaddingLeading: CGFloat = 16
    public static let pillActivePaddingTrailing: CGFloat = 10
    public static let pillLockedPaddingHorizontal: CGFloat = 16

    public static let capsuleToDropdownGap: CGFloat = 8
    public static let actionDropdownWidth: CGFloat = 316
    public static let targetDropdownWidth: CGFloat = 440
    public static let dropdownRadius: CGFloat = 16
    public static let dropdownPadding: CGFloat = 6
    public static let dropdownRowGap: CGFloat = 2

    public static let rowHeight: CGFloat = 38
    public static let rowRadius: CGFloat = 10
    public static let rowPaddingHorizontal: CGFloat = 12
    public static let rowLeadingGap: CGFloat = 10

    public static let iconSmall: CGFloat = 13
    public static let iconMedium: CGFloat = 16

    public static let tabBadgeWidth: CGFloat = 34
    public static let tabBadgeHeight: CGFloat = 24
    public static let tabBadgeRadius: CGFloat = 12

    public static let returnBadgeSize: CGFloat = 28
    public static let returnBadgeRadius: CGFloat = 14

    public static let maxCompactRows: Int = 4

    /// Shadow margin added around the NSPanel window so deep capsule shadows are never clipped.
    public static let panelShadowMarginHorizontal: CGFloat = 64
    public static let panelShadowMarginTop: CGFloat = 40
    public static let panelShadowMarginBottom: CGFloat = 84

    public static let panelMaxRichWidth: CGFloat = 560
    public static let panelMaxRichHeight: CGFloat = 420
}

/// Exact Dark and Light color tokens from `tokens/colors.elyx` and `tokens/colors-light.elyx`.
public struct FlitPalette: Sendable {
    public let capsuleBg: Color
    public let capsuleBorder: Color
    public let capsuleSpecular: Color
    public let capsuleShadow: Color
    public let capsuleSecondaryShadow: Color

    public let pillLockedBg: Color
    public let pillLockedBorder: Color
    public let pillFocusBg: Color
    public let pillFocusBorder: Color

    public let dropdownBg: Color
    public let dropdownBorder: Color

    public let rowActiveBg: Color
    public let rowActiveBorder: Color

    public let badgeBg: Color
    public let badgeBorder: Color
    public let badgeReadyBg: Color
    public let badgeReadyBorder: Color

    public let inkPrimary: Color
    public let inkSecondary: Color
    public let inkMuted: Color
    public let matchUnderline: Color

    public let isLight: Bool

    public static let dark = FlitPalette(
        capsuleBg: Color(.sRGB, red: 24/255, green: 25/255, blue: 28/255, opacity: 0.768627),
        capsuleBorder: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.141176),
        capsuleSpecular: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.14902),
        capsuleShadow: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.24),
        capsuleSecondaryShadow: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.10),
        pillLockedBg: Color(.sRGB, red: 36/255, green: 37/255, blue: 41/255, opacity: 0.619608),
        pillLockedBorder: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.101961),
        pillFocusBg: Color(.sRGB, red: 46/255, green: 48/255, blue: 54/255, opacity: 0.721569),
        pillFocusBorder: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.301961),
        dropdownBg: Color(.sRGB, red: 24/255, green: 25/255, blue: 28/255, opacity: 0.784314),
        dropdownBorder: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.117647),
        rowActiveBg: Color(.sRGB, red: 58/255, green: 60/255, blue: 68/255, opacity: 0.658824),
        rowActiveBorder: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.141176),
        badgeBg: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.101961),
        badgeBorder: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.180392),
        badgeReadyBg: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.160784),
        badgeReadyBorder: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.321569),
        inkPrimary: Color(.sRGB, red: 242/255, green: 243/255, blue: 245/255, opacity: 1),
        inkSecondary: Color(.sRGB, red: 166/255, green: 168/255, blue: 176/255, opacity: 1),
        inkMuted: Color(.sRGB, red: 124/255, green: 126/255, blue: 135/255, opacity: 1),
        matchUnderline: Color(.sRGB, red: 228/255, green: 230/255, blue: 238/255, opacity: 1),
        isLight: false
    )

    public static let light = FlitPalette(
        capsuleBg: Color(.sRGB, red: 246/255, green: 247/255, blue: 250/255, opacity: 0.784314),
        capsuleBorder: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.094118),
        capsuleSpecular: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.701961),
        capsuleShadow: Color(.sRGB, red: 15/255, green: 20/255, blue: 30/255, opacity: 0.10),
        capsuleSecondaryShadow: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.04),
        pillLockedBg: Color(.sRGB, red: 228/255, green: 231/255, blue: 238/255, opacity: 0.60),
        pillLockedBorder: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.070588),
        pillFocusBg: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.85098),
        pillFocusBorder: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.168627),
        dropdownBg: Color(.sRGB, red: 246/255, green: 247/255, blue: 250/255, opacity: 0.80),
        dropdownBorder: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.086275),
        rowActiveBg: Color(.sRGB, red: 220/255, green: 225/255, blue: 236/255, opacity: 0.74902),
        rowActiveBorder: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.094118),
        badgeBg: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.058824),
        badgeBorder: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.109804),
        badgeReadyBg: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.109804),
        badgeReadyBorder: Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.219608),
        inkPrimary: Color(.sRGB, red: 22/255, green: 24/255, blue: 29/255, opacity: 1),
        inkSecondary: Color(.sRGB, red: 84/255, green: 88/255, blue: 99/255, opacity: 1),
        inkMuted: Color(.sRGB, red: 122/255, green: 127/255, blue: 140/255, opacity: 1),
        matchUnderline: Color(.sRGB, red: 22/255, green: 24/255, blue: 29/255, opacity: 1),
        isLight: true
    )

    public static func forScheme(_ scheme: ColorScheme) -> FlitPalette {
        scheme == .light ? .light : .dark
    }
}

public enum FlitTypography {
    public static let activePillLabel = Font.system(size: 14, weight: .medium)
    public static let lockedPillLabel = Font.system(size: 13, weight: .medium)
    public static let rowTitle = Font.system(size: 13, weight: .medium)
    public static let rowHint = Font.system(size: 12, weight: .regular)
    public static let badgeLabel = Font.system(size: 11, weight: .medium)
}

/// Builds an AttributedString with a single crisp underline on matched character indices.
public enum FlitMatchText {
    public static func attributed(
        _ title: String,
        matchedRanges: [Range<String.Index>],
        primaryColor: Color,
        underlineColor: Color
    ) -> AttributedString {
        var attributed = AttributedString(title)
        attributed.foregroundColor = primaryColor
        guard !matchedRanges.isEmpty else { return attributed }

        for range in matchedRanges {
            if let lower = AttributedString.Index(range.lowerBound, within: attributed),
               let upper = AttributedString.Index(range.upperBound, within: attributed) {
                attributed[lower..<upper].underlineStyle = .single
                attributed[lower..<upper].foregroundColor = primaryColor
                attributed[lower..<upper].underlineColor = NSColor(underlineColor)
            }
        }
        return attributed
    }

    public static func prefixAttributed(
        _ title: String,
        query: String,
        primaryColor: Color,
        underlineColor: Color
    ) -> AttributedString {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            var attr = AttributedString(title)
            attr.foregroundColor = primaryColor
            return attr
        }

        // Prefer contiguous case-insensitive prefix/substring match first, otherwise fuzzy subsequence.
        let lowerTitle = title.lowercased()
        let lowerQuery = trimmed.lowercased()
        if let found = lowerTitle.range(of: lowerQuery) {
            return attributed(title, matchedRanges: [found], primaryColor: primaryColor, underlineColor: underlineColor)
        }

        var ranges: [Range<String.Index>] = []
        var searchIndex = title.startIndex
        for qChar in lowerQuery {
            var found: String.Index?
            var cursor = searchIndex
            while cursor < title.endIndex {
                if String(title[cursor]).lowercased() == String(qChar) {
                    found = cursor
                    break
                }
                cursor = title.index(after: cursor)
            }
            if let matchStart = found {
                let matchEnd = title.index(after: matchStart)
                ranges.append(matchStart..<matchEnd)
                searchIndex = matchEnd
            }
        }
        return attributed(title, matchedRanges: ranges, primaryColor: primaryColor, underlineColor: underlineColor)
    }
}
