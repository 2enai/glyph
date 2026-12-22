import SwiftUI

/// An ink ring: thickness along a circle, soft uneven edges, and hairs where the ink runs.
struct InkRing {
    struct Wisp {
        var turn: Double
        /// Share of the radius.
        var length: Double
        /// Direction it leaves in: 0 along the ring, positive outward, negative inward. Radians.
        var lean: Double
        /// How much it bends back along the way. Radians.
        var curl: Double
        var width: Double = 0.05
    }

    /// Drawn part of the ring, 0 to 1.
    var sweep: Double = 1
    /// How uneven the edges are. 0 is a clean brush line.
    var rough: Double = 1
    /// Where the stroke begins, in turns clockwise from the top.
    var origin: Double = 0.6
    /// Radius as a share of the frame.
    var radius: Double = 0.36
    /// Thinnest and thickest line as a share of the radius.
    var line: ClosedRange<Double> = 0.05...0.34
    var wisps: [Wisp] = []
    let weight: (Double) -> Double

    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) * radius
        let center = CGPoint(x: rect.midX, y: rect.midY)

        func half(_ turn: Double) -> Double {
            let w = max(0, min(1, weight(turn)))
            let base = line.lowerBound + (line.upperBound - line.lowerBound) * w
            return r * base / 2 * (1 + 0.16 * rough * Self.noise(turn, 2...7, seed: 5))
        }
        func angle(_ turn: Double) -> Double { (origin + turn) * 2 * .pi - .pi / 2 }
        func point(_ turn: Double, _ distance: Double) -> CGPoint {
            CGPoint(x: center.x + cos(angle(turn)) * distance, y: center.y + sin(angle(turn)) * distance)
        }
        func middle(_ turn: Double) -> Double { r * (1 + 0.012 * rough * Self.noise(turn, 1...4, seed: 1)) }
        func edge(_ turn: Double, _ side: Double) -> CGPoint {
            let h = half(turn)
            let grain = rough * (0.10 * h + 0.004 * r) * Self.noise(turn, 5...70, seed: side > 0 ? 2 : 3)
            return point(turn, middle(turn) + side * (h + grain))
        }

        var path = Path()
        let steps = max(10, Int(420 * sweep))
        let turns = (0...steps).map { sweep * Double($0) / Double(steps) }
        if sweep >= 0.9999 {
            // Two closed outlines; the inner one runs backwards and leaves the hole.
            path.addLines(turns.dropLast().map { edge($0, 1) })
            path.closeSubpath()
            path.addLines(turns.dropLast().reversed().map { edge($0, -1) })
            path.closeSubpath()
        } else {
            path.addLines(turns.map { edge($0, 1) } + turns.reversed().map { edge($0, -1) })
            path.closeSubpath()
            for end in [0, sweep] {
                let h = half(end), p = point(end, middle(end))
                path.addEllipse(in: CGRect(x: p.x - h, y: p.y - h, width: 2 * h, height: 2 * h))
            }
        }

        for wisp in wisps where wisp.turn < sweep && wisp.length > 0.02 {
            let side = wisp.lean < 0 ? -1.0 : 1.0
            var at = point(wisp.turn, middle(wisp.turn) + side * half(wisp.turn) * 0.45)
            var heading = angle(wisp.turn) + .pi / 2 - wisp.lean
            let count = 22, step = wisp.length * r / Double(count)
            var left: [CGPoint] = [], right: [CGPoint] = []
            for i in 0...count {
                let t = Double(i) / Double(count)
                let w = r * wisp.width / 2 * pow(1 - t, 0.75)
                left.append(CGPoint(x: at.x + sin(heading) * w, y: at.y - cos(heading) * w))
                right.append(CGPoint(x: at.x - sin(heading) * w, y: at.y + cos(heading) * w))
                at.x += cos(heading) * step
                at.y += sin(heading) * step
                heading += wisp.curl / Double(count) * (0.4 + 1.2 * t)
            }
            // Same winding as the ring, so overlaps stay filled.
            path.addLines(left + right.reversed())
            path.closeSubpath()
        }
        return path
    }

    /// Smooth noise around the ring, about -1 to 1. Whole-number waves, so it has no seam.
    static func noise(_ turn: Double, _ waves: ClosedRange<Int>, seed: Int) -> Double {
        var sum = 0.0, power = 0.0
        for k in waves {
            var hash = UInt64(bitPattern: Int64(k &* 7919 &+ seed &* 104_729))
            hash = (hash ^ (hash >> 30)) &* 0xBF58_476D_1CE4_E5B9
            hash = (hash ^ (hash >> 27)) &* 0x94D0_49BB_1331_11EB
            let phase = Double((hash ^ (hash >> 31)) % 10_000) / 10_000 * 2 * .pi
            let size = pow(Double(k), -0.8)
            sum += size * cos(2 * .pi * Double(k) * turn + phase)
            power += size * size
        }
        return sum / (power * 2).squareRoot()
    }
}

/// Draws a ring as wet ink: neighbouring shapes flow together, with a faint bleed around them.
struct Inked: View {
    let ring: InkRing
    let color: Color
    /// Drawn larger and scaled down, which smooths the hard edge the threshold leaves.
    var oversample: CGFloat = 3

    var body: some View {
        GeometryReader { area in
            let size = min(area.size.width, area.size.height), big = size * oversample
            // A canvas cuts off what leaves it. The hairs and their bleed reach a little outside.
            let margin = big * 0.1
            Canvas { context, _ in
                let path = ring.path(in: CGRect(x: margin, y: margin, width: big, height: big))
                var bleed = context
                bleed.addFilter(.blur(radius: big * 0.014))
                bleed.fill(path, with: .color(color.opacity(0.3)))
                context.addFilter(.alphaThreshold(min: 0.5, color: color))
                context.addFilter(.blur(radius: big * 0.006))
                context.drawLayer { $0.fill(path, with: .color(.black)) }
            }
            .frame(width: big + 2 * margin, height: big + 2 * margin)
            .scaleEffect(1 / oversample)
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

extension Color {
    static let ink = Color(red: 0.055, green: 0.06, blue: 0.07)
    static let paper = Color(red: 0.955, green: 0.96, blue: 0.96)
}
