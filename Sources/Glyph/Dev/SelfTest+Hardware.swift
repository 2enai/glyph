import AppKit
import GlyphCore
import IOKit.hid
import MLX

/// Microphones, buttons, models.
extension SelfTest {
    static func hardware() async {
        let recorder = AudioRecorder()
        for device in AudioDevices.inputs() { note("     microphone: \(device.name)") }
        // An iPhone would light up and chime.
        let devices = AudioDevices.inputs().filter { !$0.name.contains("iPhone") }.map { ($0.name, String?.some($0.id)) }
        for (i, (name, uid)) in ([("follow system", nil), ("unplugged microphone", "missing-device")] + devices).enumerated() {
            do {
                try await recorder.start(session: i, deviceUID: uid)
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
