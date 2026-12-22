import SwiftUI

extension InkRing {
    /// The logo: one stroke of ink, heavy on the right, with two hairs running off it.
    static let logo = InkRing(
        radius: 0.36,
        wisps: [
            Wisp(turn: 0.56, length: 1.0, lean: 0.30, curl: 0.85, width: 0.07),
            Wisp(turn: 0.63, length: 0.8, lean: 0.34, curl: 0.6, width: 0.06),
        ],
        weight: logoWeight)

    /// The stroke without the hairs, for the floating window.
    static let badge = InkRing(radius: 0.4, line: 0.1...0.44, weight: logoWeight)

    /// The same stroke at menu bar size: thicker, with clean edges. Open while listening.
    static func small(open: Bool) -> InkRing {
        InkRing(sweep: open ? 0.7 : 1, rough: 0, radius: 0.4, line: 0.16...0.5, weight: logoWeight)
    }

    private static func logoWeight(_ turn: Double) -> Double {
        func swell(_ center: Double, _ width: Double) -> Double {
            let d = abs(turn - center), nearest = min(d, 1 - d)
            return exp(-nearest * nearest / (2 * width * width))
        }
        return 0.14 + 0.82 * swell(0.62, 0.12) + 0.25 * swell(0.12, 0.07)
    }
}

/// The ring above a valley in fog, as in Arrival. It sits in the middle, the hills stay clear of it.
struct AppIcon: View {
    /// Below about 64 pixels the hairs, the grain and the far hills only turn to dirt.
    var small = false

    private let tile = RoundedRectangle(cornerRadius: 185, style: .continuous)
    private let fog = Color(red: 0.92, green: 0.935, blue: 0.935)
    private let far = Color(red: 0.55, green: 0.60, blue: 0.62)
    private let near = Color(red: 0.10, green: 0.125, blue: 0.14)

    var body: some View {
        ZStack {
            tile.fill(near).frame(width: 824, height: 824).shadow(color: .black.opacity(0.28), radius: 14, y: 10)
            scene.frame(width: 824, height: 824).clipShape(tile)
        }
        .frame(width: 1024, height: 1024)
    }

    private var scene: some View {
        ZStack {
            LinearGradient(
                stops: [.init(color: Color(red: 0.38, green: 0.425, blue: 0.45), location: 0), .init(color: fog, location: 0.74)],
                startPoint: .top, endPoint: .bottom)
            // Wide enough not to look like a lamp.
            RadialGradient(
                colors: [.white.opacity(0.62), .white.opacity(0)], center: .center,
                startRadius: 0, endRadius: 520)
            if small {
                InkRing.small(open: false).path(in: CGRect(x: 0, y: 0, width: 610, height: 610))
                    .fill(Color.ink).frame(width: 610, height: 610)
            } else {
                // The fog between the hills hides their feet.
                Hills(heights: [0.85, 0.815, 0.84, 0.885, 0.85, 0.82])
                    .fill(LinearGradient(
                        stops: [.init(color: far, location: 0.81), .init(color: fog.opacity(0), location: 0.95)],
                        startPoint: .top, endPoint: .bottom))
                    .blur(radius: 5)
                Inked(ring: .logo, color: .ink).frame(width: 620, height: 620)
            }
            Hills(heights: [0.905, 0.92, 0.945, 0.935, 0.905, 0.885])
                .fill(LinearGradient(colors: [near, near.opacity(0.8)], startPoint: UnitPoint(x: 0.5, y: 0.88), endPoint: .bottom))
                .blur(radius: small ? 0 : 2)
        }
    }
}

/// A gentle line through evenly spaced heights, filled down to the bottom.
private struct Hills: Shape {
    /// Shares of the frame, from the top.
    let heights: [Double]

    func path(in rect: CGRect) -> Path {
        let points = heights.enumerated().map { i, height in
            CGPoint(x: rect.minX + rect.width * Double(i) / Double(heights.count - 1), y: rect.minY + rect.height * height)
        }
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: points[0])
        for (a, b) in zip(points, points.dropFirst()) {
            let x = (a.x + b.x) / 2
            path.addCurve(to: b, control1: CGPoint(x: x, y: a.y), control2: CGPoint(x: x, y: b.y))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

@MainActor
func menuBarImage(active: Bool, size: CGFloat = 18) -> NSImage {
    let area = CGRect(x: 0, y: 0, width: size, height: size)
    let renderer = ImageRenderer(
        content: InkRing.small(open: active).path(in: area).fill(.black).frame(width: size, height: size))
    renderer.scale = 2
    let image = renderer.nsImage ?? NSImage()
    image.isTemplate = true
    return image
}
