import AppKit
import Carbon.HIToolbox
import GlyphCore

/// Watches the trigger modifier system-wide with an event tap.
///
/// Only modifier changes and the fact that some other key went down are looked at; key
/// codes are compared against Escape and then dropped. Nothing typed is stored or logged.
final class KeyTrigger: @unchecked Sendable {
    private let lock = NSLock()
    private var detector = TapDetector()
    private var key: TriggerKey = .control
    private var recording = false
    private var isCancellable = false
    private var keyIsDown = false
    private var startsWithOneTap = false
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    /// Marks the ⌘V that Glyph sends itself. It must not count as typing.
    static let own: Int64 = 0x676C797068
    /// NX_SYSDEFINED has no name in Swift.
    private static let system = CGEventType(rawValue: 14)!
    private let onAction: @Sendable (TapDetector.Action) -> Void

    init(onAction: @escaping @Sendable (TapDetector.Action) -> Void) { self.onAction = onAction }

    var isRunning: Bool { lock.withLock { tap != nil } }
    func setRecording(_ value: Bool, isCancellable: Bool) { lock.withLock { (recording, self.isCancellable) = (value, isCancellable) } }
    func setKey(_ value: TriggerKey, startsWithOneTap: Bool) {
        lock.withLock {
            key = value
            detector = TapDetector()
            self.startsWithOneTap = startsWithOneTap
            keyIsDown = false
        }
    }

    /// Needs Accessibility permission. Returns false until it has been granted.
    @discardableResult
    func start() -> Bool {
        // A test in the background must not take the Esc that somebody presses in their own app.
        if SelfTest.isRequested, ["endurance", "overlap", "recorder", "menu", "hardware", "speed"].contains(SelfTest.section) { return true }
        guard !isRunning else { return true }
        guard AXIsProcessTrusted() else { return false }
        let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, Self.system]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, info in
                let me = Unmanaged<KeyTrigger>.fromOpaque(info!).takeUnretainedValue()
                return me.handle(type, event) ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let port else { return false }
        lock.withLock { tap = port }

        // Its own thread, so a busy main thread can never delay the user's typing.
        let thread = Thread {
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
            self.lock.withLock { self.runLoop = CFRunLoopGetCurrent() }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            CFRunLoopRun()
        }
        thread.name = "glyph.trigger"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    func stop() {
        let (port, loop) = lock.withLock {
            defer { (tap, runLoop, keyIsDown) = (nil, nil, false) }
            return (tap, runLoop)
        }
        if let port { CFMachPortInvalidate(port) }
        if let loop { CFRunLoopStop(loop) }
    }

    /// Returns true to swallow the event.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = lock.withLock({ tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.own { return false }
        // Volume, brightness and playback come this way, among other things.
        if type == Self.system, NSEvent(cgEvent: event)?.subtype.rawValue != 8 { return false }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let (action, swallow, isWaiting) = lock.withLock {
            let wasDown = keyIsDown
            if type == .flagsChanged, !wasDown {
                // In a password field, or for as long as an app such as Terminal asks for it, macOS hides
                // every key but the modifiers. Then ⌘V looks like a tap of ⌘. Fn is hardly part of anything.
                detector.startsWithOneTap = startsWithOneTap && (key == .fn || !IsSecureEventInputEnabled())
            }
            let (action, swallow) = process(type, code: code, flags: event.flags, now: ProcessInfo.processInfo.systemUptime)
            return (action, swallow, keyIsDown && !wasDown && detector.startsWithOneTap)
        }
        if let action { onAction(action) }
        if isWaiting {
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + TapDetector.holdStart) { [self] in
                let action = lock.withLock { detector.handle(.held, at: ProcessInfo.processInfo.systemUptime, isRecording: recording) }
                if let action { onAction(action) }
            }
        }
        // What the test presses is for Glyph alone. Other apps begin to listen at such keys, too.
        return swallow || SelfTest.isRequested && SelfTest.section == "keys" && event.getIntegerValueField(.eventSourceUnixProcessID) == getpid()
    }

    /// Pure enough to test: no system calls, caller holds the lock.
    func process(
        _ type: CGEventType, code: Int64, flags: CGEventFlags, now: TimeInterval
    ) -> (TapDetector.Action?, swallow: Bool) {
        if type == .keyDown, code == 53, isCancellable {
            _ = detector.handle(.interference, at: now, isRecording: recording)
            return (.cancel, true)
        }
        // No click means anything else with Fn, and somebody may hold it and then choose the text field.
        if key == .fn, [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(type) { return (nil, false) }
        guard type == .flagsChanged, key.keyCodes.contains(code) else {
            // Caps Lock and other modifiers, keys and clicks all mean "this is not a plain tap".
            return (detector.handle(.interference, at: now, isRecording: recording), false)
        }
        let all: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn]
        let own = key.flag, isDown = flags.contains(own)
        defer { keyIsDown = isDown }
        if isDown, !keyIsDown {
            let alone = flags.intersection(all) == own
            return (detector.handle(alone ? .down : .interference, at: now, isRecording: recording), false)
        }
        if !isDown, keyIsDown { return (detector.handle(.up, at: now, isRecording: recording), false) }
        return (nil, false)
    }
}

/// What macOS does with the same keys. Dictation ships with "press Control twice", or the same with Fn.
enum SystemKeys {
    /// True when Dictation is on and would also react to this key.
    static func dictationUses(_ key: TriggerKey) -> Bool {
        guard CFPreferencesCopyAppValue("AppleDictationAutoEnable" as CFString, "com.apple.HIToolbox" as CFString) as? Int == 1,
              let keys = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString)
                as? [String: Any],
              let entry = keys["164"] as? [String: Any], (entry["enabled"] as? Bool) == true,
              let value = entry["value"] as? [String: Any], value["type"] as? String == "modifier",
              let first = (value["parameters"] as? [NSNumber])?.first
        else { return false }
        return first.uint64Value & key.flag.rawValue != 0
    }

    /// True when macOS switches the input source or opens the emoji panel at a press of Fn. It does
    /// so until told otherwise.
    static var reactsToFn: Bool {
        CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? Int != 0
    }

    static func refresh() {
        CFPreferencesAppSynchronize("com.apple.symbolichotkeys" as CFString)
        CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
    }
}
