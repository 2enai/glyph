import AppKit
import GlyphCore

/// Shortcuts and typing into another app.
extension SelfTest {
    static var target: NSRunningApplication!
    static var phase: DictationController.Phase { app.dictation.phase }
    static var seen: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: folder + "/target.json")))) as? [String: Any] ?? [:]
    }
    static var inFront: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
    }
    static var bubble: Bool { NSApp.windows.contains { $0 is NSPanel && $0.level == .statusBar && $0.isVisible } }

    /// Keys only ever go to our own test window. If anything else comes to the front, stop.
    static func requireFront() {
        guard !inFront else { return }
        app.dictation.cancel()
        note("STOPPED: another app came to the front (\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"))")
        target.terminate()
        leave(2)
    }

    static func post(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, modifier: Bool = false) {
        requireFront()
        let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: code, keyDown: down)!
        if modifier { event.type = .flagsChanged }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
    static func tap(_ code: CGKeyCode, _ flag: CGEventFlags, hold: Double = 0.05) async {
        post(code, down: true, flags: flag, modifier: true)
        await pause(hold)
        post(code, down: false, flags: [], modifier: true)
    }
    static func doubleTap(_ code: CGKeyCode, _ flag: CGEventFlags, gap: Double = 0.1) async {
        await tap(code, flag)
        await pause(gap)
        await tap(code, flag)
    }
    static func press(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        post(code, down: true, flags: flags)
        post(code, down: false, flags: flags)
    }
    static func started() async -> Bool { await wait(0.4) { phase == .recording } }
    static func reset() async {
        app.dictation.cancel()
        await wait(3) { phase == .idle }
        await pause(0.7)  // the pause after finishing, during which the key is ignored
    }
    static func focus(_ name: String) async {
        try? name.write(toFile: folder + "/focus", atomically: true, encoding: .utf8)
        await wait(2) { seen["focus"] as? String == name }
        await pause(0.15)
    }

    static func typing() async {
        let board = NSPasteboard.general
        note("clipboard access \(board.accessBehavior.rawValue), accessibility \(AXIsProcessTrusted())")
        await app.dictation.service.warmUpPolisher()
        try? await app.dictation.service.warmUp(engine: .qwenSmall, appleLocale: "zh-CN")

        try? FileManager.default.removeItem(atPath: folder + "/target.json")
        let how = NSWorkspace.OpenConfiguration()
        how.createsNewApplicationInstance = true
        how.arguments = ["--target", folder]
        target = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: how)
        guard target != nil, await wait(5, until: { inFront && !seen.isEmpty }) else {
            target?.terminate()
            return check("test window opened", false)
        }
        Task { while true { if phase.isBusy { requireFront() }; try? await Task.sleep(for: .milliseconds(20)) } }

        let control: CGKeyCode = 59, c: CGKeyCode = 8, escape: CGKeyCode = 53
        await focus("field")

        await tap(control, .maskControl)
        check("one tap does nothing", await !started())
        await pause(0.4)
        await doubleTap(control, .maskControl, gap: 0.6)
        check("two slow taps do nothing", await !started())
        await pause(0.4)

        let copies = seen["controlC"] as? Int ?? 0
        for _ in 0..<2 {
            post(control, down: true, flags: .maskControl, modifier: true)
            press(c, .maskControl)
            post(control, down: false, flags: [], modifier: true)
            await pause(0.08)
        }
        check("Ctrl+C twice does not start", await !started())
        check("Ctrl+C still reaches the app", seen["controlC"] as? Int == copies + 2, "\(seen["controlC"] ?? "-")")
        await pause(0.4)

        await doubleTap(control, .maskControl)
        check("double tap starts", await started())
        check("window appears", bubble)
        let escapes = seen["escape"] as? Int ?? 0
        press(escape)
        check("esc cancels", await wait(0.5) { phase == .idle })
        check("window goes away on cancel", !bubble)
        await pause(0.15)
        check("that esc is not passed on", seen["escape"] as? Int == escapes)
        press(escape)
        await check("esc works normally when idle", within: 1.5, "\(seen["escape"] ?? "-")") { seen["escape"] as? Int == escapes + 1 }
        await reset()

        // Starting a dictation by accident on the way to a Ctrl shortcut.
        await tap(control, .maskControl)
        await pause(0.08)
        post(control, down: true, flags: .maskControl, modifier: true)
        _ = await started()
        press(c, .maskControl)
        post(control, down: false, flags: [], modifier: true)
        check("Ctrl, Ctrl+C takes the start back", await wait(0.5) { phase == .idle })
        await reset()

        await doubleTap(62, .maskControl)
        check("right Control works too", await started())
        await reset()

        // Hold the second press, talk, let go.
        await tap(control, .maskControl)
        await pause(0.08)
        post(control, down: true, flags: .maskControl, modifier: true)
        check("push to talk starts", await started())
        await pause(1.2)
        check("push to talk keeps recording", phase == .recording)
        post(control, down: false, flags: [], modifier: true)
        check("letting go finishes", await wait(0.4) { phase != .recording })
        await reset()

        for (key, code, flag) in [(TriggerKey.option, 58, CGEventFlags.maskAlternate), (.rightOption, 61, .maskAlternate),
                                  (.rightCommand, 54, .maskCommand)] as [(TriggerKey, CGKeyCode, CGEventFlags)] {
            app.prefs.triggers = [key]
            app.prefs.oneTapKeys = []
            app.triggersChanged()
            await doubleTap(control, .maskControl)
            let wrong = await started()
            await pause(0.3)
            await doubleTap(code, flag)
            let right = await started()
            check("shortcut can be \(key.rawValue)", right && !wrong, "own key \(right), Control \(wrong)")
            await reset()
        }
        app.prefs.triggers = []
        app.triggersChanged()
        await doubleTap(control, .maskControl)
        check("shortcut can be off", await !started())
        app.prefs.triggers = [.control]
        app.triggersChanged()
        await pause(0.4)

        // Whole dictations, started and finished with the key.
        let audio = app.dictation.simulatedAudio!
        for (name, inserts) in [("field", true), ("middle", true), ("text", true), ("web", true), ("rich", true),
                                ("secure", false), ("readonly", false), ("button", false), ("nothing", false)] {
            await focus(name)
            board.clearContents()
            board.setString("原来的剪贴板", forType: .string)
            let before = seen[name] as? String ?? ""
            await doubleTap(control, .maskControl)
            guard await started() else { check("\(name): starts", false, "\(phase)"); continue }
            await wait(6) { app.dictation.recorder.count >= audio.count }
            await tap(control, .maskControl)
            await wait(8) { !phase.isBusy }
            let shown = phase, text = app.prefs.history.first?.text ?? ""
            if inserts {
                check("\(name): window is gone at once", shown == .idle && !bubble, "\(shown)")
                await wait(1) { (seen[name] as? String ?? "") != before }
                // WebKit keeps a space at the edge of a pasted text as one that does not break.
                let now = (seen[name] as? String ?? "").replacingOccurrences(of: "\u{A0}", with: " ")
                // Behind Latin letters a space comes first.
                let expected = switch name {
                case "middle": "a \(text)后"
                case "web", "rich": "Hi " + text
                default: before + text
                }
                check("\(name): text typed in", !text.isEmpty && now == expected, "\(now) instead of \(expected)")
                check("\(name): no key stays down", heldKeys.isEmpty, "\(heldKeys.rawValue)")
                await pause(0.9)
                note("     clipboard afterwards: \(board.string(forType: .string) ?? "-")")
            } else {
                check("\(name): says it was copied", shown == .copied && bubble, "\(shown)")
                check("\(name): text on the clipboard", !text.isEmpty && board.string(forType: .string) == text)
                check("\(name): nothing typed", (seen[name] as? String ?? "") == before)
                check("\(name): window goes away", await wait(2.6) { phase == .idle && !bubble })
            }
            await pause(0.3)
        }

        // Esc by mistake: the words still get to the cursor.
        await focus("field")
        let soFar = seen["field"] as? String ?? ""
        await doubleTap(control, .maskControl)
        await wait(6) { app.dictation.recorder.count >= audio.count }
        press(escape)
        check("esc by mistake", await wait(0.5) { phase == .idle && !bubble } && app.dictation.unfinished != nil)
        app.dictation.recover()
        await wait(8) { !phase.isBusy }
        await wait(1) { (seen["field"] as? String ?? "") != soFar }
        let words = app.prefs.history.first?.text ?? "-"
        check("recovered text typed in", seen["field"] as? String == soFar + words, "\(seen["field"] ?? "-") instead of \(soFar + words)")
        await pause(0.9)

        // Links, as used by Stream Deck and Shortcuts.
        await focus("field")
        func link(_ command: String) async {
            let quiet = NSWorkspace.OpenConfiguration()
            quiet.activates = false
            _ = try? await NSWorkspace.shared.open([URL(string: "glyph://\(command)")!], withApplicationAt: Bundle.main.bundleURL, configuration: quiet)
        }
        app.prefs.allowsLinks = true
        delegate.application(NSApp, open: [URL(string: "glyph://start")!])
        check("glyph://start", await started())
        delegate.application(NSApp, open: [URL(string: "glyph://cancel")!])
        check("glyph://cancel", phase == .idle)
        await pause(0.4)
        delegate.application(NSApp, open: [URL(string: "glyph://toggle")!])
        check("glyph://toggle starts", await started())
        await pause(1)
        delegate.application(NSApp, open: [URL(string: "glyph://finish")!])
        check("glyph://finish", phase != .recording)
        await wait(8) { !phase.isBusy }
        target.terminate()
    }
}
