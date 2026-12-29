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
        await pause(0.3)  // what the passes needed is on its way back
        let start = memory()
        var waits: [Double] = []
        for _ in 0..<8 { waits.append(await whole()) }
        await pause(0.3)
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

        // Cancelled by mistake.
        delivered = []
        check("nothing said, nothing to recover", dictation.unfinished == nil || dictation.unfinished?.samples.isEmpty == false)
        dictation.start()
        await wait(8) { dictation.recorder.count >= audio.count }
        await wait(3) { !dictation.liveText.isEmpty }
        dictation.cancel()
        check("a cancelled dictation is kept", phase == .idle && dictation.unfinished?.samples.count ?? 0 >= audio.count && delivered.isEmpty)
        dictation.start()
        await pause(0.05)
        dictation.cancel()
        check("one without a word does not replace it", dictation.unfinished?.samples.count ?? 0 >= audio.count)
        let full = dictation.simulatedAudio
        dictation.simulatedAudio = Array(audio.prefix(16_000 * 8 / 10))
        dictation.start()
        await wait(3) { !dictation.liveText.isEmpty }
        dictation.cancel()
        check("nor does a short one", dictation.unfinished?.samples.count ?? 0 >= audio.count, dictation.liveText)
        dictation.simulatedAudio = full
        check("four English words weigh little", DictationController.Unfinished(samples: [], parts: [], text: "Hey Tom, can you send").weight == 5)
        dictation.recover()
        dictation.cancel()
        check("cancelling the recovery keeps it", phase == .idle && dictation.unfinished?.samples.count ?? 0 >= audio.count)
        await pause(0.3)
        dictation.recover()
        check("Esc reaches the recovery", dictation.isCancellable)
        check("recovering starts at once", phase == .recognizing && !dictation.liveText.isEmpty, "\(phase)")
        await wait(8) { !phase.isBusy }
        check("recovered in full", delivered == [expected] && prefs.history.first?.text == expected, "\(delivered)")
        // Too late: the text is being put into the app.
        dictation.deliverOverride = { delivered.append($0); dictation.cancel(); return .inserted }
        dictation.start()
        await wait(8) { dictation.recorder.count >= audio.count }
        dictation.finish()
        await wait(8) { !phase.isBusy }
        check("cancelling while it is put into the app keeps nothing half", delivered.last == expected && dictation.unfinished == nil)
        dictation.deliverOverride = { delivered.append($0); return .inserted }
        dictation.recover()
        check("only once", phase == .idle && dictation.unfinished == nil && dictation.recorder.count == 0)
        // A fan is running.
        dictation.simulatedAudio = (0..<48_000).map { _ in Float.random(in: -0.01...0.01) }
        dictation.start()
        await wait(8) { dictation.recorder.count >= 48_000 }
        await pause(1)
        dictation.cancel()
        check("noise is not kept", dictation.unfinished == nil && dictation.liveText.isEmpty, dictation.liveText)
        dictation.simulatedAudio = full
        // In the middle of a long one, of which the beginning is recognized already.
        delivered = []
        let silence = [Float](repeating: 0, count: 16_000), short = dictation.simulatedAudio
        dictation.simulatedAudio = Array((0..<8).map { _ in audio + silence }.joined())
        dictation.start()
        await wait(30) { dictation.recorder.count >= audio.count * 7 }
        dictation.cancel()
        let left = Double(dictation.unfinished?.samples.count ?? 0) / 16_000
        note(String(format: "     cancelled after %.0fs, %.0fs still to recognize, %d parts done", Double(audio.count * 7) / 16_000, left, dictation.unfinished?.parts.count ?? 0))
        dictation.recover()
        await wait(20) { !phase.isBusy }
        let times = delivered.first?.components(separatedBy: "开会").count ?? 0
        check("a long one comes back from the start", delivered.count == 1 && times >= 5, "\(delivered)")
        dictation.simulatedAudio = short
        dictation.unfinishedLimit = 0.5
        dictation.start()
        await wait(8) { !dictation.liveText.isEmpty }
        dictation.cancel()
        let kept = dictation.unfinished != nil
        check("forgotten after a while", await wait(2) { dictation.unfinished == nil } && kept)
        dictation.unfinishedLimit = 300

        delivered = []
        prefs.finalStop = false
        _ = await whole()
        check("no full stop at the end", expected.hasSuffix("。") && delivered == [String(expected.dropLast())] && prefs.history.first?.raw == nil, "\(delivered)")
        prefs.finalStop = true

        delivered = []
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

        // A Mac without settings starts with the small model, unless the large one is there from before.
        let domain = "com.2en.glyph.selftest.new"
        UserDefaults.standard.removePersistentDomain(forName: domain)
        let new = Preferences(domain: domain)
        new.keepLargeModel { _ in false }
        check("the small model is the default", new.engine == .qwenSmall, "\(new.engine)")
        new.keepLargeModel { _ in true }
        check("who has the large one keeps it", new.engine == .qwenLarge, "\(new.engine)")
        new.engine = .qwenSmall
        new.keepLargeModel { _ in true }
        check("but not after choosing the small one", new.engine == .qwenSmall, "\(new.engine)")
        UserDefaults.standard.removePersistentDomain(forName: domain)

        // The chosen model is not there, another one is.
        let store = ModelStore(root: URL(fileURLWithPath: folder + "/models")), small = ModelSpec.asrSmall
        try? FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: app.store.directory(small), to: store.directory(small))
        prefs.engine = .qwenLarge
        let second = DictationController(prefs: prefs, store: store)
        second.simulatedAudio = audio
        delivered = []
        second.deliverOverride = { delivered.append($0); return .inserted }
        second.start()
        await wait(8) { second.recorder.count >= audio.count }
        second.finish()
        await wait(20) { !second.phase.isBusy }
        check("another model steps in", delivered == [expected], "\(delivered) \(second.phase)")
        try? store.remove(small)
        second.start()
        check("without any it says so", second.phase == .failed("识别模型还没下载，打开 Glyph 设置下载"), "\(second.phase)")
        second.modelProgress = { 0.43 }
        second.start()
        check("or how far it is", second.phase == .failed("识别模型正在下载，已完成 43%"), "\(second.phase)")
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
