import Foundation

/// Decides what gets into the recording while two microphones are open: the one that counts, and
/// another that listens along as long as the first brings nothing. A wireless one whose other half is
/// switched off looks connected and sends zeros.
public struct Ears: Sendable {
    /// This many zeros in a row, one second, are no pause between words. A real microphone always hears a little.
    static let limit = 16_000
    /// The recording.
    public var samples: [Float] = []
    /// What the other microphone heard since the one that counts went silent, from its first sound on.
    public private(set) var aside: [Float] = []
    /// How much the one that counts has brought, zeros too.
    public private(set) var brought = 0
    /// One that has not brought anything yet counts as silent.
    private var zeros = limit
    private var quietSince = Date()
    private var heardAside = Date()
    /// It was silent the last time as well, so there is less to wait for.
    private var isExpected = false

    public init(at now: Date = Date()) { (quietSince, heardAside) = (now, now) }

    public var isSilent: Bool { zeros >= Self.limit }
    /// How long the one that counts has been silent.
    public func silence(at now: Date = Date()) -> TimeInterval { isSilent ? now.timeIntervalSince(quietSince) : 0 }
    /// How long the other one has been, when it is needed. It may have been unplugged.
    public func silenceAside(at now: Date = Date()) -> TimeInterval { isSilent ? now.timeIntervalSince(heardAside) : 0 }

    /// Another microphone counts from here on.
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

    public mutating func hearAside(_ chunk: [Float], at now: Date = Date()) {
        let isSound = chunk.contains { $0 != 0 }
        if isSound { heardAside = now }
        guard isSilent, isSound || !aside.isEmpty else { return }
        aside += chunk
        if aside.count > 60 * 16_000 { aside.removeFirst(30 * 16_000) }
    }

    /// Another microphone listens along from here on. What the one before it heard stays.
    public mutating func openAside(at now: Date = Date()) { heardAside = now }

    /// Somebody is talking, and only the other microphone hears it. A headset may need two seconds to begin.
    public func needsStandIn(at now: Date = Date()) -> Bool {
        isSilent && now.timeIntervalSince(quietSince) >= (isExpected ? 0.7 : 2) && Self.isTalking(aside)
    }

    /// Goes on with the other microphone, and with what it heard so far. If that is nothing yet, it has
    /// to prove itself like any other.
    public mutating func standIn(at now: Date = Date()) {
        samples += aside
        brought = aside.count
        zeros = aside.isEmpty ? Self.limit : 0
        aside = []
        quietSince = now
        isExpected = false
    }

    /// The recording ends before that was decided. True when it needed the other microphone.
    public mutating func close() -> Bool {
        guard isSilent, samples.isEmpty ? !aside.isEmpty : Self.isTalking(aside) else { return false }
        standIn()
        return true
    }

    /// Whether to say "talk now", so long after it was asked for.
    public func isListening(after seconds: TimeInterval) -> Bool {
        if samples.contains(where: { $0 != 0 }) { return true }
        return isExpected && !aside.isEmpty || seconds > 2 && !(brought == 0 && aside.isEmpty && samples.isEmpty)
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

/// Which microphone to try when the one that counts brings nothing.
public struct Spare: Equatable, Sendable {
    public enum Kind: Int, Sendable { case builtIn, wired, wireless }
    public let id: UInt32
    public let kind: Kind
    public init(id: UInt32, kind: Kind) { (self.id, self.kind) = (id, kind) }

    /// The one built into the Mac first, and wireless ones always last, because opening one lowers the
    /// sound of what is playing. One that was silent the last time comes after the rest.
    public static func next(of all: [Spare], except used: Set<UInt32>, asleep: Set<UInt32>) -> Spare? {
        func rank(_ spare: Spare) -> (Int, Int, Int, UInt32) {
            (spare.kind == .wireless ? 1 : 0, asleep.contains(spare.id) ? 1 : 0, spare.kind.rawValue, spare.id)
        }
        return all.filter { !used.contains($0.id) }.min { rank($0) < rank($1) }
    }

    /// How long the one that counts may be silent before this one is opened. Most only need a moment to begin.
    public func patience(isExpected: Bool) -> TimeInterval { isExpected || kind == .builtIn ? 0 : 1 }
    /// How long this one may be silent before it is the turn of the next.
    public var allowance: TimeInterval { kind == .wireless ? 3 : 1 }
}
