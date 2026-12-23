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
    private var samples: [Float] = []
    private var microphone: Microphone?
    /// Counts the microphones opened and closed, so that nothing late of one gets into the next recording.
    private var turn = 0
    private var deviceUID: String?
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

    var count: Int { lock.withLock { samples.count } }
    func samples(from start: Int, to end: Int? = nil) -> [Float] {
        lock.withLock {
            let stop = min(end ?? samples.count, samples.count)
            return start < stop ? Array(samples[start..<stop]) : []
        }
    }

    /// Starting the hardware takes 100-300 ms, so it happens off the main thread. Sessions are
    /// numbered: a start or stop that arrives late must not touch the recording that came after it.
    func start(session: Int, deviceUID: String?) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                guard self.begin(session) else { return c.resume(throwing: CancellationError()) }
                self.deviceUID = deviceUID
                c.resume(with: Result { try self.openMicrophone() })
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
    func prepend(_ chunk: [Float]) { lock.withLock { samples = chunk + samples } }

    func receive(_ chunk: [Float]) {
        queue.async { if self.isRemote { self.lock.withLock { self.samples += chunk } } }
    }

    /// Keeps what was recorded until `discard()`.
    func stop(session: Int) async {
        await withCheckedContinuation { c in
            queue.async {
                if self.session == session { self.stopFeeding() }
                c.resume()
            }
        }
    }

    /// Puts back what an earlier session recorded.
    func restore(session: Int, _ audio: [Float]) async {
        await withCheckedContinuation { c in
            queue.async {
                if self.begin(session) { self.lock.withLock { self.samples = audio } }
                c.resume()
            }
        }
    }

    private func begin(_ new: Int) -> Bool {
        guard new >= session else { return false }
        session = new
        silentStarts = 0
        stopFeeding()
        discard()
        return true
    }

    func discard() { lock.withLock { samples = [] } }

    private func openMicrophone() throws {
        stopFeeding()
        if failures > 0 { failures -= 1; throw Failure.noInput }
        guard let device = AudioDevices.input(preferring: deviceUID) else { throw Failure.noInput }
        let turn = lock.withLock { self.turn }, isDeaf = deafStarts > 0
        if isDeaf { deafStarts -= 1 }
        let microphone = try Microphone(device) { [weak self] chunk in
            guard let self, !isDeaf else { return }
            lock.withLock { if self.turn == turn { self.samples += chunk } }
        }
        self.microphone = microphone
        watch(microphone, count: count, since: Date())
    }

    /// Headsets come and go while somebody talks. Looks four times a second whether this is still the
    /// microphone to use, the way it was, and whether it brings anything. Keeps what was recorded.
    private func watch(_ microphone: Microphone, count before: Int, since: Date) {
        queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.microphone === microphone else { return }
            let count = count
            if count > before { silentStarts = 0 }
            // A wireless one may take its time. It is allowed more with every try.
            let isSilent = count == before && silentStarts < 3 && Date().timeIntervalSince(since) > 1 + Double(silentStarts)
            if isSilent { silentStarts += 1 }
            if isSilent || AudioDevices.input(preferring: deviceUID) != microphone.device
                || AudioDevices.format(of: microphone.device)?.mSampleRate != microphone.sampleRate { return reopen() }
            watch(microphone, count: count, since: count > before ? Date() : since)
        }
    }

    /// The next microphone may need a moment. Gives it five seconds.
    private func reopen(attempt: Int = 0) {
        if (try? openMicrophone()) != nil { return }
        guard attempt < 16 else { onLost?(session); return }
        isReopening = true
        queue.asyncAfter(deadline: .now() + 0.3) {
            if self.isReopening { self.reopen(attempt: attempt + 1) }
        }
    }

    private func stopFeeding() {
        isRemote = false
        isReopening = false
        feed?.cancel()
        feed = nil
        lock.withLock { turn += 1 }
        microphone?.close()
        microphone = nil
    }

    // MARK: Developer hooks

    /// How often opening a microphone fails from now on.
    private var failures = 0
    /// How often it runs without bringing any sound.
    private var deafStarts = 0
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
                    lock.withLock { samples.append(contentsOf: chunk) }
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

    static func inputs() -> [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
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
