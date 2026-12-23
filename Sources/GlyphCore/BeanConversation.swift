import Foundation

/// One connection to the recorder: what to say to it, and what its answers mean.
///
/// It only listens in. Recordings are started with the button on the recorder and stay on it;
/// nothing here deletes one.
public final class BeanConversation {
    public enum Event: Equatable {
        case info(Bean.Info)
        /// It talks only to its owner, and that is not this Mac.
        case needsOwner
        /// Somebody has to press the button of the case, to agree to `claim`.
        case waitsForButton
        case ready
        /// It has no owner any more.
        case released
        case started
        case sound([Data])
        /// What was said before the first `sound`.
        case beginning([Data])
        /// The button was pressed again. The last words are still on their way.
        case stopping
        case ended
    }
    enum Stage { case greeting, sharingKeys, proving, asking, stranger, claiming, ready, releasing }

    private(set) var stage = Stage.greeting
    public private(set) var ownership: Bean.Ownership?
    /// Whether it is recording something that began during this connection.
    public private(set) var isRecording = false
    /// Off while nobody wants to know what is said.
    public var isListening = true
    public private(set) var sound: Bean.Sound?

    /// Every frame as it arrives, for the log.
    public var onFrame: ((Bean.Frame) -> Void)?

    private let send: (Data) -> Void
    private var assembler = Bean.Assembler()
    private let handshake = Bean.Handshake()
    private var claiming: Bean.Claim?
    private var sessionKey = Data()
    /// The newest recording, and how much of its beginning was not sent.
    private var newest: (recording: UInt32, unsent: UInt32)?
    private var beginning: (sound: Bean.Sound?, packets: [Data], count: Int, isDone: Bool)?

    public init(ownership: Bean.Ownership?, send: @escaping (Data) -> Void) {
        self.ownership = ownership
        self.send = send
    }

    public func begin() { send(Bean.askInfo) }

    /// Makes this Mac the owner. Only for a recorder that has none.
    public func claim() {
        guard stage == .stranger else { return }
        let claim = Bean.Claim()
        claiming = claim
        stage = .claiming
        send(claim.request)
    }

    /// Gives it up, so that another account can have it. The recorder may erase what is on it.
    public func release() {
        guard stage == .ready, ownership != nil else { return }
        stage = .releasing
        send(Bean.release)
    }

    /// The live sound starts about half a second into a recording. This asks for what came before,
    /// once the recording has ended. The recorder then sends all of it, at a little more than the
    /// speed it was spoken at, and nothing stops it, so do this only when it matters.
    /// Returns false when there is nothing to ask for.
    public func fetchBeginning() -> Bool {
        // Only a request that was never answered may be repeated.
        guard stage == .ready, !isRecording, beginning?.sound == nil, let newest, newest.unsent > 0 else { return false }
        beginning = (nil, [], Int(newest.unsent), false)
        send(Bean.fetch(newest.recording))
        return true
    }

    public func stopRecording() {
        if isRecording { send(Bean.stopRecording) }
    }

    public func receive(_ data: Data) throws -> [Event] {
        try assembler.add(data).flatMap(events)
    }

    private func events(for frame: Bean.Frame) throws -> [Event] {
        onFrame?(frame)
        // Some answers come as 1A, some as 1B.
        switch (frame.type == 0x1B ? 0x1A : frame.type, frame.id) {
        case (0x01, 0x01):
            guard let info = Bean.Info(frame) else { throw Bean.Failure.malformed }
            if stage == .greeting {
                stage = .sharingKeys
                send(handshake.request)
            }
            return [.info(info)]

        case (0x2E, 0x01) where stage == .sharingKeys:
            sessionKey = try handshake.sessionKey(from: frame)
            if var known = ownership {
                let proof = try known.proof()
                ownership = known
                stage = .proving
                send(proof)
            } else {
                stage = .asking
                send(Bean.askRecordings)
            }
            return []

        case (0x0B, 0x8B) where stage == .proving:
            return [frame.body == [0] ? become(.ready, .ready) : become(.stranger, .needsOwner)]

        case (0x1A, 0x0E) where stage == .asking:
            // A list, or one byte that says no.
            return [frame.body.count > 1 ? become(.ready, .ready) : become(.stranger, .needsOwner)]

        case (0x0B, 0x87) where stage == .claiming:
            return [frame.body == [0xFF] ? become(.stranger, .needsOwner) : .waitsForButton]

        case (0x0B, 0x87) where stage == .releasing:
            guard frame.body.isEmpty else { return [become(.ready, .ready)] }
            ownership = nil
            return [become(.stranger, .released)]

        case (0x0B, 0x88) where stage == .claiming:
            ownership = try claiming?.ownership(from: frame)
            claiming = nil
            return [become(.ready, .ready)]

        case (0x1A, 0x06) where stage == .ready:
            guard let recording = frame.number(at: 0) else { throw Bean.Failure.malformed }
            isRecording = true
            isListening = true
            sound = nil
            newest = (recording, 0)
            send(Bean.listen(to: recording))
            return [.started]

        case (0x1A, 0x07) where beginning != nil || isRecording && sound == nil:
            let new = try Bean.Sound(head: frame, sessionKey: sessionKey)
            if new.isLive {
                if isRecording, sound == nil { sound = new }
            } else if beginning?.sound == nil {
                beginning?.sound = new
            }
            return []

        case (0x1A, 0x08), (0x1A, 0x12):
            return try heard(frame)

        case (0x18, 0x82) where isRecording && frame.body.first == 0:
            isRecording = false
            return [.stopping]

        case (0x1A, 0x0A) where beginning?.sound != nil && (sound == nil || frame.number(at: 5) == beginning?.sound?.recording):
            defer { beginning = nil }
            return beginning!.isDone ? [] : [.beginning(beginning!.packets)]

        case (0x1A, 0x0A) where sound != nil:
            isRecording = false
            sound = nil
            return [.ended]

        default:
            return []
        }
    }

    private func heard(_ frame: Bean.Frame) throws -> [Event] {
        let isMixed = sound != nil && beginning != nil
        var events: [Event] = []
        if let packets = try sound?.packets(in: frame, isMixed: isMixed), !packets.isEmpty {
            if newest?.unsent == 0 { newest?.unsent = sound?.firstPacket ?? 0 }
            if isListening { events.append(.sound(packets)) }
        }
        if let old = beginning, !old.isDone, let packets = try beginning?.sound?.packets(in: frame, isMixed: isMixed) {
            beginning!.packets += packets
            if beginning!.packets.count >= old.count {
                beginning!.isDone = true
                events.append(.beginning(Array(beginning!.packets.prefix(old.count))))
            }
        }
        return events
    }

    private func become(_ stage: Stage, _ event: Event) -> Event {
        self.stage = stage
        return event
    }
}
