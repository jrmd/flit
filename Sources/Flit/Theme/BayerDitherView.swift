import SwiftUI

/// Visual style presets controlling the edge-concentrated Bayer 4×4 luminance field
/// so text and emoji glyphs always sit on crisp negative space.
public enum BayerDitherStyle: Sendable {
    /// Wide active capsule pill — dots gather near top/bottom rims and trailing edge.
    case pillFocus
    /// Compact dropdown / clipboard list row — crisp edge sheen leaving title lane clean.
    case rowHighlight
    /// Square/rounded grid cell (Emoji Grid) — delicate perimeter halo around center glyph.
    case gridCell
    /// Compact segmented toggle pill (Compact | Grid / Preview).
    case segment
}

private struct FlitDitherActiveKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

public extension EnvironmentValues {
    /// Controls whether animated Bayer dither views should tick (set `false` when panel is hidden).
    var flitDitherActive: Bool {
        get { self[FlitDitherActiveKey.self] }
        set { self[FlitDitherActiveKey.self] = newValue }
    }
}

/// Corvanib-inspired procedural Bayer 4×4 ordered dot-matrix overlay with edge-concentrated
/// luminance falloff, crisp negative space behind content, and subtle optional 30fps shimmer.
public struct BayerDitherView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.flitDitherActive) private var ditherActive

    public var style: BayerDitherStyle
    public var opacity: Double
    public var animated: Bool

    public init(
        style: BayerDitherStyle = .pillFocus,
        opacity: Double = 1.0,
        animated: Bool = true
    ) {
        self.style = style
        self.opacity = opacity
        self.animated = animated
    }

    // Classic normalized 4×4 Bayer threshold matrix matching Corvanib's DitheredAudioWave.
    private static let bayer4: [[Double]] = [
        [ 0,  8,  2, 10],
        [12,  4, 14,  6],
        [ 3, 11,  1,  9],
        [15,  7, 13,  5]
    ].map { $0.map { ($0 + 0.5) / 16.0 } }

    @inline(__always)
    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    public var body: some View {
        let shouldAnimate = animated && !reduceMotion && ditherActive
        let isLight = colorScheme == .light

        Group {
            if shouldAnimate {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate * 0.85
                    ditherCanvas(isLight: isLight, phase: phase)
                }
            } else {
                ditherCanvas(isLight: isLight, phase: 0.0)
            }
        }
        .opacity(opacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func ditherCanvas(isLight: Bool, phase: Double) -> some View {
        Canvas(opaque: false, rendersAsynchronously: true) { context, size in
            drawMatrix(in: &context, size: size, isLight: isLight, phase: phase)
        }
    }

    private func drawMatrix(
        in canvas: inout GraphicsContext,
        size: CGSize,
        isLight: Bool,
        phase: Double
    ) {
        let pitch: CGFloat = 2.0
        let cols = max(1, Int(floor(size.width / pitch)))
        let rows = max(1, Int(floor(size.height / pitch)))
        guard cols > 1, rows > 1 else { return }

        let gridW = CGFloat(cols) * pitch
        let gridH = CGFloat(rows) * pitch
        let originX = (size.width - gridW) * 0.5
        let originY = (size.height - gridH) * 0.5

        let invCols = 1.0 / Double(cols)
        let invRows = 1.0 / Double(rows)

        let rBg = pitch * 0.22
        let rFaint = pitch * 0.27
        let rMid = pitch * 0.31
        let rBright = pitch * 0.35

        var bgPath = Path()
        var faintPath = Path()
        var midPath = Path()
        var brightPath = Path()

        @inline(__always)
        func addDot(to path: inout Path, cx: CGFloat, cy: CGFloat, r: CGFloat) {
            path.addRect(CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        }

        for r in 0..<rows {
            let v = (Double(r) + 0.5) * invRows
            let cy = originY + (CGFloat(r) + 0.5) * pitch
            let matrixRow = Self.bayer4[r & 3]

            // Vertical distance from center (0 center, 1 top/bottom edge)
            let edgeY = abs(v * 2.0 - 1.0)
            // Subtle top-rim bias matches macOS Liquid Glass specular lighting
            let topBias = (1.0 - v) * 0.24

            for c in 0..<cols {
                let u = (Double(c) + 0.5) * invCols
                let edgeX = abs(u * 2.0 - 1.0)
                let threshold = matrixRow[c & 3]

                // Organic low-amplitude shimmer wave (zero cost when static since phase == 0)
                let shimmer = phase == 0.0
                    ? 0.0
                    : 0.075 * sin(u * 6.2 + v * 3.1 - phase) + 0.045 * cos(u * 10.5 - phase * 0.7)

                let energy: Double
                switch style {
                case .pillFocus:
                    // Smooth C¹ edge-concentrated sheen with zero seams across 340pt / 500pt / wide widths.
                    let rim = pow(edgeY, 1.85) * 0.68
                    let rightCorner = Self.smoothstep(0.45, 1.0, u) * 0.46
                    let leftTip = (1.0 - Self.smoothstep(0.0, 0.18, u)) * 0.30
                    let centerMaskX = Self.smoothstep(0.04, 0.20, u) * (1.0 - Self.smoothstep(0.52, 0.86, u))
                    let centerMaskY = 1.0 - Self.smoothstep(0.24, 0.88, edgeY)
                    let centerQuiet = centerMaskX * centerMaskY * 0.44
                    energy = rim + rightCorner + leftTip + topBias - centerQuiet + shimmer

                case .rowHighlight:
                    // Smooth C¹ top/bottom micro-edge + right-side accent fading cleanly behind title.
                    let rim = pow(edgeY, 1.9) * 0.54
                    let rightFade = Self.smoothstep(0.35, 1.0, u) * 0.46
                    let leftEdge = (1.0 - Self.smoothstep(0.0, 0.18, u)) * 0.34
                    let pocketMaskX = Self.smoothstep(0.03, 0.16, u) * (1.0 - Self.smoothstep(0.40, 0.82, u))
                    let pocketMaskY = 1.0 - Self.smoothstep(0.28, 0.86, edgeY)
                    let titlePocket = pocketMaskX * pocketMaskY * 0.26
                    energy = rim + rightFade + leftEdge + topBias * 0.7 - titlePocket + shimmer

                case .gridCell:
                    // Radial perimeter halo keeping center emoji completely crisp & unmuddied.
                    let dist = sqrt(edgeX * edgeX + edgeY * edgeY) / 1.41421356
                    let perimeter = pow(max(0.0, dist - 0.20) / 0.80, 1.45) * 0.92
                    let bottomRim = pow(v, 2.2) * 0.25
                    energy = perimeter + bottomRim + shimmer * 0.85

                case .segment:
                    // Balanced diagonal specular sheen across compact toggle capsule.
                    let rim = pow(edgeY, 1.55) * 0.58
                    let diag = pow(max(0.0, (u + (1.0 - v)) * 0.5 - 0.25), 1.4) * 0.52
                    energy = rim + diag + shimmer * 0.6
                }

                guard energy > 0.11 else { continue }

                let cx = originX + (CGFloat(c) + 0.5) * pitch

                if energy >= 0.92 && threshold < 0.78 {
                    addDot(to: &brightPath, cx: cx, cy: cy, r: rBright)
                } else if energy >= 0.54 {
                    let norm = (energy - 0.22) / 0.70
                    if norm > threshold {
                        if norm > 0.74 {
                            addDot(to: &brightPath, cx: cx, cy: cy, r: rBright * 0.92)
                        } else {
                            addDot(to: &midPath, cx: cx, cy: cy, r: rMid)
                        }
                    } else if norm > threshold * 0.56 {
                        addDot(to: &faintPath, cx: cx, cy: cy, r: rFaint)
                    }
                } else {
                    let norm = (energy - 0.11) / 0.43
                    if norm > threshold * 0.92 {
                        addDot(to: &faintPath, cx: cx, cy: cy, r: rFaint)
                    } else if norm > threshold * 0.48 {
                        addDot(to: &bgPath, cx: cx, cy: cy, r: rBg)
                    }
                }
            }
        }

        if isLight {
            // Crisp obsidian ink tones (matching Corvanib's Light Liquid Glass palette).
            let ink = Color(.sRGB, red: 28/255, green: 27/255, blue: 33/255, opacity: 1)
            canvas.fill(bgPath, with: .color(ink.opacity(0.045)))
            canvas.fill(faintPath, with: .color(ink.opacity(0.085)))
            canvas.fill(midPath, with: .color(ink.opacity(0.145)))
            canvas.fill(brightPath, with: .color(ink.opacity(0.22)))
        } else {
            // Warm Corvanib bone (#F2EEE9) ordered dot tiers for Dark Liquid Glass.
            let bone = Color(.sRGB, red: 242/255, green: 238/255, blue: 233/255, opacity: 1)
            canvas.fill(bgPath, with: .color(bone.opacity(0.045)))
            canvas.fill(faintPath, with: .color(bone.opacity(0.085)))
            canvas.fill(midPath, with: .color(bone.opacity(0.15)))
            canvas.fill(brightPath, with: .color(bone.opacity(0.24)))
        }
    }
}
