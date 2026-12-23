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
    private static let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!

    private let queue = DispatchQueue(label: "glyph.audio", qos: .userInteractive)
    private let lock = NSLock()
    private var samples: [Float] = []
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var deviceUID: String?
    private var feed: Task<Void, Never>?
    private var session = 0
    /// Whether the sound comes from the wireless recorder.
    private var isRemote = false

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
                c.resume(with: Result { try self.startEngine() })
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
                if self.session == session { self.stopEngine() }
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
        stopEngine()
        discard()
        return true
    }

    func discard() { lock.withLock { samples = [] } }

    private func startEngine() throws {
        stopEngine()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let deviceUID, var id = AudioDevices.id(forUID: deviceUID), let unit = input.audioUnit {
            AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: Self.target) else { throw Failure.noInput }

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.append(buffer, converter: converter)
        }
        engine.prepare()
        do { try engine.start() } catch { throw Failure.start(error.localizedDescription) }
        self.engine = engine

        // Plugging in or losing a headset stops the engine. Keep what we have and go on.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in
                // Choosing a specific microphone sends this too, with the engine still running.
                guard let self, let engine = self.engine, !engine.isRunning else { return }
                try? self.startEngine()
            }
        }
    }

    private func stopEngine() {
        isRemote = false
        feed?.cancel()
        feed = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func append(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter) {
        let ratio = Self.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.target, frameCapacity: capacity) else { return }
        var fed = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = fed ? .noDataNow : .haveData
            defer { fed = true }
            return fed ? nil : buffer
        }
        guard out.frameLength > 0, let data = out.floatChannelData?[0] else { return }
        let chunk = Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
        lock.withLock { samples.append(contentsOf: chunk) }
    }

    // MARK: Developer hook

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

enum AudioDevices {
    struct Device: Identifiable, Hashable { let id: String; let name: String }

    static func inputs() -> [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func id(forUID uid: String) -> AudioDeviceID? {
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
