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
    /// The key that Dictation of macOS reacts to as well.
    private(set) var dictationConflict: TriggerKey?
    /// Fn is in use, and a press of it does something else as well.
    private(set) var isFnShared = false
    private(set) var installed: Set<String> = []
    private(set) var downloads: [String: Double] = [:]
    /// Bytes of models that were not downloaded to the end.
    private(set) var leftovers: [String: Int64] = [:]
    private(set) var downloadErrors: [String: String] = [:]
    private(set) var isLearningDevice = false
    /// The key that was pressed is needed for typing.
    private(set) var isKeyTaken = false
    private(set) var deviceNeedsPermission = false

    @ObservationIgnored private var keys: KeyTrigger!
    @ObservationIgnored let device = DeviceTrigger()
    let bean = BeanLink()
    let updater = Updater()
    /// The dictation that the recorder brings the sound for.
    @ObservationIgnored private var isBeanDictation = false
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var devicePressedAt: Date?
    @ObservationIgnored private var devicePressStarted = false
    @ObservationIgnored private var deviceFinishedAt = Date.distantPast
    @ObservationIgnored var onPhaseChange: ((DictationController.Phase) -> Void)?
    @ObservationIgnored var onAccessibilityGranted: (() -> Void)?

    init(prefs: Preferences, store: ModelStore = ModelStore()) {
        self.prefs = prefs
        self.store = store
        prefs.keepLargeModel(store.isInstalled)
        dictation = DictationController(prefs: prefs, store: store)
        refreshModels()
        refreshKeyConflicts()
        keys = KeyTrigger { action in
            Task { @MainActor [weak self] in
                switch action {
                case .start: self?.dictation.start()
                case .finish: self?.dictation.finish()
                case .takeBack: self?.dictation.takeBack()
                case .cancel: self?.dictation.cancel()
                }
            }
        }
        dictation.modelProgress = { [weak self] in self?.modelProgress }
        dictation.onPhaseChange = { [weak self] phase in
            guard let self else { return }
            beanDictationChanged(phase)
            updateKeys()
            onPhaseChange?(phase)
        }
        dictation.onKeysChange = { [weak self] in self?.updateKeys() }
        device.onUnusable = { [weak self] in self?.isKeyTaken = true }
        device.onButton = { [weak self] in self?.deviceButton($0) }
        bean.onEvent = { [weak self] in self?.beanEvent($0) }
        dictation.fetchBeginning = { [weak self] in await self?.bean.fetchBeginning() ?? [] }
        bean.onRecord = { [weak self] in self?.prefs.bean = $0 }
        updater.isGoodMoment = { [weak self] in self?.dictation.isSettled != false && NSApp.modalWindow == nil }
        updater.onFailure = { [weak self] in if !NSApp.isActive { self?.dictation.tell($0) } }
        updater.onReplaced = { [weak self] in self?.restart() }
    }

    /// Everything the user still has to do before the shortcut works.
    var isReady: Bool {
        microphone == .authorized && accessibility && engineReady && dictationConflict == nil
    }
    var engineReady: Bool { usableEngine != nil }
    /// Not always the chosen one, see `EngineChoice.usable`.
    var usableEngine: EngineChoice? { prefs.engine.usable { installed.contains($0.id) } }

    /// How far the model is that speech has to wait for.
    var modelProgress: Double? {
        [prefs.engine.spec, .asrLarge, .asrSmall].lazy.compactMap { $0.flatMap { self.downloads[$0.id] } }.first
    }

    // MARK: Triggers

    func startTriggers() {
        triggersChanged()
        if !keys.start() { waitForAccess() }
        dictation.preload()
        // Earlier versions took any key, even Command.
        if let old = prefs.device, !ButtonRule.isFree(usagePage: old.usagePage, usage: old.usage) { prefs.device = nil }
        device.bind(prefs.device)
        bean.record = prefs.bean
        deviceNeedsPermission = prefs.device != nil && device.needsPermission
        // Somebody turned Accessibility off or on for an app. The switch moves a moment before it counts.
        Self.whenever("com.apple.accessibility.api") { [weak self] in
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                self?.refreshPermissions()
            }
        }
        Self.whenever("com.apple.screenIsLocked") { [weak self] in self?.screenLocked() }
    }

    /// Whoever locks the Mac and leaves is not dictating any more. Like after Esc, the menu still has
    /// the words for a while. The recorder is a microphone to walk around with.
    func screenLocked() {
        if !isBeanDictation, dictation.phase == .recording { dictation.cancel() }
    }

    private static func whenever(_ name: String, _ react: @escaping @MainActor () -> Void) {
        DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated(react)
        }
    }

    /// While the next dictation waits for the last one, letting go or a tap takes it back.
    private func updateKeys() {
        keys.setRecording(dictation.phase == .recording || dictation.isNextWaiting, isCancellable: dictation.isCancellable)
    }

    func triggersChanged() {
        keys.setKeys(prefs.keys, startsWithOneTap: prefs.startsWithOneTap)
        refreshKeyConflicts()
    }

    /// The user may grant Accessibility long after closing the window.
    private func waitForAccess() {
        Task {
            while !keys.isRunning {
                try? await Task.sleep(for: .seconds(2))
                refreshPermissions()
            }
        }
    }

    /// Re-reads permissions; cheap enough to call every second while the window is open.
    func refreshPermissions() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic != microphone { microphone = mic }
        let trusted = AXIsProcessTrusted()
        if trusted { keys.start() }
        if trusted != accessibility {
            accessibility = trusted
            if trusted { onAccessibilityGranted?() } else if keys.isRunning {
                // What is left of it stays deaf, even when access is granted again.
                keys.stop()
                waitForAccess()
            }
        }
        SystemKeys.refresh()
        refreshKeyConflicts()
    }

    private func refreshKeyConflicts() {
        let conflict = prefs.keys.first(where: SystemKeys.dictationUses), shared = prefs.triggers.contains(.fn) && SystemKeys.reactsToFn
        if conflict != dictationConflict { dictationConflict = conflict }
        if shared != isFnShared { isFnShared = shared }
    }

    /// Same feel as the keyboard: press to start, press to finish, or hold and release.
    private func deviceButton(_ event: DeviceTrigger.Event) {
        switch event {
        case .down:
            // A double press to finish must not start the next one.
            guard Date().timeIntervalSince(deviceFinishedAt) >= 0.6 else { devicePressStarted = false; return }
            devicePressedAt = Date()
            devicePressStarted = dictation.phase != .recording && !dictation.isNextWaiting
            if !devicePressStarted { deviceFinishedAt = Date() }
            dictation.toggle()
        case .up:
            guard devicePressStarted, let at = devicePressedAt, Date().timeIntervalSince(at) >= 0.5 else { return }
            deviceFinishedAt = Date()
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

    func refreshModels() {
        installed = Set(ModelSpec.all.filter(store.isInstalled).map(\.id))
        leftovers = Dictionary(uniqueKeysWithValues: ModelSpec.all.filter { !installed.contains($0.id) }.map { ($0.id, store.downloaded($0)) })
            .filter { $0.value > 0 }
    }

    func download(_ spec: ModelSpec) {
        guard tasks[spec.id] == nil else { return }
        downloads[spec.id] = Double(leftovers[spec.id] ?? 0) / Double(spec.totalSize)
        downloadErrors[spec.id] = nil
        tasks[spec.id] = Task {
            let awake = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Downloading a model")
            defer { ProcessInfo.processInfo.endActivity(awake) }
            do {
                try await store.install(spec, from: prefs.downloadSource) { fraction in
                    Task { @MainActor in if self.downloads[spec.id] != nil { self.downloads[spec.id] = fraction } }
                }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                downloadErrors[spec.id] = error.localizedDescription
                if !NSApp.isActive { dictation.tell(error.localizedDescription) }
            }
            downloads[spec.id] = nil
            tasks[spec.id] = nil
            let wasReady = engineReady
            refreshModels()
            dictation.preload()
            // It takes a while, and by then people are somewhere else.
            if !wasReady, engineReady, !NSApp.isActive { dictation.tell(L("识别模型下载好了")) }
        }
    }

    func cancelDownload(_ spec: ModelSpec) { tasks[spec.id]?.cancel() }

    func remove(_ spec: ModelSpec) {
        try? store.remove(spec)
        refreshModels()
        dictation.preload()
    }

    // MARK: Updates

    func startUpdates() {
        if prefs.updatedTo == updater.version { dictation.tell(L("已更新到 \(updater.version)")) }
        if prefs.updatedTo != nil { prefs.updatedTo = nil }
        for spec in ModelSpec.all where prefs.interruptedDownloads.contains(spec.id) { download(spec) }
        if !prefs.interruptedDownloads.isEmpty { prefs.interruptedDownloads = [] }
        updater.checkDaily(prefs.checksForUpdates)
    }

    private func restart() {
        prefs.updatedTo = updater.newer?.version
        prefs.interruptedDownloads = Array(downloads.keys)
        try? Updater.open(Bundle.main.bundleURL, after: ProcessInfo.processInfo.processIdentifier)
        // Asking macOS to quit can be refused, for example by an open dialog. See applicationWillTerminate.
        UserDefaults.standard.synchronize()
        _exit(0)
    }

    // MARK: Login item

    var launchesAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set { try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
    }
}
