import AVFoundation
import CoreAudio
import GlyphCore

/// Captures the microphone as mono 16 kHz float samples.
final class AudioRecorder: @unchecked Sendable {
    enum Failure: LocalizedError {
        case noInput, start(String), silentRecorder
        var errorDescription: String? {
            switch self {
            case .noInput: L("没有找到可用的麦克风")
            case .start(let why): L("麦克风打不开：\(why)")
            case .silentRecorder: L("录音豆没有传来声音")
            }
        }
    }

    static let sampleRate = 16_000.0
    private let queue = DispatchQueue(label: "glyph.audio", qos: .userInteractive)
    private let lock = NSLock()
    private var ears = Ears()
    /// Microphones are numbered, so that nothing late of one gets into the next recording. These are the
    /// one that counts and the one that listens along. 0 is none.
    private var chosen = 0, spare = 0, opened = 0
    private var microphone: Microphone?
    /// Any other one. Listens along while the one that counts is silent.
    private var other: (microphone: Microphone, spare: Spare)?
    private var deviceUID: String?
    /// The device that should be the one that counts.
    private var target: AudioDeviceID?
    /// Has taken over for the rest of the recording.
    private var standingIn: AudioDeviceID?
    /// Did not open or heard nothing either, so it is the turn of the next.
    private var tried: Set<AudioDeviceID> = []
    /// Brought nothing the last time.
    private var asleep: Set<AudioDeviceID> = []
    private var replaced: (silent: String, other: String)?
    private var feed: Task<Void, Never>?
    private var session = 0
    /// Whether the sound comes from the wireless recorder.
    private var isRemote = false
    /// The microphone went away, and there is no other yet.
    private var isReopening = false
    /// How often it started in this session and then brought nothing.
    private var silentStarts = 0
    /// No microphone came back. Gets the session.
    var onLost: ((Int) -> Void)?

    var count: Int { lock.withLock { ears.samples.count } }
    func samples(from start: Int, to end: Int? = nil) -> [Float] {
        lock.withLock {
            let stop = min(end ?? ears.samples.count, ears.samples.count)
            return start < stop ? Array(ears.samples[start..<stop]) : []
        }
    }
    /// How much the microphone has brought, also when all of it was silence.
    var brought: Int { lock.withLock { ears.brought } }
    /// Whether to say "talk now", so long after it was asked for.
    func isListening(after seconds: TimeInterval) -> Bool { lock.withLock { ears.isListening(after: seconds) } }
    /// The names of the microphone that brought nothing in this recording and of the one used instead.
    var standIn: (silent: String, other: String)? { lock.withLock { replaced } }

