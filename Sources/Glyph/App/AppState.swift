import AppKit
import AVFoundation
import GlyphCore
import Observation
import ServiceManagement

/// Ties triggers, dictation and permissions together.
@MainActor @Observable
final class AppState {
    let prefs: Preferences
    let store: ModelStore
    let dictation: DictationController

    /// The settings page on screen.
    var page = Page.start
    private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    private(set) var accessibility = AXIsProcessTrusted()
    private(set) var dictationConflict = SystemDictation.usesDoubleControl
    private(set) var installed: Set<String> = []
    private(set) var downloads: [String: Double] = [:]
    private(set) var downloadErrors: [String: String] = [:]
    private(set) var isLearningDevice = false
    /// The key that was pressed is needed for typing.
    private(set) var isKeyTaken = false
    private(set) var deviceNeedsPermission = false

    @ObservationIgnored private var keys: KeyTrigger!
    @ObservationIgnored let device = DeviceTrigger()
    let bean = BeanLink()
    /// The dictation that the recorder brings the sound for.
    @ObservationIgnored private var isBeanDictation = false
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var devicePressedAt: Date?
    @ObservationIgnored private var devicePressStarted = false
    @ObservationIgnored var onPhaseChange: ((DictationController.Phase) -> Void)?
    @ObservationIgnored var onAccessibilityGranted: (() -> Void)?

    init(prefs: Preferences, store: ModelStore = ModelStore()) {
        self.prefs = prefs
        self.store = store
        dictation = DictationController(prefs: prefs, store: store)
        refreshModels()
        keys = KeyTrigger { action in
            Task { @MainActor [weak self] in
                switch action {
                case .start: self?.dictation.start()
                case .finish: self?.dictation.finish()
                case .cancel: self?.dictation.cancel()
                }
            }
        }
        dictation.onPhaseChange = { [weak self] phase in
            guard let self else { return }
            beanDictationChanged(phase)
            keys.setRecording(phase == .recording, isCancellable: phase == .recording || dictation.isRecovering)
            onPhaseChange?(phase)
        }
        device.onUnusable = { [weak self] in self?.isKeyTaken = true }
        device.onButton = { [weak self] in self?.deviceButton($0) }
        bean.onEvent = { [weak self] in self?.beanEvent($0) }
        dictation.fetchBeginning = { [weak self] in await self?.bean.fetchBeginning() ?? [] }
        bean.onRecord = { [weak self] in self?.prefs.bean = $0 }
    }

    /// Everything the user still has to do before the shortcut works.
    var isReady: Bool {
        microphone == .authorized && accessibility && engineReady && !(dictationConflict && prefs.trigger == .control)
    }
    var engineReady: Bool { prefs.engine.spec.map { installed.contains($0.id) } ?? true }

    // MARK: Triggers

    func startTriggers() {
        keys.setKey(prefs.trigger)
        if !keys.start() {
            // The user may grant Accessibility long after closing the window.
            Task {
                while !keys.isRunning {
                    try? await Task.sleep(for: .seconds(2))
                    refreshPermissions()
                }
            }
        }
        dictation.preload()
        // Earlier versions took any key, even Command.
        if let old = prefs.device, !ButtonRule.isFree(usagePage: old.usagePage, usage: old.usage) { prefs.device = nil }
        device.bind(prefs.device)
        bean.resume(prefs.bean)
        deviceNeedsPermission = prefs.device != nil && device.needsPermission
    }

    func triggerKeyChanged() { keys.setKey(prefs.trigger) }

    /// Re-reads permissions; cheap enough to call every second while the window is open.
    func refreshPermissions() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic != microphone { microphone = mic }
        let trusted = AXIsProcessTrusted()
        if trusted { keys.start() }
        if trusted != accessibility {
            accessibility = trusted
            if trusted { onAccessibilityGranted?() }
        }
        SystemDictation.refresh()
        let conflict = SystemDictation.usesDoubleControl
        if conflict != dictationConflict { dictationConflict = conflict }
    }

    /// Same feel as the keyboard: press to start, press to finish, or hold and release.
    private func deviceButton(_ event: DeviceTrigger.Event) {
        switch event {
        case .down:
            devicePressedAt = Date()
            devicePressStarted = dictation.phase != .recording
            dictation.toggle()
        case .up:
            guard devicePressStarted, let at = devicePressedAt, Date().timeIntervalSince(at) >= 0.5 else { return }
            dictation.finish()
        }
    }

    /// Its button starts and stops a recording of its own. The dictation follows along.
    private func beanEvent(_ event: BeanLink.Event) {
        switch event {
        case .started:
            guard !dictation.phase.isBusy else { return bean.ignore() }
            isBeanDictation = true
            dictation.start(isRemote: true)
        case .sound(let samples):
            if isBeanDictation { dictation.recorder.receive(samples) }
        case .stopped, .lost:
            if isBeanDictation { dictation.finish() }
        }
    }

    private func beanDictationChanged(_ phase: DictationController.Phase) {
        guard isBeanDictation, phase != .recording else { return }
        isBeanDictation = false
        guard bean.isRecording else { return }
        // Finished on the keyboard: the recorder is done as well. After Esc, an error or the time
        // limit it goes on, because it may be recording a meeting.
        let isAtLimit = Date().timeIntervalSince(dictation.startedAt) > dictation.maxDuration - 1
        if phase == .recognizing, !isAtLimit { bean.stopRecording() }
        bean.ignore()
    }

    func learnDevice() {
        isLearningDevice = true
        isKeyTaken = false
        device.learn { [weak self] found in
            guard let self else { return }
            isLearningDevice = false
            prefs.device = found
            device.bind(found)
            deviceNeedsPermission = device.needsPermission
        }
        deviceNeedsPermission = device.needsPermission
    }

    func stopLearning() {
        isLearningDevice = false
        device.stopLearning()
    }

    func forgetDevice() {
        prefs.device = nil
        device.bind(nil)
        deviceNeedsPermission = false
    }

    // MARK: Models

    func refreshModels() { installed = Set(ModelSpec.all.filter(store.isInstalled).map(\.id)) }

    func download(_ spec: ModelSpec) {
        guard tasks[spec.id] == nil else { return }
        downloads[spec.id] = 0
        downloadErrors[spec.id] = nil
        tasks[spec.id] = Task {
            do {
                try await store.install(spec, from: prefs.downloadSource) { fraction in
                    Task { @MainActor in if self.downloads[spec.id] != nil { self.downloads[spec.id] = fraction } }
                }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                downloadErrors[spec.id] = error.localizedDescription
            }
            downloads[spec.id] = nil
            tasks[spec.id] = nil
            refreshModels()
            dictation.preload()
        }
    }

    func cancelDownload(_ spec: ModelSpec) { tasks[spec.id]?.cancel() }

    func remove(_ spec: ModelSpec) {
        try? store.remove(spec)
        refreshModels()
    }

    // MARK: Login item

    var launchesAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set { try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
    }
}
