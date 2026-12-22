import SwiftUI

extension InkRing {
    /// A ring of its own for every number, in the same hand as the logo: a few places where the
    /// ink pools, and hairs that run off from there.
    static func logogram(_ seed: Int) -> InkRing {
        var state = UInt64(bitPattern: Int64(seed)) &* 0x9E37_79B9_7F4A_7C15
        func random(_ range: ClosedRange<Double>) -> Double {
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return range.lowerBound + (range.upperBound - range.lowerBound) * Double((z ^ (z >> 31)) % 100_000) / 100_000
        }

        let pools = (0..<Int(random(2...4.99))).map { i in
            (at: random(0...1), width: random(0.03...0.10), depth: i == 0 ? random(0.75...0.95) : random(0.25...0.6))
        }
        var wisps: [Wisp] = []
        for pool in pools {
            for _ in 0..<Int(random(1...3.4)) {
                let out = random(0...1) < 0.75 ? 1.0 : -1.0
                wisps.append(Wisp(
                    turn: (pool.at + random(-0.07...0.05) + 1).truncatingRemainder(dividingBy: 1),
                    length: random(0.25...0.85) * (out > 0 ? 1 : 0.5) * (0.6 + 0.6 * pool.depth),
                    lean: out * random(0.25...0.9), curl: out * random(0.3...1.9),
                    width: random(0.045...0.085)))
            }
        }
        return InkRing(origin: random(0...1), radius: 0.33, line: 0.045...0.36, wisps: wisps) { turn in
            pools.reduce(0.1) { sum, pool in
                let d = abs(turn - pool.at), nearest = min(d, 1 - d)
                return sum + pool.depth * exp(-nearest * nearest / (2 * pool.width * pool.width))
            }
        }
    }
}
