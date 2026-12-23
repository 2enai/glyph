import AppKit
import CoreBluetooth
import GlyphCore

/// The wireless recorder, from the press of its button to the text. The radio is played by the test.
extension SelfTest {
    static func recorder() async {
        app.onPhaseChange = nil  // no floating window
        let dictation = app.dictation, audio = dictation.simulatedAudio!
        var delivered: [String] = []
        dictation.deliverOverride = { delivered.append($0); return .inserted }
        func press() { app.bean.onEvent(.started) }
        func pressAgain() { app.bean.onEvent(.stopped) }
        /// In pieces of 60 ms, after the moment the real one needs.
        func talk() async {
            await pause(0.4)
            for start in stride(from: 0, to: audio.count, by: 960) {
                app.bean.onEvent(.sound(Array(audio[start..<min(start + 960, audio.count)])))
                await pause(0.055)
            }
        }

        dictation.start()
        await wait(8) { dictation.recorder.count >= audio.count }
        dictation.finish()
        await wait(30) { !phase.isBusy }
        let expected = delivered.first ?? ""
        note("     heard: \(expected)")
        dictation.simulatedAudio = nil

        delivered = []
        press()
        check("pressing the button starts a dictation", phase == .recording)
        await talk()
        check("shows the text while talking", !dictation.liveText.isEmpty)
        pressAgain()
        await wait(20) { !phase.isBusy }
        check("the text is that of the microphone", !expected.isEmpty && delivered == [expected], "\(delivered) \(phase)")

        delivered = []
        press()
        await talk()
        dictation.cancel()
        app.bean.onEvent(.sound(audio))
        pressAgain()
        await pause(0.5)
        check("Esc drops it, and the recorder may go on", delivered.isEmpty && phase == .idle && dictation.recorder.count == 0, "\(delivered) \(phase)")

        press()
        await talk()
        app.bean.onEvent(.lost)
        await wait(20) { !phase.isBusy }
        check("losing the connection keeps what was said", delivered == [expected], "\(delivered) \(phase)")

        delivered = []
        press()
        await pause(0.1)
        pressAgain()
        await wait(5) { !phase.isBusy }
        check("pressing twice at once says nothing was heard", delivered.isEmpty && phase == .failed("没听到说话"), "\(phase)")

        press()
        await wait(6) { phase != .recording }
        check("a silent recorder is reported", phase == .failed(L("录音豆没有传来声音")), "\(phase)")

        // Talking at once: the first half second arrives only when asked for.
        let voice = Array(audio.drop { abs($0) < 0.02 }), late = 24 * 320
        var asked = 0
        func talkAtOnce(_ words: [Float]) async {
            press()
            for start in stride(from: late, to: words.count, by: 960) {
                app.bean.onEvent(.sound(Array(words[start..<min(start + 960, words.count)])))
                await pause(0.055)
            }
            pressAgain()
            await wait(20) { !phase.isBusy }
        }
        let real = dictation.fetchBeginning
        delivered = []
        dictation.fetchBeginning = { asked += 1; return [] }
        await talkAtOnce(voice)
        note("     without the beginning: \(delivered)")
        dictation.fetchBeginning = { asked += 1; await pause(0.6); return Array(voice[..<late]) }
        await talkAtOnce(voice)
        check("the beginning is put back", asked == 2 && delivered.count == 2 && delivered.last == expected, "\(asked) \(delivered)")
        delivered = []
        await talkAtOnce([Float](repeating: 0, count: late + 8_000) + voice)
        check("whoever waits is not kept waiting", asked == 2 && delivered == [expected], "\(asked) \(delivered)")
        let silence = [Float](repeating: 0, count: 16_000)
        delivered = []
        await talkAtOnce((0..<9).reduce(voice) { all, _ in all + silence + voice })
        check("a long one gets its beginning back too", asked == 3 && delivered.first?.hasPrefix(expected.dropLast()) == true, "\(asked) \(delivered)")
        dictation.fetchBeginning = real

        dictation.simulatedAudio = audio
        dictation.start()
        await pause(0.5)
        press()
        app.bean.onEvent(.sound(audio + audio))
        await wait(8) { dictation.recorder.count >= audio.count }
        pressAgain()
        check("does not disturb a dictation from the keyboard", phase == .recording && dictation.recorder.count == audio.count, "\(phase) \(dictation.recorder.count)")
        dictation.cancel()
        await connecting()
    }

    /// Glyph looks for the recorder when somebody asks, and not for long. Uses Bluetooth, but never connects.
    private static func connecting() async {
        let bean = app.bean, dictation = app.dictation, menu = NSMenu()
        bean.isBlind = true
        bean.patience = 2
        func entry() -> NSMenuItem? {
            delegate.menuNeedsUpdate(menu)
            return menu.items.first { $0.identifier?.rawValue.hasSuffix("connectRecorder") == true }
        }
        func choose() { if let entry = entry() { menu.performActionForItem(at: menu.index(of: entry)) } }

        app.prefs.bean = BeanRecord(serial: "0")
        app.startTriggers()
        await pause(1)
        check("does not look for a known recorder at launch", bean.state == .off && !bean.isLooking, "\(bean.state)")
        check("the menu offers it", entry()?.title == L("连接录音豆"), entry()?.title ?? "-")

        guard CBCentralManager.authorization == .allowedAlways else { return note("     Bluetooth is not allowed, so looking for it is not tested") }
        choose()
        check("choosing it starts looking", bean.state == .searching, "\(bean.state)")
        check("the menu can stop it", entry()?.title == L("取消连接录音豆"), entry()?.title ?? "-")
        await wait(3) { bean.isLooking || bean.state != .searching }
        guard bean.state != .bluetoothOff else { return note("     Bluetooth is off, so looking for it is not tested") }
        check("Bluetooth is looking", bean.isLooking, "\(bean.state)")
        await wait(4) { bean.state == .notFound }
        check("gives up after a while", bean.state == .notFound && !bean.isLooking, "\(bean.state)")
        check("and says so", phase == .notice(L("没找到录音豆。放近一点，或先和手机断开，再连一次")), "\(phase)")
        await wait(4) { phase == .idle }
        check("the message leaves", phase == .idle, "\(phase)")

        choose()
        await wait(2) { bean.isLooking }
        choose()
        check("choosing it again stops looking", bean.state == .off && !bean.isLooking && phase == .idle, "\(bean.state) \(phase)")

        choose()
        bean.stage(.ready)
        check("says when it is connected", phase == .notice(L("录音豆已连接")), "\(phase)")
        check("then the menu lets go of it", entry()?.title == L("断开录音豆"), entry()?.title ?? "-")
        bean.lost()
        await pause(3)
        check("does not go after a lost one", bean.state == .off && !bean.isLooking && phase == .idle, "\(bean.state) \(phase)")

        bean.patience = 4
        bean.connect()
        bean.stage(.connecting)
        bean.lost()
        let paused = !bean.isLooking
        await wait(3) { bean.isLooking }
        check("one lost while connecting gets another chance", paused && bean.isLooking, "\(bean.state)")
        await wait(6) { bean.state == .notFound }
        check("but not forever, and quietly", bean.state == .notFound && !bean.isLooking && phase == .idle, "\(bean.state) \(phase)")

        choose()
        dictation.start()
        await pause(0.2)
        bean.stage(.free)
        check("no window comes up while somebody dictates", phase == .recording && delegate.window == nil, "\(phase)")
        dictation.cancel()
        bean.disconnect()
        check("and it can be let go", bean.state == .off && !bean.isLooking, "\(bean.state)")
    }
}