    /// Starting the hardware takes 100-300 ms, so it happens off the main thread. Sessions are
    /// numbered: a start or stop that arrives late must not touch the recording that came after it.
    func start(session: Int, deviceUID: String?) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                guard self.begin(session) else { return c.resume(throwing: CancellationError()) }
                self.deviceUID = deviceUID
                c.resume(with: Result { try self.openMicrophone(orOther: true) })
            }
        }
    }

    /// Takes what `receive` brings instead of the microphone, and waits for the first of it.
    func startRemote(session: Int) async throws {
        let isCurrent = await withCheckedContinuation { c in
            queue.async {
                let isCurrent = self.begin(session)
                self.isRemote = isCurrent
                c.resume(returning: isCurrent)
            }
        }
        guard isCurrent else { throw CancellationError() }
        for _ in 0..<200 where count == 0 && queue.sync(execute: { self.isRemote && self.session == session }) {
            try? await Task.sleep(for: .milliseconds(20))
        }
        if count == 0, queue.sync(execute: { self.isRemote && self.session == session }) { throw Failure.silentRecorder }
    }

    /// Puts what came late in front of the rest.
    func prepend(_ chunk: [Float]) { lock.withLock { ears.samples = chunk + ears.samples } }

    func receive(_ chunk: [Float]) {
        queue.async { if self.isRemote { self.lock.withLock { self.ears.samples += chunk } } }
    }

    /// Keeps what was recorded until `discard()`.
    func stop(session: Int) async {
        await withCheckedContinuation { c in
            queue.async {
                if self.session == session {
                    if self.lock.withLock({ self.ears.close() }) { self.noteStandIn() }
                    self.stopFeeding()
                }
                c.resume()
            }
        }
    }

    /// Puts back what an earlier session recorded.
    func restore(session: Int, _ audio: [Float]) async {
        await withCheckedContinuation { c in
            queue.async {
                if self.begin(session) { self.lock.withLock { self.ears.samples = audio } }
                c.resume()
            }
        }
    }

    private func begin(_ new: Int) -> Bool {
        guard new >= session else { return false }
        session = new
        silentStarts = 0
        stopFeeding()
        (standingIn, tried) = (nil, [])
        lock.withLock { (ears, replaced) = (Ears(), nil) }
        return true
    }

    func discard() { lock.withLock { ears.samples = [] } }

    private var wanted: AudioDeviceID? {
        if let standingIn, AudioDevices.format(of: standingIn) != nil { return standingIn }
        return AudioDevices.input(preferring: deviceUID)
    }

    /// With `orOther` another microphone takes over when this one does not open.
    private func openMicrophone(orOther: Bool = false) throws {
        closeMicrophone()
        isReopening = false
        tried = []
        target = wanted
        do {
            if failures > 0 { failures -= 1; throw Failure.noInput }
            guard let target else { throw Failure.noInput }
            let isExpected = asleep.contains(target) && AudioDevices.kind(of: target) != .wireless
            lock.withLock { ears.open(expectingSilence: isExpected) }
            let microphone = try open(target, as: \.chosen)
            self.microphone = microphone
            if asleep.contains(target) { openOther() }
            watch(microphone, brought: 0, since: Date())
        } catch {
            guard orOther, takeOver() else { throw error }
        }
    }

    private func open(_ device: AudioDeviceID, as role: ReferenceWritableKeyPath<AudioRecorder, Int>) throws -> Microphone {
        let number = lock.withLock { opened += 1; self[keyPath: role] = opened; return opened }
        let isSpare = role == \.spare, isDeaf = !isSpare && deafStarts > 0, isMuted = isSpare ? mutedSpares > 0 : self.isMuted
        if isDeaf { deafStarts -= 1 }
        if isSpare, isMuted { mutedSpares -= 1 }
        let voice = isSpare && !isMuted ? otherVoice : nil
        nonisolated(unsafe) var position = 0
        return try Microphone(device) { [weak self] chunk in
            guard let self, !isDeaf else { return }
            var chunk = isMuted ? [Float](repeating: 0, count: chunk.count) : chunk
            if let voice {
                chunk = chunk.indices.map { position + $0 < voice.count ? voice[position + $0] : 0.0001 }
                position += chunk.count
            }
            lock.withLock {
                if number == self.chosen { self.ears.hear(chunk) } else if number == self.spare { self.ears.hearAside(chunk) }
            }
        }
    }

    /// Headsets come and go while somebody talks. Looks four times a second whether this is still the
    /// microphone to use, the way it was, and whether it brings anything. Keeps what was recorded.
    private func watch(_ microphone: Microphone, brought before: Int, since: Date) {
        queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.microphone === microphone else { return }
            // Opening another one takes a while, in which this one may begin.
            let now = Date()
            let (brought, isSilent, needsStandIn) = lock.withLock { (self.ears.brought, self.ears.isSilent, self.ears.needsStandIn()) }
            if !isSilent {
                closeOther()
                tried = []
                asleep.remove(microphone.device)
            } else if needsStandIn, takeOver() { return } else { openOther() }
            if brought > before { silentStarts = 0 }
            // A wireless one may take its time. It is allowed more with every try.
            let isDead = brought == before && silentStarts < 3 && now.timeIntervalSince(since) > 1 + Double(silentStarts)
            if isDead { silentStarts += 1 }
            if isDead || wanted != microphone.device || AudioDevices.format(of: microphone.device)?.mSampleRate != microphone.sampleRate { return reopen() }
            watch(microphone, brought: brought, since: brought > before ? now : since)
        }
    }

    /// The next microphone may need a moment. Gives it five seconds, and any other a chance after one.
    private func reopen(attempt: Int = 0) {
        if (try? openMicrophone(orOther: attempt >= 4)) != nil { return }
        guard attempt < 16 else { onLost?(session); return }
        isReopening = true
        queue.asyncAfter(deadline: .now() + 0.3) {
            if self.isReopening { self.reopen(attempt: attempt + 1) }
        }
    }

    /// Another microphone listens along. Nothing of it is used unless it has to take over. When it hears
    /// nothing either, the next one gets its turn.
    @discardableResult
    private func openOther(atOnce: Bool = false) -> Bool {
        func next() -> Spare? {
            let used = tried.union([target, other?.spare.id].compactMap { $0 })
            return Spare.next(of: AudioDevices.spares, except: used, asleep: asleep)
        }
        let (silence, silenceAside, hasHeard, before) = lock.withLock { (ears.silence(), ears.silenceAside(), !ears.aside.isEmpty, spare) }
        if let other, silenceAside <= other.spare.allowance {
            if hasHeard { asleep.remove(other.spare.id) }
            return true
        }
        guard failures == 0 else { return false }
        let isExpected = target.map(asleep.contains) ?? true
        while let candidate = next(), atOnce || silence >= candidate.patience(isExpected: isExpected) {
            if let microphone = try? open(candidate.id, as: \.spare) {
                if let other {
                    tried.insert(other.spare.id)
                    asleep.insert(other.spare.id)
                    other.microphone.close()
                }
                other = (microphone, candidate)
                lock.withLock { ears.openAside() }
                return true
            }
            tried.insert(candidate.id)
            lock.withLock { spare = before }
        }
        return other != nil
    }

    private func takeOver() -> Bool {
        guard openOther(atOnce: true), let next = other?.microphone else { return false }
        noteStandIn()
        closeMicrophone()
        lock.withLock {
            ears.standIn()
            (chosen, spare) = (spare, 0)
        }
        (microphone, other) = (next, nil)
        target = next.device
        standingIn = next.device
        silentStarts = 0
        watch(next, brought: 0, since: Date())
        return true
    }

    private func noteStandIn() {
        guard let target, let device = other?.microphone.device else { return }
        asleep.insert(target)
        let names = (AudioDevices.name(of: target), AudioDevices.name(of: device))
        lock.withLock {
            let silent = replaced?.silent ?? names.0
            replaced = silent == names.1 ? nil : (silent, names.1)  // the first one came back
        }
    }

    private func closeMicrophone() {
        lock.withLock { chosen = 0 }
        microphone?.close()
        microphone = nil
    }

    private func closeOther() {
        lock.withLock { spare = 0 }
        other?.microphone.close()
        other = nil
    }

    private func stopFeeding() {
        isRemote = false
        isReopening = false
        feed?.cancel()
        feed = nil
        closeMicrophone()
        closeOther()
    }

    // MARK: Developer hooks

    /// How often opening a microphone fails from now on.
    private var failures = 0
    /// How often it runs without bringing any sound.
    private var deafStarts = 0
    /// The chosen microphone brings zeros, so do the first of the others, and the next one hears this.
    private var isMuted = false, mutedSpares = 0, otherVoice: [Float]?
    func pretend(isMuted: Bool, deafStarts: Int = 0, mutedSpares: Int = 0, otherVoice: [Float]?) {
        queue.sync { (self.isMuted, self.deafStarts, self.mutedSpares, self.otherVoice) = (isMuted, deafStarts, mutedSpares, otherVoice) }
    }
    /// As if the headset was unplugged and the next microphone was not ready.
    func loseMicrophone(failures: Int = 0, deafStarts: Int = 0) {
        queue.async { [self] in
            (self.failures, self.deafStarts) = (failures, deafStarts)
            microphone?.close()
            reopen()
        }
    }

    /// Feeds a file at real-time speed instead of the microphone. Used by `--simulate`.
    func startSimulated(session: Int, _ audio: [Float]) {
        queue.async { [self] in
            guard begin(session) else { return }
            feed = Task.detached { [self] in
                for start in stride(from: 0, to: audio.count, by: 1600) {
                    if Task.isCancelled { return }
                    let chunk = audio[start..<min(start + 1600, audio.count)]
                    lock.withLock { ears.samples.append(contentsOf: chunk) }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
    }
}

/// One microphone, straight from Core Audio. AVAudioEngine always begins with the system's choice, and
/// being told to use another one while it still sets itself up damages its memory.
private final class Microphone {
    let device: AudioDeviceID
    let sampleRate: Double
    private var proc: AudioDeviceIOProcID?

    /// `receive` gets mono 16 kHz pieces, on a thread of its own.
    init(_ device: AudioDeviceID, receive: @escaping @Sendable ([Float]) -> Void) throws {
        self.device = device
        sampleRate = AudioDevices.format(of: device)?.mSampleRate ?? 0
        guard sampleRate > 0,
              let source = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let target = AVAudioFormat(standardFormatWithSampleRate: AudioRecorder.sampleRate, channels: 1),
              let converter = AVAudioConverter(from: source, to: target) else { throw AudioRecorder.Failure.noInput }
        let ratio = target.sampleRate / source.sampleRate

        func check(_ status: OSStatus) throws {
            guard status != noErr else { return }
            close()
            throw AudioRecorder.Failure.start(NSError(domain: NSOSStatusErrorDomain, code: Int(status)).localizedDescription)
        }
        let queue = DispatchQueue(label: "glyph.microphone", qos: .userInteractive)
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, input, _, _, _ in
            let streams = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let stream = streams.first(where: { $0.mData != nil && $0.mNumberChannels > 0 }) else { return }
            // Core Audio brings 32 bit floats, channel by channel. The first one is enough.
            let channels = Int(stream.mNumberChannels), frames = Int(stream.mDataByteSize) / 4 / channels
            let data = stream.mData!.assumingMemoryBound(to: Float.self)
            guard frames > 0, let piece = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(frames)),
                  let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(frames) * ratio) + 32) else { return }
            piece.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { piece.floatChannelData![0][i] = data[i * channels] }
            var fed = false
            converter.convert(to: out, error: nil) { _, status in
                status.pointee = fed ? .noDataNow : .haveData
                defer { fed = true }
                return fed ? nil : piece
            }
            if out.frameLength > 0 { receive(Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))) }
        })
        try check(AudioDeviceStart(device, proc))
    }

    func close() {
        guard let proc else { return }
        AudioDeviceStop(device, proc)
        AudioDeviceDestroyIOProcID(device, proc)
        self.proc = nil
    }
    deinit { close() }
}

