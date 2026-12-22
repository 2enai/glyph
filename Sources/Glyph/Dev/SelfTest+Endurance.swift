import Foundation
import GlyphCore

/// Many times in a row, and things going wrong.
extension SelfTest {
    static func endurance() async {
        app.onPhaseChange = nil  // no floating window
        let dictation = app.dictation, prefs = app.prefs, audio = dictation.simulatedAudio!
        var delivered: [String] = []
        dictation.deliverOverride = { delivered.append($0); return .inserted }
        func memory() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return Double(info.phys_footprint) / 1e9
        }
        func whole() async -> Double {
            dictation.start()
            await wait(8) { dictation.recorder.count >= audio.count }
            let end = Date()
            dictation.finish()
            await wait(20) { !phase.isBusy }
            return Date().timeIntervalSince(end)
        }

        dictation.start()  // right after launch, while models are still loading
        await wait(8) { dictation.recorder.count >= audio.count }
        dictation.finish()
        await wait(30) { !phase.isBusy }
        check("works while the model is still loading", delivered.count == 1, "\(phase)")
        let expected = delivered.first ?? ""
        note("     heard: \(expected)")
        await dictation.service.warmUpPolisher()

        _ = await whole()
        let start = memory()
        var waits: [Double] = []
        for _ in 0..<8 { waits.append(await whole()) }
        check("the recording is gone afterwards", dictation.recorder.count == 0)
        check("ten in a row, same text", delivered.count == 10 && Set(delivered).count == 1, "\(delivered)")
        note(String(format: "     after stopping %.2f-%.2fs, memory %.2f to %.2f GB", waits.min()!, waits.max()!, start, memory()))
        check("memory does not grow", memory() - start < 0.3)

        delivered = []
        for _ in 0..<8 {
            dictation.start(); await pause(0.05)
            dictation.cancel(); await pause(0.02)
        }
        dictation.start(); await pause(0.6)
        dictation.finish(); await pause(0.05)
        dictation.cancel()
        _ = await whole()
        check("start and cancel quickly, then talk", delivered == [expected], "\(delivered)")

        delivered = []
        dictation.start()
        dictation.finish()
        await wait(5) { !phase.isBusy }
        check("stopping at once says nothing was heard", phase == .failed("没听到说话") && delivered.isEmpty, "\(phase) \(delivered)")
        dictation.start()
        check("can start again while that message shows", phase == .recording)
        dictation.cancel()

        dictation.maxDuration = 1.8
        dictation.start()
        await wait(5) { phase != .recording }
        await wait(8) { !phase.isBusy }
        check("stops by itself at the time limit", delivered.count == 1, "\(delivered) \(phase)")
        dictation.maxDuration = 600

        delivered = []
        dictation.freeModels()  // what a warning from macOS leads to
        check("memory goes back when it runs short", await wait(3) { memory() < 0.8 }, String(format: "%.2f GB", memory()))
        let afterwards = await whole()
        check("works again after models were freed", delivered == [expected], "\(delivered)")
        note(String(format: "     after stopping %.2fs", afterwards))
        dictation.start()
        await pause(0.3)
        let loaded = memory()
        dictation.freeModels()
        await pause(0.1)
        check("a warning while talking waits", memory() > loaded - 0.3, String(format: "%.2f to %.2f GB", loaded, memory()))
        await wait(8) { dictation.recorder.count >= audio.count }
        dictation.finish()
        await wait(20) { !phase.isBusy }
        check("the text is the same", delivered == [expected, expected], "\(delivered)")
        check("then memory goes back", await wait(3) { memory() < 0.8 }, String(format: "%.2f GB", memory()))

        dictation.idleLimit = 1
        for (name, end) in [("cancelled", dictation.cancel), ("silent", dictation.finish)] {
            dictation.start()
            if name == "cancelled" { await wait(8) { memory() > 1 } }
            end()
            await wait(8) { !phase.isBusy }
            check("memory goes back after a \(name) dictation", await wait(6) { memory() < 0.8 }, String(format: "%.2f GB", memory()))
        }
        dictation.idleLimit = 300

        delivered = []
        dictation.start()
        await pause(0.5)
        prefs.engine = .apple
        await wait(8) { dictation.recorder.count >= audio.count }
        dictation.finish()
        await wait(20) { !phase.isBusy }
        check("changing the engine while talking", delivered.count == 1 && delivered[0].count > 3, "\(delivered) \(phase)")
        // Back and forth, so that Apple's engine is already prepared the second time.
        prefs.engine = .qwenSmall
        _ = await whole()
        let both = memory()
        prefs.engine = .apple
        _ = await whole()
        check("Apple's engine frees the big model", both - memory() > 0.5, String(format: "%.2f to %.2f GB", both, memory()))
        prefs.engine = .qwenSmall

        dictation.deliverOverride = { _ in .copied }
        prefs.livePreview = false
        prefs.keepHistory = false
        _ = await whole()
        check("copied message shows, then leaves", phase == .copied, "\(phase)")
        check("it leaves after two seconds", await wait(2.5) { phase == .idle })
        check("history off keeps nothing", prefs.history.isEmpty)
        prefs.keepHistory = true
        for i in 0..<105 { prefs.remember("第\(i)条", raw: "第\(i)条") }
        check("history keeps the last 100", prefs.history.count == 100 && prefs.history[0].text == "第104条")
    }
}
