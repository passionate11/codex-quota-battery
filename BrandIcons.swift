import AppKit
import CoreGraphics

/// Shared monochrome vector marks for menu bar template rendering and popover cards.
/// Codex blossom silhouette geometry adapted from LobeHub Icons (Copyright (c) 2023 LobeHub, MIT License; see LICENSE).
enum BrandIcons {
    private static let antigravitySize = CGSize(width: 16, height: 14)

    private static let antigravityPath: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addCurve(to: CGPoint(x: 8, y: 14), control1: CGPoint(x: 3.6, y: 3.6), control2: CGPoint(x: 3.2, y: 14))
        p.addCurve(to: CGPoint(x: 16, y: 0), control1: CGPoint(x: 12.8, y: 14), control2: CGPoint(x: 12.4, y: 3.6))
        p.addCurve(to: CGPoint(x: 8, y: 6.4), control1: CGPoint(x: 12.4, y: 0), control2: CGPoint(x: 11.6, y: 6.4))
        p.addCurve(to: CGPoint(x: 0, y: 0), control1: CGPoint(x: 4.4, y: 6.4), control2: CGPoint(x: 3.6, y: 0))
        p.closeSubpath()
        return p.copy() ?? p
    }()

    /// Normalized 1x1 unit square in unflipped (Y-up) coordinates; uses even-odd fill for the `>_` cutout.
    private static let codexUnitPath: CGPath = {
        let p = CGMutablePath()
        // Outer blossom silhouette
        p.move(to: CGPoint(x: 0.33689, y: 0.98089))
        p.addCurve(to: CGPoint(x: 0.46383, y: 0.99822), control1: CGPoint(x: 0.37703, y: 0.99740), control2: CGPoint(x: 0.42073, y: 1.00337))
        p.addCurve(to: CGPoint(x: 0.61233, y: 0.92739), control1: CGPoint(x: 0.51939, y: 0.99183), control2: CGPoint(x: 0.56889, y: 0.96822))
        p.addCurve(to: CGPoint(x: 0.61439, y: 0.92622), control1: CGPoint(x: 0.61289, y: 0.92683), control2: CGPoint(x: 0.61367, y: 0.92644))
        p.addCurve(to: CGPoint(x: 0.61678, y: 0.92622), control1: CGPoint(x: 0.61517, y: 0.92603), control2: CGPoint(x: 0.61599, y: 0.92603))
        p.addCurve(to: CGPoint(x: 0.78600, y: 0.91094), control1: CGPoint(x: 0.67326, y: 0.94081), control2: CGPoint(x: 0.73305, y: 0.93541))
        p.addLine(to: CGPoint(x: 0.78861, y: 0.90972))
        p.addLine(to: CGPoint(x: 0.79506, y: 0.90656))
        p.addCurve(to: CGPoint(x: 0.91661, y: 0.77328), control1: CGPoint(x: 0.85049, y: 0.87846), control2: CGPoint(x: 0.89372, y: 0.83105))
        p.addCurve(to: CGPoint(x: 0.93411, y: 0.68467), control1: CGPoint(x: 0.92822, y: 0.74494), control2: CGPoint(x: 0.93400, y: 0.71544))
        p.addCurve(to: CGPoint(x: 0.92667, y: 0.61672), control1: CGPoint(x: 0.93495, y: 0.66178), control2: CGPoint(x: 0.93244, y: 0.63889))
        p.addCurve(to: CGPoint(x: 0.92833, y: 0.61033), control1: CGPoint(x: 0.92609, y: 0.61445), control2: CGPoint(x: 0.92672, y: 0.61204))
        p.addCurve(to: CGPoint(x: 0.99406, y: 0.48978), control1: CGPoint(x: 0.96133, y: 0.57661), control2: CGPoint(x: 0.98322, y: 0.53644))
        p.addCurve(to: CGPoint(x: 0.94478, y: 0.27567), control1: CGPoint(x: 1.01011, y: 0.41061), control2: CGPoint(x: 0.99367, y: 0.33922))
        p.addLine(to: CGPoint(x: 0.93722, y: 0.26644))
        p.addCurve(to: CGPoint(x: 0.81494, y: 0.18933), control1: CGPoint(x: 0.90484, y: 0.22938), control2: CGPoint(x: 0.86234, y: 0.20258))
        p.addCurve(to: CGPoint(x: 0.81044, y: 0.18511), control1: CGPoint(x: 0.81286, y: 0.18872), control2: CGPoint(x: 0.81119, y: 0.18715))
        p.addCurve(to: CGPoint(x: 0.76933, y: 0.10211), control1: CGPoint(x: 0.79983, y: 0.15450), control2: CGPoint(x: 0.78917, y: 0.12828))
        p.addCurve(to: CGPoint(x: 0.56317, y: 0.00000), control1: CGPoint(x: 0.71933, y: 0.03617), control2: CGPoint(x: 0.64589, y: -0.00044))
        p.addCurve(to: CGPoint(x: 0.38778, y: 0.07233), control1: CGPoint(x: 0.49722, y: 0.00033), control2: CGPoint(x: 0.43878, y: 0.02444))
        p.addCurve(to: CGPoint(x: 0.38194, y: 0.07367), control1: CGPoint(x: 0.38622, y: 0.07380), control2: CGPoint(x: 0.38399, y: 0.07430))
        p.addCurve(to: CGPoint(x: 0.31506, y: 0.06600), control1: CGPoint(x: 0.36039, y: 0.06672), control2: CGPoint(x: 0.33861, y: 0.06572))
        p.addCurve(to: CGPoint(x: 0.20700, y: 0.09189), control1: CGPoint(x: 0.27754, y: 0.06630), control2: CGPoint(x: 0.24058, y: 0.07516))
        p.addCurve(to: CGPoint(x: 0.11756, y: 0.16606), control1: CGPoint(x: 0.17182, y: 0.10932), control2: CGPoint(x: 0.14120, y: 0.13471))
        p.addCurve(to: CGPoint(x: 0.09456, y: 0.20033), control1: CGPoint(x: 0.10911, y: 0.17728), control2: CGPoint(x: 0.10072, y: 0.18783))
        p.addCurve(to: CGPoint(x: 0.07400, y: 0.25372), control1: CGPoint(x: 0.08614, y: 0.21749), control2: CGPoint(x: 0.07926, y: 0.23535))
        p.addCurve(to: CGPoint(x: 0.07322, y: 0.38139), control1: CGPoint(x: 0.06290, y: 0.29552), control2: CGPoint(x: 0.06263, y: 0.33946))
        p.addCurve(to: CGPoint(x: 0.07356, y: 0.38450), control1: CGPoint(x: 0.07357, y: 0.38239), control2: CGPoint(x: 0.07368, y: 0.38345))
        p.addCurve(to: CGPoint(x: 0.07206, y: 0.38717), control1: CGPoint(x: 0.07337, y: 0.38553), control2: CGPoint(x: 0.07284, y: 0.38647))
        p.addCurve(to: CGPoint(x: 0.01461, y: 0.47889), control1: CGPoint(x: 0.04639, y: 0.41314), control2: CGPoint(x: 0.02678, y: 0.44446))
        p.addCurve(to: CGPoint(x: 0.00067, y: 0.54511), control1: CGPoint(x: 0.00652, y: 0.50010), control2: CGPoint(x: 0.00181, y: 0.52244))
        p.addCurve(to: CGPoint(x: 0.00850, y: 0.63400), control1: CGPoint(x: -0.00135, y: 0.57497), control2: CGPoint(x: 0.00129, y: 0.60496))
        p.addCurve(to: CGPoint(x: 0.11589, y: 0.77944), control1: CGPoint(x: 0.02722, y: 0.69578), control2: CGPoint(x: 0.06306, y: 0.74428))
        p.addCurve(to: CGPoint(x: 0.14928, y: 0.79778), control1: CGPoint(x: 0.12767, y: 0.78728), control2: CGPoint(x: 0.13883, y: 0.79339))
        p.addCurve(to: CGPoint(x: 0.18517, y: 0.81039), control1: CGPoint(x: 0.16122, y: 0.80272), control2: CGPoint(x: 0.17317, y: 0.80689))
        p.addCurve(to: CGPoint(x: 0.18878, y: 0.81406), control1: CGPoint(x: 0.18691, y: 0.81093), control2: CGPoint(x: 0.18826, y: 0.81231))
        p.addCurve(to: CGPoint(x: 0.23483, y: 0.90378), control1: CGPoint(x: 0.19789, y: 0.84678), control2: CGPoint(x: 0.21356, y: 0.87730))
        p.addCurve(to: CGPoint(x: 0.33689, y: 0.98089), control1: CGPoint(x: 0.26165, y: 0.93783), control2: CGPoint(x: 0.29680, y: 0.96439))
        p.closeSubpath()

        // Inner `_` underscore cutout
        p.move(to: CGPoint(x: 0.53033, y: 0.39394))
        p.addCurve(to: CGPoint(x: 0.49693, y: 0.35861), control1: CGPoint(x: 0.51159, y: 0.39289), control2: CGPoint(x: 0.49693, y: 0.37739))
        p.addCurve(to: CGPoint(x: 0.53033, y: 0.32328), control1: CGPoint(x: 0.49693, y: 0.33984), control2: CGPoint(x: 0.51159, y: 0.32433))
        p.addLine(to: CGPoint(x: 0.73233, y: 0.32328))
        p.addCurve(to: CGPoint(x: 0.76463, y: 0.34035), control1: CGPoint(x: 0.74543, y: 0.32254), control2: CGPoint(x: 0.75786, y: 0.32911))
        p.addCurve(to: CGPoint(x: 0.76463, y: 0.37687), control1: CGPoint(x: 0.77140, y: 0.35158), control2: CGPoint(x: 0.77140, y: 0.36564))
        p.addCurve(to: CGPoint(x: 0.73233, y: 0.39394), control1: CGPoint(x: 0.75786, y: 0.38811), control2: CGPoint(x: 0.74543, y: 0.39468))
        p.addLine(to: CGPoint(x: 0.53033, y: 0.39394))
        p.closeSubpath()

        // Inner `>` chevron cutout
        p.move(to: CGPoint(x: 0.30344, y: 0.65389))
        p.addCurve(to: CGPoint(x: 0.25575, y: 0.66611), control1: CGPoint(x: 0.29345, y: 0.67017), control2: CGPoint(x: 0.27234, y: 0.67558))
        p.addCurve(to: CGPoint(x: 0.24200, y: 0.61883), control1: CGPoint(x: 0.23916, y: 0.65664), control2: CGPoint(x: 0.23307, y: 0.63572))
        p.addLine(to: CGPoint(x: 0.31267, y: 0.49528))
        p.addLine(to: CGPoint(x: 0.24233, y: 0.37661))
        p.addCurve(to: CGPoint(x: 0.24193, y: 0.34126), control1: CGPoint(x: 0.23589, y: 0.36574), control2: CGPoint(x: 0.23574, y: 0.35227))
        p.addCurve(to: CGPoint(x: 0.27235, y: 0.32323), control1: CGPoint(x: 0.24812, y: 0.33024), control2: CGPoint(x: 0.25971, y: 0.32337))
        p.addCurve(to: CGPoint(x: 0.30317, y: 0.34056), control1: CGPoint(x: 0.28498, y: 0.32308), control2: CGPoint(x: 0.29673, y: 0.32969))
        p.addLine(to: CGPoint(x: 0.38394, y: 0.47694))
        p.addCurve(to: CGPoint(x: 0.38422, y: 0.51250), control1: CGPoint(x: 0.39043, y: 0.48788), control2: CGPoint(x: 0.39053, y: 0.50146))
        p.addLine(to: CGPoint(x: 0.30344, y: 0.65389))
        p.closeSubpath()

        return p.copy() ?? p
    }()

    static func drawAntigravity(in rect: NSRect, color: NSColor) {
        guard let nsCtx = NSGraphicsContext.current else { return }
        let ctx = nsCtx.cgContext
        let scale = min(rect.width / antigravitySize.width, rect.height / antigravitySize.height)
        guard scale > 0 else { return }
        let drawnW = antigravitySize.width * scale
        let drawnH = antigravitySize.height * scale
        let ox = rect.minX + (rect.width - drawnW) / 2
        let oy = rect.minY + (rect.height - drawnH) / 2

        ctx.saveGState()
        color.setFill()
        if nsCtx.isFlipped {
            ctx.translateBy(x: ox, y: oy + drawnH)
            ctx.scaleBy(x: scale, y: -scale)
        } else {
            ctx.translateBy(x: ox, y: oy)
            ctx.scaleBy(x: scale, y: scale)
        }
        ctx.addPath(antigravityPath)
        ctx.fillPath()
        ctx.restoreGState()
    }

    static func drawCodex(in rect: NSRect, color: NSColor) {
        guard let nsCtx = NSGraphicsContext.current else { return }
        let ctx = nsCtx.cgContext
        let side = min(rect.width, rect.height)
        guard side > 0 else { return }
        let ox = rect.minX + (rect.width - side) / 2
        let oy = rect.minY + (rect.height - side) / 2

        ctx.saveGState()
        color.setFill()
        if nsCtx.isFlipped {
            ctx.translateBy(x: ox, y: oy + side)
            ctx.scaleBy(x: side, y: -side)
        } else {
            ctx.translateBy(x: ox, y: oy)
            ctx.scaleBy(x: side, y: side)
        }
        ctx.addPath(codexUnitPath)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
    }
}
