import AppKit
import GlyphCore

/// Every key that can start with one press. Presses only modifiers, which do nothing by themselves,
/// so that it can run behind whatever somebody is doing.
extension SelfTest {
    static func keys() async {
        app.onPhaseChange = nil  // no floating window
        app.dictation.deliverOverride = { _ in .inserted }
        try? await app.dictation.service.warmUp(engine: app.prefs.engine, appleLocale: "zh-CN")
        func press(_ key: TriggerKey, down: Bool) {
            let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: CGKeyCode(key.keyCodes.min()!), keyDown: down)!
            event.type = .flagsChanged
            event.flags = down ? key.flag : []
            event.post(tap: .cghidEventTap)
        }
        func tap(_ key: TriggerKey, hold: Double = 0.08) async {
            press(key, down: true)
            await pause(hold)
            press(key, down: false)
        }
        /// Cancels, and waits until the key counts again.
        func calm() async {
            app.dictation.cancel()
            await wait(3) { phase == .idle }
            await pause(0.8)
        }

        check("Fn starts with one press, the others with two", TriggerKey.allCases.allSatisfy {
            app.prefs.trigger = $0
            return app.prefs.startsWithOneTap == ($0 == .fn)
        })
        app.prefs.trigger = .control
        app.prefs.tapsOnce = true
        check("Control always takes two", !app.prefs.startsWithOneTap)

        for key in TriggerKey.allCases where key.canTapOnce {
            app.prefs.trigger = key
            app.prefs.tapsOnce = true
            app.triggerKeyChanged()
            await tap(key)
            check("\(key.rawValue): one press starts", await started(), "\(phase)")
            await pause(1)
            await tap(key)
            check("\(key.rawValue): one press finishes", await wait(0.4) { phase != .recording }, "\(phase)")
            await calm()

            await tap(key)
            await pause(0.1)
            await tap(key)
            await pause(0.4)
            check("\(key.rawValue): two presses out of habit start once", phase == .recording, "\(phase)")
            await calm()

            press(key, down: true)
            check("\(key.rawValue): holding it starts", await wait(0.6) { phase == .recording }, "\(phase)")
            await pause(1)
            check("\(key.rawValue): and goes on", phase == .recording, "\(phase)")
            press(key, down: false)
            check("\(key.rawValue): letting go finishes", await wait(0.4) { phase != .recording }, "\(phase)")
            await calm()

            press(key, down: true)
            await pause(0.05)
            let shift = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 56, keyDown: true)!
            shift.type = .flagsChanged
            shift.flags = [key.flag, .maskShift]
            shift.post(tap: .cghidEventTap)
            await pause(0.4)
            press(key, down: false)
            check("\(key.rawValue): together with another key it does nothing", await !started(), "\(phase)")
            await calm()

            app.prefs.tapsOnce = false
            app.triggerKeyChanged()
            await tap(key)
            check("\(key.rawValue): set to two, one does nothing", await !started(), "\(phase)")
            await pause(0.4)
            await tap(key)
            await pause(0.1)
            await tap(key)
            check("\(key.rawValue): and two start", await started(), "\(phase)")
            await calm()
        }
    }
}
