import AppKit
import GlyphCore

/// Uses the app the way a person does and checks what happens:
/// `Glyph --selftest <section> <folder> <wav>`, results in <folder>/<section>.txt. Run it with
/// `scripts/selftest.sh`, which goes through `open` so that macOS applies Glyph's own permissions.
///
/// Shortcuts, focus detection, pasting and clicks are the real thing. A file stands in for the
/// microphone, and settings live in a throwaway domain.
@MainActor
enum SelfTest {
    nonisolated static let args = CommandLine.arguments
    nonisolated static let isRequested = args.count >= 5 && args[1] == "--selftest"
    nonisolated static var section: String { args[2] }
    static var folder: String { args[3] }
    static let domain = "glyph.selftest"

    static var app: AppState!
    static var delegate: AppDelegate!
    static var log = ""
    static var failures = 0

    static func makeApp() -> AppState {
        guard isRequested else { return AppState(prefs: Preferences()) }
        UserDefaults.standard.removePersistentDomain(forName: domain)
        let prefs = Preferences(domain: domain)
        prefs.engine = .qwenSmall
        prefs.sounds = false
        // Only the section about shortcuts may react to them.
        if section != "typing" { prefs.triggers = [] }
        let own = section == "settings"
        return AppState(prefs: prefs, store: ModelStore(root: own ? URL(fileURLWithPath: folder + "/models") : nil))
    }

    static func run(_ delegate: AppDelegate) {
        self.delegate = delegate
        app = delegate.app
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            // Reading it without standing permission would make macOS ask.
            if NSPasteboard.general.accessBehavior == .alwaysAllow { clipboard = TextInserter.snapshot(.general) }
            app.dictation.simulatedAudio = try? DevTools.readAudio(args[4])
            switch section {
            case "typing": await typing()
            case "settings": await settings()
            case "menu": await menuBar()
            case "keys": await keys()
            case "words": await words()
            case "apps": await apps()
            case "endurance": await endurance()
            case "hardware": await hardware()
            case "speed": await speed()
            case "recorder": await recorder()
            case "overlap": await overlap()
            case "update": await update()
            case "cursor": await cursor()
            default: note("unknown section")
            }
            note(failures == 0 ? "DONE all passed" : "DONE \(failures) failed")
            leave(failures == 0 ? 0 : 1)
        }
    }

    static var clipboard: [NSPasteboardItem]?

    /// Everything goes back to how it was, also when a test is interrupted.
    static func leave(_ code: Int32) -> Never {
        releaseKeys()
        if let clipboard {
            NSPasteboard.general.clearContents()
            if !clipboard.isEmpty { NSPasteboard.general.writeObjects(clipboard) }
        }
        UserDefaults.standard.removePersistentDomain(forName: domain)
        UserDefaults.standard.synchronize()
        _exit(code)  // see applicationWillTerminate
    }

    static let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
    /// Which of ⌘ ⌃ ⌥ ⇧ fn the system takes for held down.
    static var heldKeys: CGEventFlags {
        CGEventSource.flagsState(.hidSystemState).union(CGEventSource.flagsState(.combinedSessionState)).intersection(modifiers)
    }

    /// A ⌘ that a test left behind would turn every click of the user into a ⌘ click.
    static func releaseKeys() {
        guard !heldKeys.isEmpty, let event = CGEvent(
            keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 55, keyDown: false) else { return }
        event.type = .flagsChanged
        event.flags = CGEventSource.flagsState(.hidSystemState).subtracting(modifiers)
        event.post(tap: .cghidEventTap)
    }

    // MARK: Reporting

    static func note(_ line: String) {
        log += line + "\n"
        try? log.write(toFile: "\(folder)/\(section).txt", atomically: true, encoding: .utf8)
    }

    static func check(_ name: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
        if !passed { failures += 1 }
        note("\(passed ? "ok  " : "FAIL") \(name)\(passed || detail().isEmpty ? "" : "  [\(detail())]")")
    }

    /// For what a click sets off. Says so when it took long enough to be noticed.
    static func check(_ name: String, within seconds: Double, _ detail: @autoclosure () -> String = "", until done: () -> Bool) async {
        let start = Date(), passed = await wait(seconds, until: done), took = Date().timeIntervalSince(start)
        if passed, took > 0.1 { note("     \(name): \(Int(took * 1000)) ms late") }
        check(name, passed, detail())
    }

    @discardableResult
    static func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }
    static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
}
