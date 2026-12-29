import AppKit
import AVFoundation
import GlyphCore
import IOKit.hid
import MLX

/// Microphones, buttons, models.
extension SelfTest {
    static func hardware() async {
        let recorder = AudioRecorder()
        for device in AudioDevices.inputs() { note("     microphone: \(device.name)") }
        // An iPhone would light up and chime. GLYPH_MIC tests only one, for example while somebody listens
        // with AirPods: opening their microphone lowers the sound.
        let only = ProcessInfo.processInfo.environment["GLYPH_MIC"]
        let devices = AudioDevices.inputs().filter { !$0.name.contains("iPhone") && (only == nil || $0.name.contains(only!)) }.map { ($0.name, String?.some($0.id)) }
        let chosen = only == nil ? nil : devices.first?.1
        for (i, (name, uid)) in ((only == nil ? [("follow system", nil), ("unplugged microphone", "missing-device")] : []) + devices).enumerated() {
            do {
                let asked = Date()
                try await recorder.start(session: i, deviceUID: uid)
                await wait(3) { recorder.brought > 0 }
                let first = Date().timeIntervalSince(asked)
                await wait(2) { recorder.samples(from: 0).contains { $0 != 0 } }
                note(String(format: "     brings something after %.2fs, sound after %.2fs", first, Date().timeIntervalSince(asked)))
                await pause(1)
                let heard = recorder.samples(from: 0), brought = recorder.brought
                let stopping = Date()
                await recorder.stop(session: i)
                let took = Date().timeIntervalSince(stopping) * 1000
                let peak = heard.map(abs).max() ?? 0
                check("\(name): records", brought > 10_000, "\(brought) samples")
                if heard.isEmpty { note("     brings nothing but zeros, is it switched on?") }
                if let names = recorder.standIn { note("     \(names.other) stood in for \(names.silent)") }
                note(String(format: "     %.2fs, peak %.4f, off after %.0f ms", Double(heard.count) / 16_000, peak, took))
            } catch { check("\(name): records", false, error.localizedDescription) }
        }
        // The next microphone takes a second to appear, and then there is none at all.
        var lost: [Int] = []
        recorder.onLost = { lost.append($0) }
        do {
            try await recorder.start(session: 50, deviceUID: chosen)
            await pause(0.5)
            recorder.loseMicrophone(failures: 3)
            await pause(0.2)
            /// Opening a microphone takes the system up to 1.5 s when it is busy.
            func goesOn(_ name: String) async {
                let before = recorder.count, asked = Date()
                await wait(6) { recorder.count > before }
                note(String(format: "     sound again after %.2fs", Date().timeIntervalSince(asked) + 0.2))
                await pause(0.8)
                check(name, recorder.count > before + 8_000 && lost.isEmpty, "\(before) \(recorder.count)")
            }
            await goesOn("goes on with the next microphone")
            recorder.loseMicrophone(deafStarts: 1)
            await pause(0.2)
            await goesOn("notices when it brings nothing")
            recorder.loseMicrophone(failures: 5)
            await pause(0.2)
            await recorder.stop(session: 50)
            let end = recorder.count
            await pause(2)
            check("does not come back after stopping", recorder.count == end)
            recorder.loseMicrophone(failures: 100)
            await pause(6)
            check("says when there is none", lost == [50], "\(lost)")
            recorder.loseMicrophone()
            await pause(0.2)
            await recorder.stop(session: 50)
        } catch { check("goes on with the next microphone", false, error.localizedDescription) }
        await silentMicrophone()
        // Letting go of a microphone too early used to crash now and then.
        for i in 100..<130 {
            try? await recorder.start(session: i, deviceUID: devices.first { $0.0.contains("MacBook") }?.1 ?? chosen)
            await pause(Double(i % 4) * 0.03)
            await recorder.stop(session: i)
        }
        check("opens and closes thirty times", true)
        check("start and stop sounds exist", NSSound(named: "Tink") != nil && NSSound(named: "Pop") != nil)

        app.learnDevice()
        await pause(0.4)
        note("     input monitoring: \(IOHIDCheckAccess(kIOHIDRequestTypeListenEvent).rawValue) (0 = granted), device page asks for it: \(app.deviceNeedsPermission)")
        app.stopLearning()
        check("learning a button can be cancelled", !app.isLearningDevice)

        // Launching and pressing the shortcut at once asks for the same model twice.
        let service = SpeechService(store: ModelStore())
        await service.unload(ifIdleSince: service.idleMark)
        let before = Memory.activeMemory
        async let first: Void? = try? service.warmUp(engine: .qwenSmall, appleLocale: "zh-CN")
        async let second: Void? = try? service.warmUp(engine: .qwenSmall, appleLocale: "zh-CN")
        _ = await (first, second)
        note(String(format: "     two loads at once: peak %.2f GB above %.2f GB, settled at %.2f GB",
                    Double(Memory.peakMemory - before) / 1e9, Double(before) / 1e9, Double(Memory.activeMemory) / 1e9))
    }

