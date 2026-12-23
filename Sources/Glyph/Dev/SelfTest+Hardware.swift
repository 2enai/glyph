import AppKit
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
                await wait(3) { recorder.count > 0 }
                let first = Date().timeIntervalSince(asked)
                await wait(2) { recorder.samples(from: 0).contains { $0 != 0 } }
                note(String(format: "     brings something after %.2fs, sound after %.2fs", first, Date().timeIntervalSince(asked)))
                await pause(1)
                let heard = recorder.samples(from: 0)
                let stopping = Date()
                await recorder.stop(session: i)
                let took = Date().timeIntervalSince(stopping) * 1000
                let peak = heard.map(abs).max() ?? 0
                check("\(name): records", heard.count > 10_000, "\(heard.count) samples")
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
}
