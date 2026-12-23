import Foundation

/// Finds places where a long recording can be cut without splitting a word, so finished
/// parts are recognized while the user is still talking and stopping stays fast.
public struct Segmenter: Sendable {
    public var sampleRate = 16_000
    /// Do not cut before this much audio has piled up.
    public var minSegment: TimeInterval = 12
    /// How long the speaker has to pause at the cut. The longer the wait, the less picky:
    /// a full stop at first, then a comma, then any breath.
    func minPause(after seconds: TimeInterval) -> TimeInterval {
        switch seconds {
        case ..<18: 0.45
        case ..<26: 0.3
        default: 0.18
        }
    }

    public init() {}

    /// Returns the sample index to cut at, or nil to keep waiting.
    public func cut(in samples: ArraySlice<Float>) -> Int? {
        let frame = sampleRate / 50  // 20 ms
        let frames = samples.count / frame
        guard Double(samples.count) / Double(sampleRate) >= minSegment, frames > 0 else { return nil }

        var energy = [Float](repeating: 0, count: frames)
        for f in 0..<frames {
            let start = samples.startIndex + f * frame
            var sum: Float = 0
            for i in start..<(start + frame) { sum += samples[i] * samples[i] }
            energy[f] = (sum / Float(frame)).squareRoot()
        }
        let sorted = energy.sorted()
        let floor = sorted[frames / 10], speech = sorted[frames * 9 / 10]
        // Silence is relative to this speaker and room, and always well below speech, so
        // steady talking without a quiet moment is never mistaken for a pause.
        let threshold = min(max(floor * 1.8, min(speech * 0.12, 0.02)), speech * 0.3)

        let need = Int(minPause(after: Double(samples.count) / Double(sampleRate)) * 50)
        let earliest = Int(minSegment * 50 * 0.6)
        var run = 0
        var best: Int?
        for f in 0..<frames {
            if energy[f] <= threshold {
                run += 1
                // Latest long-enough pause wins; cut in its middle.
                if run >= need, f - run / 2 >= earliest { best = f - run / 2 }
            } else {
                run = 0
            }
        }
        return best.map { samples.startIndex + $0 * frame }
    }

    /// Joins separately recognized parts: a space only between Latin words.
    public static func join(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.reduce("") { out, part in
            guard let last = out.last, let first = part.first else { return out + part }
            let latin = last.isASCII && first.isASCII
            return out + (latin ? " " : "") + part
        }
    }
}

public enum Loudness {
    /// Whether somebody is talking right from the first moment, and may have begun before it.
    public static func beginsMidway(_ samples: [Float]) -> Bool {
        let first = samples.prefix(3_200)
        return first.count == 3_200 && !isQuiet(first, comparedTo: samples[...])
    }

    public static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }
    /// True when nothing in `tail` comes close to the speech before it.
    public static func isQuiet(_ tail: ArraySlice<Float>, comparedTo speech: ArraySlice<Float>, strictly: Bool = false) -> Bool {
        let frame = 800  // 50 ms
        func levels(_ s: ArraySlice<Float>) -> [Float] {
            stride(from: s.startIndex, to: s.endIndex, by: frame).map { rms(s[$0..<min($0 + frame, s.endIndex)]) }
        }
        let loud = levels(speech).sorted()
        guard let peak = levels(tail).max(), !loud.isEmpty else { return true }
        return peak < max(0.0015, loud[loud.count * 9 / 10] * 0.1) * (strictly ? 0.5 : 1)
    }
    /// True when somebody spoke and stopped at least a quarter of a second ago.
    public static func hasGoneQuiet(_ samples: [Float]) -> Bool {
        let end = samples.count - 4_000
        return end > 4_000 && isQuiet(samples[end...], comparedTo: samples[..<end]) && containsSpeech(samples)
    }
    /// True when the recording holds something louder than its own background.
    public static func containsSpeech(_ samples: [Float], sampleRate: Int = 16_000) -> Bool {
        let frame = sampleRate / 20
        let levels = stride(from: 0, to: samples.count - frame, by: frame).map { rms(samples[$0..<($0 + frame)]) }
        guard levels.count >= 4 else { return false }
        // Half a second is enough, however long the silence before it.
        return levels.filter { $0 > 0.0025 }.count >= min(10, (levels.count + 19) / 20)
    }
}
