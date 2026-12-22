import AppKit
import AVFoundation
import GlyphCore
import Observation

/// Runs one dictation from trigger to text.
@MainActor @Observable
final class DictationController {
    enum Phase: Equatable {
        case idle
        case recording
        case recognizing
        case polishing
        /// There was no text field, so the user has to paste. Text that was typed goes straight to idle.
        case copied
        case failed(String)

        var isBusy: Bool { self == .recording || self == .recognizing || self == .polishing }
    }

    private(set) var phase: Phase = .idle
    private(set) var liveText = ""
    private(set) var startedAt = Date()
    private(set) var isLoadingModel = false

    @ObservationIgnored let recorder = AudioRecorder()
    @ObservationIgnored let service: SpeechService
    @ObservationIgnored let store: ModelStore
    @ObservationIgnored private let prefs: Preferences
    @ObservationIgnored var onPhaseChange: ((Phase) -> Void)?
    /// Replaces the microphone in developer runs.
    @ObservationIgnored var simulatedAudio: [Float]?
    /// Receives the result instead of the frontmost app in developer runs.
    @ObservationIgnored var deliverOverride: ((String) -> TextInserter.Outcome)?

    @ObservationIgnored private var receiver: ((String) -> Void)?
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var stopFlag = Flag()
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    /// Parts of a long recording that are already recognized and tidied.
    @ObservationIgnored private var parts: [(raw: String, text: String)] = []
    @ObservationIgnored private var finishedSamples = 0
    /// The newest live text and the samples it covers.
    @ObservationIgnored private var preview: (text: String, from: Int, to: Int)?

    /// macOS runs short of memory.
    @ObservationIgnored private let memoryWarning = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    @ObservationIgnored private var wasWarned = false
    /// How long the models stay after they were last used.
    @ObservationIgnored var idleLimit: TimeInterval = 5 * 60
    @ObservationIgnored private var preloads = 0

    /// Stops by itself after this long.
    @ObservationIgnored var maxDuration: TimeInterval = 600

