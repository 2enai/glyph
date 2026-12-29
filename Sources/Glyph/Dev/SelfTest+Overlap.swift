import AppKit
import Carbon.HIToolbox
import GlyphCore

/// The next dictation before the last one is done, Esc in between, and the clipboard meanwhile.
extension SelfTest {
    static func overlap() async {
        app.onPhaseChange = nil  // no floating window
        let dictation = app.dictation, audio = dictation.simulatedAudio!
        var delivered: [String] = []
        dictation.deliverOverride = { delivered.append($0); return .inserted }
        func talk() async {
            await wait(8) { dictation.recorder.count >= audio.count }
            dictation.finish()
        }
        dictation.start()
        await talk()
        await wait(30) { !phase.isBusy }
        let expected = delivered.first ?? ""
        note("     heard: \(expected)")

        // Pressed again while the last text is on its way.
        delivered = []
        dictation.start()
        await talk()
        dictation.start()
        check("the next one waits", phase == .recognizing && dictation.isNextWaiting, "\(phase)")
        await wait(10) { phase == .recording }
        check("and begins by itself", phase == .recording && delivered == [expected] && !dictation.isNextWaiting, "\(phase) \(delivered)")
        await talk()
        await wait(10) { !phase.isBusy }
        check("both arrive in full", delivered == [expected, expected], "\(delivered)")

        // The same when the text was only copied, which shows a message for two seconds.
        delivered = []
        dictation.deliverOverride = { delivered.append($0); return .copied }
        dictation.start()
        await talk()
        dictation.start()
        await wait(10) { phase == .recording }
        await pause(2.4)
        check("the old message does not end it", phase == .recording, "\(phase)")
        dictation.deliverOverride = { delivered.append($0); return .inserted }
        dictation.cancel()

        dictation.start()
        await talk()
        dictation.start()
        dictation.finish()
        await wait(10) { !phase.isBusy }
        await pause(0.3)
        check("letting go before it began takes it back", phase == .idle && !dictation.isNextWaiting, "\(phase)")

        delivered = []
        dictation.start()
        await talk()
        dictation.start()
        dictation.takeBack()
        await wait(10) { !phase.isBusy }
        await pause(0.3)
        check("a shortcut meanwhile costs nothing", phase == .idle && delivered == [expected], "\(phase) \(delivered)")

        delivered = []
        dictation.start()
        await talk()
        dictation.start()
        check("Esc works while recognizing", phase == .recognizing && dictation.isCancellable)
        dictation.cancel()
        await pause(1.5)
        check("and drops both", phase == .idle && delivered.isEmpty && !dictation.isNextWaiting, "\(phase) \(delivered)")
        check("the words can be brought back", dictation.unfinished?.samples.count ?? 0 >= audio.count)
        check("after that Esc belongs to others", !dictation.isCancellable)
        dictation.deliverOverride = { delivered.append($0); check("nor while the text goes in", !dictation.isCancellable); return .inserted }
        dictation.recover()
        await wait(10) { !phase.isBusy }

        // A headset that brings zeros at first. Nobody has to hear this.
        for sound in [Sounds.start, Sounds.stop] { sound.volume = 0 }
        app.prefs.sounds = true
        dictation.simulatedAudio = [Float](repeating: 0, count: 12_800) + audio
        dictation.start()
        await pause(0.5)
        check("no start sound before the microphone hears", phase == .recording && !Sounds.start.isPlaying)
        check("then it comes", await wait(1.5) { Sounds.start.isPlaying })
        dictation.cancel()
        dictation.simulatedAudio = [Float](repeating: 0, count: 80_000)
        await wait(3) { !Sounds.start.isPlaying }
        dictation.start()
        check("a muted one does not hold it up for good", await wait(3) { Sounds.start.isPlaying })
        dictation.cancel()
        app.prefs.sounds = false
        dictation.simulatedAudio = audio

        // Links are for those who switched them on.
        let delegate = AppDelegate(app: app), link = URL(string: "glyph://start")!
        delegate.application(NSApp, open: [link])
        check("a link cannot start it unasked", !phase.isBusy && phase != .idle, "\(phase)")
        app.prefs.allowsLinks = true
        delegate.application(NSApp, open: [link])
        check("one that is allowed can", phase == .recording, "\(phase)")
        dictation.cancel()

        // Somebody locks the Mac and leaves.
        dictation.start()
        await wait(3) { !dictation.liveText.isEmpty }
        app.screenLocked()
        check("locking the Mac ends it", phase == .idle && dictation.unfinished != nil, "\(phase)")
        dictation.recover()
        app.screenLocked()
        check("but not what is on its way already", phase == .recognizing, "\(phase)")
        await wait(8) { !phase.isBusy }

        // The key with the V on it.
        func paste(_ layout: String) -> CGKeyCode? {
            let wanted = [kTISPropertyInputSourceID as String: "com.apple.keylayout.\(layout)"] as CFDictionary
            return (TISCreateInputSourceList(wanted, true)?.takeRetainedValue() as? [TISInputSource])?.first.map { TextInserter.pasteKey($0) }
        }
        for (layout, key) in [("US", 9), ("Dvorak", 47), ("DVORAK-QWERTYCMD", 9), ("French", 9), ("Russian", 9)] as [(String, CGKeyCode)] {
            check("pastes with \(layout)", paste(layout) == key, "\(paste(layout) ?? 999)")
        }

        // A clipboard of its own, so that nobody's is touched.
        let board = NSPasteboard(name: .init("com.2en.glyph.selftest"))
        func put(_ text: String) { board.clearContents(); board.setString(text, forType: .string) }
        func read() -> String? { board.string(forType: .string) }
        put("before")
        TextInserter.lend("spoken", on: board)
        await pause(0.2)
        check("an app gets the text", read() == "spoken")
        await pause(1)
        check("then the clipboard is back", read() == "before", read() ?? "-")
        TextInserter.lend("spoken", on: board)
        await pause(2)
        check("a slow app gets it too", read() == "spoken")
        await pause(1)
        check("and then it is back as well", read() == "before", read() ?? "-")
        TextInserter.lend("one", on: board)
        await pause(0.3)
        TextInserter.lend("two", on: board)
        check("two in a row", read() == "two")
        await pause(1.2)
        check("leave what was there first", read() == "before", read() ?? "-")
        TextInserter.lend("spoken", on: board)
        await pause(0.2)
        put("copied by the user")
        await pause(1.2)
        check("what somebody copies meanwhile stays", read() == "copied by the user", read() ?? "-")
        board.releaseGlobally()
    }
}
