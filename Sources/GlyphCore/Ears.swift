import Foundation

/// Decides what gets into the recording while two microphones are open: the one the user chose, and
/// the Mac's own, which listens along as long as the first brings nothing. A wireless one whose other
/// half is switched off looks connected and sends zeros.
public struct Ears: Sendable {
    /// This many zeros in a row, one second, are no pause between words. A real microphone always hears a little.
    static let limit = 16_000
    /// The recording.
    public var samples: [Float] = []
    /// What the Mac's own microphone heard since the chosen one went silent.
    public private(set) var aside: [Float] = []
    /// How much the chosen one has brought, zeros too.
    public private(set) var brought = 0
    /// One that has not brought anything yet counts as silent.
    private var zeros = limit
    private var quietSince = Date()
    /// It was silent the last time as well, so there is less to wait for.
    private var isExpected = false

    public init(at now: Date = Date()) { quietSince = now }

    public var isSilent: Bool { zeros >= Self.limit }

    /// Another microphone is the chosen one from here on.
    public mutating func open(expectingSilence isExpected: Bool = false) {
        zeros = Self.limit
        brought = 0
        self.isExpected = isExpected
    }

    public mutating func hear(_ chunk: [Float], at now: Date = Date()) {
        brought += chunk.count
        if chunk.contains(where: { $0 != 0 }) {
            zeros = 0
            aside = []
            quietSince = now
        } else {
            zeros += chunk.count
            guard !isSilent else { return }
        }
        samples += chunk
    }

    public mutating func hearAside(_ chunk: [Float]) {
        guard isSilent else { return }
        aside += chunk
        if aside.count > 60 * 16_000 { aside.removeFirst(30 * 16_000) }
    }

    /// Somebody is talking, and only the Mac's own microphone hears it. A headset may need two seconds to begin.
    public func needsStandIn(at now: Date = Date()) -> Bool {
        isSilent && now.timeIntervalSince(quietSince) >= (isExpected ? 0.7 : 2) && Self.isTalking(aside)
    }

    /// Goes on with the Mac's own microphone, and with what it heard so far.
    public mutating func standIn() {
        samples += aside
        brought = aside.count
        aside = []
        zeros = 0
    }

    /// The recording ends before that was decided. True when it needed the Mac's own microphone.
    public mutating func close() -> Bool {
        guard isSilent, samples.isEmpty ? aside.contains(where: { $0 != 0 }) : Self.isTalking(aside) else { return false }
        standIn()
        return true
    }

    /// Whether to say "talk now", so long after it was asked for.
    public func isListening(after seconds: TimeInterval) -> Bool {
        if samples.contains(where: { $0 != 0 }) { return true }
        return isExpected && aside.contains { $0 != 0 } || seconds > 2 && !(brought == 0 && aside.isEmpty && samples.isEmpty)
    }

    /// Louder than the room for a fifth of a second. A steady noise is not.
    static func isTalking(_ samples: [Float]) -> Bool {
        let frame = 800
        let levels = stride(from: 0, to: samples.count - frame + 1, by: frame).map { Loudness.rms(samples[$0..<($0 + frame)]) }
        guard levels.count >= 4 else { return false }
        let room = levels.sorted()[levels.count / 10]
        return levels.count { $0 > max(0.001, 4 * room) } >= 4
    }
}
