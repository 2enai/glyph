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

struct AppIcon: View {
    /// Below about 64 pixels the hairs and the grain only turn to dirt.
    var small = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [.white, Color(white: 0.92)], startPoint: .top, endPoint: .bottom))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.28), radius: 14, y: 10)
            if small {
                InkRing.small(open: false).path(in: CGRect(x: 0, y: 0, width: 660, height: 660))
                    .fill(Color.ink).frame(width: 660, height: 660)
            } else {
                Inked(ring: .logo, color: .ink).frame(width: 733, height: 733)
            }
        }
        .frame(width: 1024, height: 1024)
    }
}

@MainActor
func menuBarImage(active: Bool) -> NSImage {
    let area = CGRect(x: 0, y: 0, width: 18, height: 18)
    let renderer = ImageRenderer(
        content: InkRing.small(open: active).path(in: area).fill(.black).frame(width: 18, height: 18))
    renderer.scale = 2
    let image = renderer.nsImage ?? NSImage()
    image.isTemplate = true
    return image
}