    /// The chosen microphone looks connected and brings nothing. What the next one hears comes from the
    /// file, everything else is real.
    private static func silentMicrophone() async {
        let all = AudioDevices.inputs()
        guard let own = all.first(where: { AudioDevices.input(preferring: $0.id).map(AudioDevices.kind) == .builtIn }),
              let other = all.first(where: { AudioDevices.input(preferring: $0.id).map(AudioDevices.kind) == .wired })
        else { return note("     only one microphone here, so a silent one is not tested") }
        let dictation = app.dictation, audio = dictation.simulatedAudio!, phaseChange = app.onPhaseChange
        let room = [Float](repeating: 0.0001, count: 8_000), silence = [Float](repeating: 0.0001, count: 16_000 * 20)
        app.onPhaseChange = nil  // no floating window
        var delivered: [String] = []
        dictation.deliverOverride = { delivered.append($0); return .inserted }
        dictation.start()
        await wait(8) { dictation.recorder.count >= audio.count }
        dictation.finish()
        await wait(30) { !phase.isBusy }
        let expected = delivered.first ?? "-"
        dictation.simulatedAudio = nil
        app.prefs.microphoneUID = other.id

        func told(_ silent: String, _ used: String) -> DictationController.Phase { .notice(L("\(silent) 没有声音，这次用了 \(used)")) }
        /// Talks at once and finishes when everything was said. Returns when the live text began.
        func dictate(_ voice: [Float], isMuted: Bool = true, deafStarts: Int = 0, mutedSpares: Int = 0) async -> TimeInterval {
            delivered = []
            dictation.recorder.pretend(isMuted: isMuted, deafStarts: deafStarts, mutedSpares: mutedSpares, otherVoice: voice)
            let asked = Date()
            var began = 0.0
            dictation.start()
            // The next one begins with the file when it is opened, and that may be after the first had its time.
            await wait(Double(voice.count) / 16_000 + 1 + Double(mutedSpares) * 2.5) {
                if began == 0, !dictation.liveText.isEmpty { began = Date().timeIntervalSince(asked) }
                return false
            }
            dictation.finish()
            await wait(30) { !phase.isBusy }
            return began
        }
        var began = await dictate(room + audio)
        check("a silent microphone: the Mac's own takes over", delivered == [expected], "\(delivered) \(phase)")
        check("and Glyph says so", phase == told(other.name, own.name), "\(phase)")
        note(String(format: "     text after %.2fs", began))
        await wait(4) { phase == .idle }
        began = await dictate(room + audio)
        check("the second time it goes on at once", delivered == [expected] && began < 3, "\(delivered) \(began)")
        check("and is not mentioned again", phase == .idle, "\(phase)")
        note(String(format: "     text after %.2fs", began))
        _ = await dictate(room + audio, isMuted: false, deafStarts: 20)
        check("one that brings nothing at all is replaced as well", delivered == [expected], "\(delivered) \(phase)")
        _ = await dictate(Array(silence.prefix(48_000)))
        check("nobody talks, nothing is typed", delivered.isEmpty && phase == .failed(L("没听到说话")), "\(delivered) \(phase)")

        await wait(4) { phase == .idle }
        // Whichever is silent, another one takes over.
        app.prefs.microphoneUID = own.id
        _ = await dictate(room + audio)
        check("the Mac's own is silent: \(other.name) takes over", delivered == [expected] && phase == told(own.name, other.name), "\(delivered) \(phase)")
        await wait(4) { phase == .idle }
        // What a meeting app installs really brings nothing, so there are three.
        if let virtual = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
            .first(where: { UInt32(bitPattern: $0.transportType) == kAudioDeviceTransportTypeVirtual }) {
            app.prefs.microphoneUID = virtual.uniqueID
            _ = await dictate(room + audio, isMuted: false, mutedSpares: 1)
            check("two are silent: the third takes over", delivered == [expected] && phase != .idle, "\(delivered) \(phase)")
            note("     \(phase)")
            await wait(4) { phase == .idle }
            _ = await dictate(room + audio, isMuted: false)
            check("and is asked first the next time", delivered == [expected] && phase == .idle, "\(delivered) \(phase)")
        } else { note("     no third microphone here, so two silent ones are not tested") }

        dictation.recorder.pretend(isMuted: false, otherVoice: nil)
        app.prefs.microphoneUID = nil
        dictation.simulatedAudio = audio
        dictation.deliverOverride = nil
        app.onPhaseChange = phaseChange
    }
}