enum AudioDevices {
    struct Device: Identifiable, Hashable { let id: String; let name: String }

    /// The ones that are really there. Meeting apps bring devices that hear nothing, and an iPhone
    /// nearby is listed without being connected. Who wants those chooses them in the system.
    static func inputs(keeping chosen: String? = nil) -> [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
            .filter { $0.uniqueID == chosen || !elsewhere.contains(UInt32(bitPattern: $0.transportType)) }
            .map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    // macOS calls an iPhone wired without a cable, too.
    private static let elsewhere = [kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
                                    kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless]

    /// All that can stand in for one that brings nothing.
    static var spares: [Spare] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var all = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &all) == noErr else { return [] }
        return all.filter { (format(of: $0)?.mSampleRate ?? 0) > 0 && !elsewhere.contains(transport(of: $0)) }.map { Spare(id: $0, kind: kind(of: $0)) }
    }

    static func kind(of device: AudioDeviceID) -> Spare.Kind {
        switch transport(of: device) {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .wireless
        default: .wired
        }
    }

    private static func transport(of device: AudioDeviceID) -> UInt32 { get(device, kAudioDevicePropertyTransportType, UInt32(0)) ?? 0 }

    static func name(of device: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let name else { return "" }
        return name.takeRetainedValue() as String
    }

    /// The one with this id if it is connected, otherwise the one the system uses.
    static func input(preferring uid: String?) -> AudioDeviceID? {
        if let uid, let device = id(forUID: uid) { return device }
        return get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0)).flatMap { $0 == 0 ? nil : $0 }
    }

    static func format(of device: AudioDeviceID) -> AudioStreamBasicDescription? {
        get(device, kAudioDevicePropertyStreamFormat, AudioStreamBasicDescription(), scope: kAudioObjectPropertyScopeInput)
    }

    private static func get<T: BitwiseCopyable>(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ empty: T, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value = empty, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func id(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) {
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr && device != 0 ? device : nil
    }
}
