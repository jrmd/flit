import AppKit
import SwiftUI

/// Native macOS 26 Liquid Glass surface implemented directly in SwiftUI via `.glassEffect(...)`
/// so its geometry and corner curvature animate in exact frame-by-frame lockstep with SwiftUI
/// layout transitions across the capsule morph and dropdown popovers.
public struct LiquidGlassSurface: View {
    public var cornerRadius: CGFloat
    public var tintColor: Color?
    public var style: NSGlassEffectView.Style

    public init(
        cornerRadius: CGFloat,
        tintColor: Color? = nil,
        style: NSGlassEffectView.Style = .regular
    ) {
        self.cornerRadius = cornerRadius
        self.tintColor = tintColor
        self.style = style
    }

    public var body: some View {
        let baseGlass: Glass = (style == .clear) ? .clear : .regular
        let resolvedGlass = tintColor.map { baseGlass.tint($0) } ?? baseGlass

        Color.clear
            .glassEffect(
                resolvedGlass,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Inner 1pt top specular highlight matching `inner-shadow: 0 1 0 capsule-specular`.
public struct SpecularTopHighlight: View {
    public let cornerRadius: CGFloat
    public let color: Color

    public init(cornerRadius: CGFloat, color: Color) {
        self.cornerRadius = cornerRadius
        self.color = color
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: color, location: 0.0),
                        .init(color: color.opacity(0.25), location: 0.22),
                        .init(color: .clear, location: 0.55)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