    init(prefs: Preferences, store: ModelStore) {
        self.prefs = prefs
        self.store = store
        service = SpeechService(store: store)
        memoryWarning.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.freeModels() } }
        memoryWarning.activate()
    }

    // MARK: Commands

    /// Loads models ahead of time so the first dictation is as fast as the rest.
    func preload() {
        if let spec = prefs.engine.spec, !store.isInstalled(spec) { return }
        preloads += 1
        Task {
            try? await service.warmUp(engine: prefs.engine, appleLocale: prefs.appleLocale)
            if prefs.polish, !wasWarned { await service.warmUpPolisher() }
            preloads -= 1
            scheduleUnload()
        }
    }

    func toggle() { phase == .recording ? finish() : start() }

    /// The text goes to `receiver` when there is one, otherwise to wherever the cursor is.
    func start(into receiver: ((String) -> Void)? = nil) {
        guard !phase.isBusy else { return }
        self.receiver = receiver
        if let spec = prefs.engine.spec, !store.isInstalled(spec) {
            fail(L("识别模型还没下载，打开 Glyph 设置下载"))
            return
        }
        session += 1
        let current = session
        liveText = ""
        parts = []
        preview = nil
        finishedSamples = 0
        // Without this, stopping before the microphone is up would type the last dictation again.
        recorder.discard()
        startedAt = Date()
        stopFlag = Flag()
        set(.recording)

        Task {
            do {
                if let simulatedAudio {
                    recorder.startSimulated(session: current, simulatedAudio)
                } else {
                    guard await AVCaptureDevice.requestAccess(for: .audio) else {
                        throw Problem(L("没有麦克风权限，打开 Glyph 设置授权"))
                    }
                    guard current == session, phase == .recording else { return }
                    try await recorder.start(session: current, deviceUID: prefs.microphoneUID)
                    TextInserter.prepare()
                }
                guard current == session, phase == .recording else { await recorder.stop(session: current); return }
                if prefs.sounds { Sounds.start.play() }
                listenTask = Task { await listen(current) }
            } catch {
                if current == session { fail(error.localizedDescription) }
            }
        }
    }

    func finish() {
        guard phase == .recording else { return }
        let current = session
        set(.recognizing)
        stopFlag.raise()
        Task {
            // Let the tail of the last word arrive.
            try? await Task.sleep(for: .milliseconds(150))
            guard current == session else { return }
            await recorder.stop(session: current)
            if prefs.sounds { Sounds.stop.play() }
            await listenTask?.value
            guard current == session else { return }
            do {
                let last = try await recognizeTail()
                guard current == session else { return }
                await deliver(last, session: current)
            } catch {
                if current == session { fail(error.localizedDescription) }
            }
        }
    }

    func cancel() {
        guard phase.isBusy else { return }
        stopAndDiscard()
        set(.idle)
    }

    /// Ends the session without a result. Audio is only kept while it is needed.
    private func stopAndDiscard() {
        let ended = session
        session += 1
        stopFlag.raise()
        Task {
            await recorder.stop(session: ended)
            if session == ended + 1 { recorder.discard() }
        }
    }

    /// Puts the interface into a given state for `--shots`.
    func stage(_ phase: Phase, text: String = "") {
        self.phase = phase
        liveText = text
        startedAt = Date().addingTimeInterval(-7)
    }

    // MARK: Work

    private func recognize(
        _ samples: [Float], onPartial: (@Sendable (String) -> Void)? = nil, stop: Flag? = nil
    ) async throws -> String {
        try await service.transcribe(
            samples, engine: prefs.engine, appleLocale: prefs.appleLocale, vocabulary: prefs.vocabulary,
            onPartial: onPartial, shouldStop: { stop?.isRaised ?? false })
    }

    private func recognizeTail() async throws -> String {
        let tail = recorder.samples(from: finishedSamples)
        // If only silence came after the last preview, that preview is already the answer.
        if let preview, preview.from == finishedSamples {
            let covered = min(preview.to - preview.from, tail.count)
            if Loudness.isQuiet(tail[covered...], comparedTo: tail[..<covered]) { return preview.text }
        }
        return try await recognize(tail)
    }

    private func tidy(_ text: String) async -> String {
        prefs.polish ? TextNormalizer.stripFillers(await service.polish(text)) : text
    }

    /// While the user talks: load models, settle long parts, refresh the live text.
    private func listen(_ current: Int) async {
        isLoadingModel = true
        do {
            try await service.warmUp(engine: prefs.engine, appleLocale: prefs.appleLocale)
        } catch {
            isLoadingModel = false
            if current == session, phase == .recording { fail(error.localizedDescription) }
            return
        }
        isLoadingModel = false
        guard current == session else { return }
        if prefs.polish { Task { await service.warmUpPolisher() } }

        let segmenter = Segmenter()
        var previewed = 0
        while current == session, phase == .recording {
            try? await Task.sleep(for: .milliseconds(80))
            if Date().timeIntervalSince(startedAt) > maxDuration { finish(); return }
            let pending = recorder.samples(from: finishedSamples)

            if let cut = segmenter.cut(in: pending[...]) {
                guard let raw = try? await recognize(Array(pending[..<cut])), current == session else { return }
                let text = await tidy(raw)
                guard current == session else { return }
                parts.append((raw, text))
                finishedSamples += cut
                previewed = 0
                continue
            }
            // Read along. Every pass starts from the last cut, so longer text refreshes less often.
            // Done even when the live text is hidden: if only silence follows, this is the answer.
            let seconds = Double(pending.count) / AudioRecorder.sampleRate
            let step = Int(AudioRecorder.sampleRate * (seconds < 5 ? 0.4 : seconds < 10 ? 0.6 : 1))
            guard pending.count - previewed >= step, phase == .recording else { continue }
            previewed = pending.count
            let grow: @Sendable (String) -> Void = { partial in
                Task { @MainActor [weak self] in
                    guard let self, current == session, phase == .recording else { return }
                    // Words appear as they are decoded; a pass never makes the text shorter midway.
                    let text = live(partial)
                    if text.count > liveText.count { liveText = text }
                }
            }
            guard let text = try? await recognize(pending, onPartial: grow, stop: stopFlag),
                  !stopFlag.isRaised, current == session else { return }
            preview = (text, finishedSamples, finishedSamples + pending.count)
            liveText = live(text)
        }
    }

    private func live(_ tail: String) -> String {
        // The model ends every pass with a full stop. Midway through a sentence that is wrong.
        let open = String(tail.reversed().drop { "。.，,、 ".contains($0) }.reversed())
        return clean(parts.map(\.text) + [open])
    }

    /// What the user has corrected before is corrected here, in the live text and in the result.
    private func clean(_ parts: [String]) -> String {
        let text = TextNormalizer.normalize(Segmenter.join(parts), spacing: prefs.spacing)
        return Corrections.apply(prefs.corrections, to: text, spacing: prefs.spacing)
    }

    private func deliver(_ tail: String, session current: Int) async {
        let raw = Segmenter.join(parts.map(\.raw) + [tail])
        guard !raw.isEmpty else { fail(L("没听到说话")); return }
        liveText = live(tail)
        if prefs.polish { set(.polishing) }
        let last = await tidy(tail)
        guard current == session else { return }
        let text = clean(parts.map(\.text) + [last])
        guard !text.isEmpty else { fail(L("没听到说话")); return }
        recorder.discard()
        liveText = text
        // A word said into Glyph's own text fields belongs to what is being edited there. In the
        // history it would push away the very entry somebody is correcting.
        if receiver != nil || TextInserter.ownEditor == nil {
            prefs.remember(text, raw: TextNormalizer.normalize(raw, spacing: prefs.spacing))
        }
        let outcome: TextInserter.Outcome
        if let receiver {
            receiver(text)
            outcome = .inserted
        } else if let deliverOverride { outcome = deliverOverride(text) } else { outcome = await TextInserter.deliver(text) }
        guard current == session else { return }
        if outcome == .copied {
            set(.copied)
            settle(after: 2)
        } else {
            set(.idle)
        }
    }

    private func fail(_ message: String) {
        stopAndDiscard()
        set(.failed(message))
        settle(after: 2.6)
    }

    private func set(_ new: Phase) {
        let hasEnded = phase.isBusy && !new.isBusy
        phase = new
        onPhaseChange?(new)
        if hasEnded { scheduleUnload() }
    }

    private func settle(after seconds: Double) {
        let shown = phase
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if phase == shown { set(.idle) }
        }
    }

    /// The models take 3 to 4 GB. Loading them again takes about two seconds, while the next
    /// sentence is being spoken. Only on a Mac that is out of memory it can take a lot longer.
    private func scheduleUnload() {
        if wasWarned { freeModels() }
        Task {
            let mark = await service.idleMark
            try? await Task.sleep(for: .seconds(idleLimit))
            if !phase.isBusy { await service.unload(ifIdleSince: mark) }
        }
    }

    /// At once, or as soon as they are no longer in use.
    func freeModels() {
        wasWarned = phase.isBusy || preloads > 0
        guard !wasWarned else { return }
        Task { await service.unload(ifIdleSince: service.idleMark) }
    }
}

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// A flag the inference loop can poll from another thread.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isRaised: Bool { lock.withLock { value } }
    func raise() { lock.withLock { value = true } }
}

@MainActor
enum Sounds {
    static let start = make("Tink"), stop = make("Pop")
    private static func make(_ name: String) -> NSSound {
        let sound = NSSound(named: name) ?? NSSound()
        sound.volume = 0.35
        return sound
    }
}
