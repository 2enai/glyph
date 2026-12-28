import AppKit
import Carbon.HIToolbox
import GlyphCore

/// Every key that can start with one press, and several at once. `KeyTrigger` takes the presses out before any other app
/// sees them, so that this can run behind whatever somebody is doing.
extension SelfTest {
    private static var foreignEvents = 0

    static func keys() async {
        app.onPhaseChange = nil  // no floating window
        app.dictation.deliverOverride = { _ in .inserted }
        try? await app.dictation.service.warmUp(engine: app.prefs.engine, appleLocale: "zh-CN")
        func press(_ key: TriggerKey, down: Bool, with others: CGEventFlags = []) {
            let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: CGKeyCode(key.keyCodes.min()!), keyDown: down)!
            event.type = .flagsChanged
            event.flags = down ? key.flag.union(others) : others
            event.post(tap: .cgSessionEventTap)
        }
        func tap(_ key: TriggerKey) async {
            press(key, down: true)
            await pause(0.08)
            press(key, down: false)
        }
        func tapTwice(_ key: TriggerKey) async {
            await tap(key)
            await pause(0.1)
            await tap(key)
        }
        // A click or a key of whoever is using the Mac means "not a plain tap", as it should.
        // What it got into says nothing, so that is done again.
        let mask = [CGEventType.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        let others = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, _, event, _ in
            if event.getIntegerValueField(.eventSourceUnixProcessID) != getpid() { MainActor.assumeIsolated { SelfTest.foreignEvents += 1 } }
            return Unmanaged.passUnretained(event)
        }, userInfo: nil)
        if let others { CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, others, 0), .commonModes) }
        defer { if let others { CFMachPortInvalidate(others) } }
        func scene(_ keys: TriggerKey..., once: Bool, _ what: String, _ run: () async -> [Bool]) async {
            app.prefs.triggers = Set(keys)
            app.prefs.oneTapKeys = once ? Set(TriggerKey.allCases) : []
            app.triggersChanged()
            let name = keys.map(\.rawValue).joined(separator: " and ")
            for _ in 0..<6 {
                let before = foreignEvents
                let results = await run(), end = phase
                // Cancels, and waits until the key counts again.
                app.dictation.cancel()
                await wait(3) { phase == .idle }
                await pause(0.7)
                if foreignEvents == before { return check("\(name): \(what)", results.allSatisfy { $0 }, "\(results) \(end)") }
            }
            note("     NOT TESTED, somebody is using the Mac: \(name): \(what)")
        }

        check("Fn starts with one press, the others with two", TriggerKey.allCases.allSatisfy { app.prefs.startsWithOneTap($0) == ($0 == .fn) })
        app.prefs.oneTapKeys = [.control]
        check("Control always takes two", !app.prefs.startsWithOneTap(.control))
        // What earlier versions have left behind.
        for (key, once, keys, starts) in [("fn", true, [TriggerKey.fn], true), ("fn", false, [.fn], false), ("rightCommand", true, [.rightCommand], true),
                                          ("control", nil, [.control], false), ("off", nil, [], false), (nil, nil, [.control], false)] as [(String?, Bool?, [TriggerKey], Bool)] {
            let domain = "glyph.selftest.old", defaults = UserDefaults(suiteName: domain)!
            defaults.removePersistentDomain(forName: domain)
            if let key { defaults.set(try? JSONEncoder().encode(key), forKey: "trigger") }
            if let once { defaults.set(try? JSONEncoder().encode(once), forKey: "tapsOnce") }
            let prefs = Preferences(domain: domain)
            check("keeps the shortcut of an earlier version: \(key ?? "none")", prefs.keys == keys && keys.allSatisfy { prefs.startsWithOneTap($0) == starts }, "\(prefs.keys)")
            prefs.triggers = [.control, .fn]
            check("and remembers new ones", Preferences(domain: domain).keys == [.control, .fn])
            defaults.removePersistentDomain(forName: domain)
        }

        for key in TriggerKey.allCases where key.canTapOnce {
            await scene(key, once: true, "one press starts, one finishes") {
                await tap(key)
                let starts = await started()
                await pause(0.6)
                await tap(key)
                return [starts, await wait(0.4) { phase != .recording }]
            }
            await scene(key, once: true, "two presses out of habit start once") {
                await tapTwice(key)
                await pause(0.4)
                return [phase == .recording]
            }
            await scene(key, once: true, "holding it starts, letting go finishes") {
                press(key, down: true)
                let starts = await wait(0.6) { phase == .recording }
                await pause(0.5)
                let goesOn = phase == .recording
                press(key, down: false)
                return [starts, goesOn, await wait(0.4) { phase != .recording }]
            }
            await scene(key, once: true, "together with another key it does nothing") {
                press(key, down: true)
                await pause(0.05)
                let shift = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 56, keyDown: true)!
                shift.type = .flagsChanged
                shift.flags = [key.flag, .maskShift]
                shift.post(tap: .cgSessionEventTap)
                await pause(0.4)
                press(key, down: false)
                return [await !started()]
            }
            await scene(key, once: true, "together with a media key it does nothing") {
                press(key, down: true)
                await pause(0.05)
                // Like the ones for the volume, but one that no keyboard has.
                NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                   context: nil, subtype: 8, data1: 127 << 16 | 0xA00, data2: -1)?.cgEvent?.post(tap: .cgSessionEventTap)
                await pause(0.4)
                press(key, down: false)
                return [await !started()]
            }
            await scene(key, once: false, "set to two, one does nothing and two start") {
                await tap(key)
                let nothing = await !started()
                await pause(0.4)
                await tapTwice(key)
                return [nothing, await started()]
            }
        }

        await scene(.control, .fn, once: true, "Control twice starts, Fn finishes") {
            await tapTwice(.control)
            let starts = await started()
            await pause(0.6)
            await tap(.fn)
            return [starts, await wait(0.4) { phase != .recording }]
        }
        await scene(.control, .fn, once: true, "Fn starts, Control finishes") {
            await tap(.fn)
            let starts = await started()
            await pause(0.6)
            await tap(.control)
            return [starts, await wait(0.4) { phase != .recording }]
        }
        await scene(.control, .fn, once: true, "Control still takes two") {
            await tap(.control)
            return [await !started()]
        }
        await scene(.control, .fn, once: true, "holding Fn still works") {
            press(.fn, down: true)
            let starts = await wait(0.6) { phase == .recording }
            await pause(0.5)
            press(.fn, down: false)
            return [starts, await wait(0.4) { phase != .recording }]
        }
        await scene(.control, .fn, once: true, "both together do nothing") {
            press(.control, down: true)
            await pause(0.05)
            press(.fn, down: true, with: .maskControl)
            await pause(0.4)
            press(.fn, down: false, with: .maskControl)
            press(.control, down: false)
            return [await !started()]
        }
        await scene(.option, .rightOption, once: true, "the right key starts once") {
            await tap(.rightOption)
            let starts = await started()
            await pause(0.4)
            return [starts, phase == .recording]
        }
        await scene(.option, .rightOption, once: true, "the left key takes two") {
            await tap(.option)
            let nothing = await !started()
            await pause(0.4)
            await tapTwice(.option)
            return [nothing, await started()]
        }

        // The way it is in a password field.
        let other = Process()
        other.executableURL = Bundle.main.executableURL
        other.arguments = ["--hide-keys"]
        try? other.run()
        await wait(3) { IsSecureEventInputEnabled() }
        await scene(.rightCommand, once: true, "takes two while keys are hidden") {
            await tap(.rightCommand)
            let nothing = await !started()
            await pause(0.4)
            await tapTwice(.rightCommand)
            return [nothing, await started()]
        }
        await scene(.fn, once: true, "takes one even then") {
            await tap(.fn)
            return [await started()]
        }
        check("keys were hidden all the time", IsSecureEventInputEnabled())
        other.terminate()
    }
}
