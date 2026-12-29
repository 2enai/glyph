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
        /// Something else to know.
        case notice(String)

        var isBusy: Bool { self == .recording || self == .recognizing || self == .polishing }
    }

    private(set) var phase: Phase = .idle
    private(set) var liveText = ""
    private(set) var startedAt = Date()

    @ObservationIgnored let recorder = AudioRecorder()
    @ObservationIgnored let service: SpeechService
    @ObservationIgnored let store: ModelStore
    @ObservationIgnored private let prefs: Preferences
    @ObservationIgnored var onPhaseChange: ((Phase) -> Void)?
    /// What the keys do has changed: `isNextWaiting` or `isCancellable`.
    @ObservationIgnored var onKeysChange: (() -> Void)?
    /// Replaces the microphone in developer runs.
    @ObservationIgnored var simulatedAudio: [Float]?
    /// Receives the result instead of the frontmost app in developer runs.
    @ObservationIgnored var deliverOverride: ((String) -> TextInserter.Outcome)?

    /// How much of a missing model has been downloaded, while that goes on.
    @ObservationIgnored var modelProgress: () -> Double? = { nil }

    @ObservationIgnored private var receiver: ((String) -> Void)?
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var stopFlag = Flag()
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    /// Parts of a long recording that are already recognized and tidied.
    @ObservationIgnored private var parts: [(raw: String, text: String)] = []
    @ObservationIgnored private var finishedSamples = 0
    /// The first words after the last cut, the way they were written in context.
    @ObservationIgnored private var opening = ""
    /// Where the first of them ended.
    @ObservationIgnored private var firstCut = 0
    @ObservationIgnored private var isRemote = false
    /// Brings what the wireless recorder heard before its first sound arrived.
    @ObservationIgnored var fetchBeginning: () async -> [Float] = { [] }
    /// The newest live text and the samples it covers.
    @ObservationIgnored private var preview: (text: String, from: Int, to: Int)?
    /// How far the pass hears that is running now.
    @ObservationIgnored private var hearing = 0
    /// Between two looks at the recording.
    @ObservationIgnored private var nap: Task<Void?, Never>?

    /// What was said in a dictation that was cancelled or went wrong. Only in memory, and not for long.
    struct Unfinished {
        var samples: [Float]
        var parts: [(raw: String, text: String)]
        var preview: (text: String, from: Int, to: Int)?
        var text: String
        /// How much would be lost, in words. People say about four a second.
        var weight: Int { max(TextNormalizer.wordCount(text), samples.count / 4_000) }
    }
    @ObservationIgnored private var isDelivering = false
    /// The silent microphone the user has been told about.
    @ObservationIgnored private var mentioned: String?
    /// The shortcut was pressed while the last text was still on its way.
    @ObservationIgnored private(set) var isNextWaiting = false
    /// Whether Esc would do anything. Otherwise it belongs to the app in front.
    var isCancellable: Bool { phase.isBusy && !isDelivering }
    @ObservationIgnored private var recovered = 0
    /// What `recover` is putting back into the recorder.
    @ObservationIgnored private var restoring: [Float]?
    @ObservationIgnored private(set) var unfinished: Unfinished?
    @ObservationIgnored private var unfinishedCount = 0
    @ObservationIgnored var unfinishedLimit: TimeInterval = 5 * 60

    /// macOS runs short of memory.
    @ObservationIgnored private let memoryWarning = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    @ObservationIgnored private var wasWarned = false
    /// How long the models stay after they were last used.
    @ObservationIgnored var idleLimit: TimeInterval = 5 * 60
    @ObservationIgnored private var preloads = 0
    /// Nobody touches the keyboard while talking, and the screen would go dark and lock.
    @ObservationIgnored private var awake: NSObjectProtocol?

    /// Stops by itself after this long.
    @ObservationIgnored var maxDuration: TimeInterval = 600

    init(prefs: Preferences, store: ModelStore) {
        self.prefs = prefs
        self.store = store
        service = SpeechService(store: store)
        memoryWarning.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.freeModels() } }
        memoryWarning.activate()
        recorder.onLost = { [weak self] lost in
            Task { @MainActor in if let self, lost == self.session { self.finish() } }
        }
    }

    private var usableEngine: EngineChoice? { prefs.engine.usable(store.isInstalled) }
    private var engine: EngineChoice { usableEngine ?? prefs.engine }

    // MARK: Commands

    /// Loads models ahead of time so the first dictation is as fast as the rest.
    func preload() {
        guard usableEngine != nil else { return }
        preloads += 1
        Task {
            try? await service.warmUp(engine: engine, appleLocale: prefs.appleLocale)
            if prefs.polish, !wasWarned { await service.warmUpPolisher() }
            preloads -= 1
            scheduleUnload()
        }
    }

    /// Nothing is lost when Glyph quits now.
    var isSettled: Bool { phase == .idle && !isNextWaiting && unfinished == nil && !TextInserter.isLending() }

    func toggle() { phase == .recording || isNextWaiting ? finish() : start() }

    /// The text goes to `receiver` when there is one, otherwise to wherever the cursor is.
    /// With `isRemote` the sound comes from the wireless recorder.
    func start(into receiver: ((String) -> Void)? = nil, isRemote: Bool = false) {
        guard !phase.isBusy else {
            // Begins when the last text is in place. The sound says when to talk.
            if phase != .recording, receiver == nil, !isRemote { wait(true) }
            return
        }
        self.receiver = receiver
        self.isRemote = isRemote
        guard hasModel() else { return }
        session += 1
        let current = session
        liveText = ""
        parts = []
        preview = nil
        opening = ""
        finishedSamples = 0
        hearing = 0
        // Without this, stopping before the microphone is up would type the last dictation again.
        recorder.discard()
        startedAt = Date()
        stopFlag = Flag()
        set(.recording)
        // The microphone takes a moment as well.
        Task { try? await service.warmUp(engine: engine, appleLocale: prefs.appleLocale) }
        Task {
            try? await Task.sleep(for: .seconds(maxDuration))
            if current == session { finish() }
        }

        Task {
            do {
                if let simulatedAudio {
                    recorder.startSimulated(session: current, simulatedAudio)
                } else if isRemote {
                    TextInserter.prepare()
                    try await recorder.startRemote(session: current)
                } else {
                    guard await AVCaptureDevice.requestAccess(for: .audio) else {
                        throw Problem(L("没有麦克风权限，打开 Glyph 设置授权"))
                    }
                    guard current == session, phase == .recording else { return }
                    try await recorder.start(session: current, deviceUID: prefs.microphoneUID)
                    TextInserter.prepare()
                }
                guard current == session, phase == .recording else { await recorder.stop(session: current); return }
                listenTask = Task { await listen(current) }
                if prefs.sounds, await hears(current) { Sounds.start.play() }
            } catch {
                if current == session { fail(error.localizedDescription) }
            }
        }
    }

    /// The sound says "talk now". A wireless headset takes a moment before it brings anything, and may
    /// begin with zeros. One that is muted brings nothing else.
    private func hears(_ current: Int) async -> Bool {
        let asked = Date()
        while !recorder.isListening(after: Date().timeIntervalSince(asked)) {
            try? await Task.sleep(for: .milliseconds(20))
            guard current == session, phase == .recording else { return false }
        }
        return true
    }

    private func hasModel() -> Bool {
        guard usableEngine == nil else { return true }
        fail(modelProgress().map(Self.downloading) ?? L("识别模型还没下载，打开 Glyph 设置下载"))
        return false
    }

    static func downloading(_ progress: Double) -> String {
        L("识别模型正在下载，已完成 \(progress.formatted(.percent.precision(.fractionLength(0))))")
    }

    private func wait(_ value: Bool) {
        guard isNextWaiting != value else { return }
        isNextWaiting = value
        onKeysChange?()
    }

    func finish() {
        // Let go of the key before it even began.
        wait(false)
        guard phase == .recording else { return }
        let current = session
        set(.recognizing)
        if !isHearingTheEnd { stopFlag.raise() }
        nap?.cancel()
        Task {
            if !Loudness.hasGoneQuiet(recorder.samples(from: finishedSamples)) {
                // Let the tail of the last word arrive.
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard current == session else { return }
            await recorder.stop(session: current)
            if prefs.sounds { Sounds.stop.play() }
            await listenTask?.value
            guard current == session else { return }
            if isRemote { await addBeginning(current) }
            guard current == session else { return }
            await conclude(current)
        }
    }

    /// The last word is in the pass that is running, so what comes out of it is the answer. Starting
    /// over would only take longer.
    private var isHearingTheEnd: Bool {
        let audio = recorder.samples(from: finishedSamples), heard = min(hearing - finishedSamples, audio.count)
        return heard > 0 && Loudness.hasGoneQuiet(audio) && Loudness.isQuiet(audio[heard...], comparedTo: audio[..<heard])
    }

    /// Whoever talks as soon as the button is down is half a word ahead of the wireless recorder.
    /// Waiting for that half is worth it only then.
    private func addBeginning(_ current: Int) async {
        guard Loudness.beginsMidway(recorder.samples(from: 0)) else { return }
        let beginning = await fetchBeginning()
        guard current == session, !beginning.isEmpty else { return }
        recorder.prepend(beginning)
        if parts.isEmpty {
            preview = nil
            return
        }
        finishedSamples += beginning.count
        preview = preview.map { ($0.text, $0.from + beginning.count, $0.to + beginning.count) }
        guard let raw = try? await recognize(recorder.samples(from: 0, to: firstCut + beginning.count)), current == session else { return }
        let text = await tidy(raw)
        if current == session { parts[0] = (raw, text) }
    }

    private func conclude(_ current: Int) async {
        do {
            let last = try await recognizeTail()
            guard current == session else { return }
            await deliver(last, session: current)
        } catch {
            guard current == session else { return }
            keepUnfinished()
            fail(error.localizedDescription)
        }
    }

    /// The last start was not meant. The dictation before it may still be on its way.
    func takeBack() { phase == .recording ? cancel() : wait(false) }

    func cancel() {
        // The text is on its way to the app already.
        wait(false)
        guard isCancellable else { return }
        keepUnfinished()
        stopAndDiscard()
        set(.idle)
    }

    /// Esc is easily pressed by mistake, and a minute of talking would be gone.
    private func keepUnfinished() {
        let samples = restoring ?? recorder.samples(from: finishedSamples)
        restoring = nil
        // A cough or a click of the keyboard is not worth a line in the menu.
        let last = preview.flatMap { $0.from == finishedSamples ? ($0.text, 0, $0.to - $0.from) : nil }
        let unheard = Array(samples.dropFirst(last?.2 ?? 0))
        guard !TextNormalizer.stripFillers(liveText).isEmpty || unheard.count >= 16_000 && Loudness.containsSpeech(unheard, frames: 10) else { return }
        let new = Unfinished(samples: samples, parts: parts, preview: last, text: liveText)
        // A few words and Esc again must not push out the minute from before.
        if let unfinished, new.weight < 20, unfinished.weight > 3 * new.weight { return }
        unfinished = new
        unfinishedCount += 1
        let this = unfinishedCount
        Task {
            try? await Task.sleep(for: .seconds(unfinishedLimit))
            if this == unfinishedCount { unfinished = nil }
        }
    }

    /// Goes on as if the dictation had been finished instead.
    func recover() {
        guard !phase.isBusy, let unfinished, hasModel() else { return }
        self.unfinished = nil
        session += 1
        let current = session
        receiver = nil
        isRemote = false
        parts = unfinished.parts
        preview = unfinished.preview
        opening = ""
        finishedSamples = 0
        liveText = unfinished.text
        restoring = unfinished.samples
        recovered = current
        set(.recognizing)
        TextInserter.prepare()
        Task {
            await recorder.restore(session: current, unfinished.samples)
            guard current == session else { return }
            restoring = nil
            await conclude(current)
        }
    }

    /// Ends the session without a result.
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
    func stage(_ phase: Phase, text: String = "", cancelled: String? = nil) {
        self.phase = phase
        unfinished = cancelled.map { Unfinished(samples: [], parts: [], text: $0) }
        liveText = text
        startedAt = Date().addingTimeInterval(-7)
    }

    // MARK: Work

    private func recognize(
        _ samples: [Float], onPartial: (@Sendable (String) -> Void)? = nil, stop: Flag? = nil
    ) async throws -> String {
        try await service.transcribe(
            samples, engine: engine, appleLocale: prefs.appleLocale, vocabulary: prefs.vocabulary,
            onPartial: onPartial, shouldStop: { stop?.isRaised ?? false })
    }

    private func recognizeTail() async throws -> String {
        let tail = recorder.samples(from: finishedSamples)
        if let known = settled(tail, upTo: tail.count) { return known }
        return Segmenter.continuing(try await recognize(tail), like: opening)
    }

    /// The last preview, if only silence lies between its end and `end`. Then it is the answer.
    /// While somebody is still talking, it must have heard the silence begin as well: the end of the
    /// last word may be soft, and so may the words that follow.
    private func settled(_ audio: [Float], upTo end: Int, whileTalking: Bool = false) -> String? {
        guard let preview, preview.from == finishedSamples else { return nil }
        let covered = min(preview.to - preview.from, audio.count)
        if whileTalking, !Loudness.hasGoneQuiet(Array(audio[..<covered])) { return nil }
        let silence = audio[min(covered, end)..<max(covered, end)]
        return Loudness.isQuiet(silence, comparedTo: audio[..<min(covered, end)], strictly: whileTalking) ? preview.text : nil
    }

    private func tidy(_ text: String) async -> String {
        prefs.polish ? await service.tidy(text) : text
    }

    /// While the user talks: load models, settle long parts, refresh the live text.
    private func listen(_ current: Int) async {
        do {
            try await service.warmUp(engine: engine, appleLocale: prefs.appleLocale)
        } catch {
            if current == session, phase == .recording {
                keepUnfinished()
                fail(error.localizedDescription)
            }
            return
        }
        guard current == session else { return }
        if prefs.polish { Task { await service.warmUpPolisher() } }

        let segmenter = Segmenter()
        /// A pause where the recording may be cut, and what was said before it.
        var pause: (at: Int, text: String)?
        /// The last one where the sentence went on.
        var passedOver: (at: Int, text: String)?
        var previewed = 0
        var tidied = ""
        while current == session, phase == .recording {
            let nap = Task { try? await Task.sleep(for: .milliseconds(80)) }
            self.nap = nap
            await nap.value
            guard phase == .recording else { return }
            let pending = recorder.samples(from: finishedSamples)

            // What it heard since then tells whether a sentence ended at the pause. That is the better
            // place to cut. From 18 seconds on, any pause will do.
            let isLong = pending.count >= 18 * 16_000
            if let open = pause ?? (isLong ? passedOver : nil), let preview, preview.from == finishedSamples, preview.to > finishedSamples + open.at {
                let seam = Segmenter.seam(after: open.text, in: preview.text)
                let isClear = seam.map { TextNormalizer.wordCount($0.after) >= 3 } ?? false
                // It may have changed its mind about the words before the pause.
                let isLost = seam == nil && preview.to > finishedSamples + open.at + 5 * 16_000
                if isLost || isClear && (isLong || seam!.isSentenceEnd) {
                    (pause, passedOver) = (nil, nil)
                    await cutOff(open.at, as: isLost ? open.text : seam!.before, current)
                    guard current == session else { return }
                    opening = isLost ? "" : seam!.after
                    if !isLost { self.preview = (seam!.after, finishedSamples, preview.to) }
                    previewed = isLost ? 0 : preview.to - finishedSamples
                    continue
                }
                if isClear { (pause, passedOver) = (nil, open) }
            }
            if pause == nil, let cut = segmenter.cut(in: pending[...]), abs(cut - (passedOver?.at ?? -16_000)) > 8_000 {
                var known = settled(pending, upTo: cut, whileTalking: true)
                if known == nil { known = try? await recognize(Array(pending[..<cut]), stop: stopFlag) }
                guard let known, !stopFlag.isRaised, current == session else { return }
                let text = Segmenter.continuing(known, like: opening)
                if TextNormalizer.wordCount(text) > 0 { pause = (cut, text) } else {
                    // Nobody has said anything yet.
                    await cutOff(cut, as: "", current)
                    previewed = 0
                }
                continue
            }
            // Somebody stopped talking. Read the last words at once and tidy them, so that the text is
            // ready when the key is pressed. Reading them once more would only say the same.
            let isPause = Loudness.hasGoneQuiet(pending), known = settled(pending, upTo: pending.count)
            if isPause, let known, known != tidied {
                tidied = known
                _ = await tidy(Segmenter.join(parts.map(\.raw) + [known]))
                continue
            }
            if settled(pending, upTo: pending.count, whileTalking: true) != nil {
                previewed = pending.count
                continue
            }
            // Read along. Every pass starts from the last cut, so longer text refreshes less often.
            // Done even when the live text is hidden: if only silence follows, this is the answer.
            let seconds = Double(pending.count) / AudioRecorder.sampleRate
            let step = Int(AudioRecorder.sampleRate * (seconds < 5 ? 0.4 : seconds < 10 ? 0.6 : 1))
            guard pending.count - previewed >= step || isPause && known == nil else { continue }
            previewed = pending.count
            let grow: @Sendable (String) -> Void = { partial in
                Task { @MainActor [weak self] in
                    guard let self, current == session, phase == .recording else { return }
                    // Words appear as they are decoded; a pass never makes the text shorter midway.
                    let text = live(partial)
                    if text.count > liveText.count { liveText = text }
                }
            }
            hearing = finishedSamples + pending.count
            defer { hearing = 0 }
            guard let heard = try? await recognize(pending, onPartial: grow, stop: stopFlag),
                  !stopFlag.isRaised, current == session else { return }
            let text = Segmenter.continuing(heard, like: opening)
            preview = (text, finishedSamples, finishedSamples + pending.count)
            liveText = live(text)
            // Sentences that are complete hardly change any more. Tidy them now, not at the end.
            let complete = PolishGate.sentences(text).dropLast().joined()
            if !complete.isEmpty, complete != tidied {
                tidied = complete
                _ = await tidy(Segmenter.join(parts.map(\.raw) + [complete]))
            }
        }
    }

    /// What was said up to `cut` is done.
    private func cutOff(_ cut: Int, as raw: String, _ current: Int) async {
        let text = await tidy(raw)
        guard current == session else { return }
        if parts.isEmpty { firstCut = cut }
        parts.append((raw, text))
        finishedSamples += cut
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

    /// The way the user likes to write.
    private func written(_ text: String) -> String { prefs.finalStop ? text : TextNormalizer.withoutFinalStop(text) }

    private func deliver(_ tail: String, session current: Int) async {
        let raw = Segmenter.join(parts.map(\.raw) + [tail])
        guard !raw.isEmpty else { fail(L("没听到说话")); return }
        liveText = live(tail)
        if prefs.polish { set(.polishing) }
        // Everything once more: a sentence may go on after a cut, and so may a correction. What was
        // tidied while talking is not asked again. Only after a recovery that is forgotten.
        let isRecovered = recovered == current
        let tidied = await tidy(isRecovered ? tail : raw)
        guard current == session else { return }
        let text = written(clean(isRecovered ? parts.map(\.text) + [tidied] : [tidied]))
        guard !text.isEmpty else { fail(L("没听到说话")); return }
        // From here on nothing can get lost any more.
        recorder.discard()
        parts = []
        liveText = text
        // A word said into Glyph's own text fields belongs to what is being edited there. In the
        // history it would push away the very entry somebody is correcting.
        if receiver != nil || TextInserter.ownEditor == nil {
            prefs.remember(text, raw: written(TextNormalizer.normalize(raw, spacing: prefs.spacing)))
        }
        isDelivering = true
        onKeysChange?()
        defer { isDelivering = false }
        let outcome: TextInserter.Outcome
        if let receiver {
            receiver(text)
            outcome = .inserted
        } else if let deliverOverride { outcome = deliverOverride(text) } else { outcome = await TextInserter.deliver(text, spacing: prefs.spacing) }
        guard current == session else { return }
        if outcome == .copied {
            set(.copied)
            settle(after: 2)
        } else {
            set(.idle)
            mentionStandIn()
        }
    }

    /// Once is enough, until the microphone has worked again.
    private func mentionStandIn() {
        guard let names = recorder.standIn else { mentioned = nil; return }
        guard names.silent != mentioned, !isNextWaiting else { return }
        mentioned = names.silent
        tell(L("\(names.silent) 没有声音，这次用了 \(names.other)"))
    }

    private func fail(_ message: String) {
        stopAndDiscard()
        set(.failed(message))
        settle(after: 2.6)
    }

    /// Shows a line for a moment, unless somebody is dictating or has to be told to paste.
    func tell(_ message: String) {
        guard !phase.isBusy, phase != .copied else { return }
        set(.notice(message))
        settle(after: 2.6)
    }

    private func set(_ new: Phase) {
        let hasEnded = phase.isBusy && !new.isBusy
        phase = new
        if new == .recording, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Dictation")
        } else if new != .recording, let activity = awake {
            ProcessInfo.processInfo.endActivity(activity)
            awake = nil
        }
        onPhaseChange?(new)
        if hasEnded {
            Task { await service.forget() }
            scheduleUnload()
            // Not before whoever ended this one is through.
            if isNextWaiting { Task { if isNextWaiting { wait(false); start() } } }
        }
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
