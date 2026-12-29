import Foundation
import GlyphCore

/// How long the text takes after the last press, with the default model: `scripts/selftest.sh speed`.
/// Not a check. Compare the numbers before and after a change, on the same Mac, a few times in turn.
extension SelfTest {
    static func speed() async {
        let dictation = app.dictation, clip = dictation.simulatedAudio!
        if app.installed.contains(ModelSpec.asrSmall.id) { app.prefs.engine = .qwenSmall }
        var marks: [(DictationController.Phase, Date)] = [], text = ""
        app.onPhaseChange = { marks.append(($0, Date())) }  // and no floating window
        dictation.deliverOverride = { text = $0; return .inserted }
        await dictation.service.warmUpPolisher()
        try? await dictation.service.warmUp(engine: app.prefs.engine, appleLocale: app.prefs.appleLocale)

        /// The microphone goes on after the last word, so silence follows for as long as a person takes to press.
        /// `fan` is how loud the room is, compared to the voice.
        func run(_ audio: [Float], pressAfter seconds: Double, fan: Float) async -> (total: Double, polish: Double, passes: Int) {
            var rumble: Float = 0
            let level = 0.42 * fan * Loudness.rms(audio[...])
            dictation.simulatedAudio = (audio + [Float](repeating: 0, count: 16_000 * 4)).map {
                rumble = 0.97 * rumble + Float.random(in: -1...1) * level
                return $0 + rumble + Float.random(in: -0.0008...0.0008)
            }
            let before = await dictation.service.idleMark
            marks = []
            dictation.start()
            await wait(90) { dictation.recorder.count >= audio.count }
            await pause(seconds)
            let pressed = Date()
            dictation.finish()
            await wait(30) { !phase.isBusy }
            let polish = marks.first { $0.0 == .polishing }?.1, end = marks.last!.1
            return (end.timeIntervalSince(pressed), polish.map { end.timeIntervalSince($0) } ?? 0, await dictation.service.idleMark - before)
        }
        func report(_ name: String, _ audio: [Float], pressAfter seconds: Double, fan: Float = 0, times: Int) async {
            var all: [(total: Double, polish: Double, passes: Int)] = []
            for _ in 0..<times { all.append(await run(audio, pressAfter: seconds, fan: fan)); await pause(0.2) }
            all.sort { $0.total < $1.total }
            let best = all[0], median = all[times / 2]
            note(String(format: "%@, %.1fs of speech, pressed %.1fs after it:  %.0f ms at best, %.0f as a rule, %.0f of that tidying, %d passes   %@", name,
                        Double(audio.count) / 16_000, seconds, best.total * 1000, median.total * 1000, median.polish * 1000, median.passes, text))
        }
        let voice = (try? FileManager.default.contentsOfDirectory(atPath: folder))?.filter { $0.hasSuffix(".wav") }.sorted() ?? []
        for seconds in [0, 0.3, 0.4] { await report("clip", clip, pressAfter: seconds, times: 3) }
        await report("next to a fan", clip, pressAfter: 0.6, fan: 0.2, times: 3)
        for name in voice {
            guard let audio = try? DevTools.readAudio("\(folder)/\(name)") else { continue }
            let isLong = audio.count > 16_000 * 12
            for seconds in isLong ? [0.4] : [0.1, 0.8] { await report(name, audio, pressAfter: seconds, times: isLong ? 1 : 3) }
            if isLong { await report("\(name) next to a fan", audio, pressAfter: 0.6, fan: 0.2, times: 1) }
        }
        dictation.freeModels()
        await pause(1.5)
        await report("after a long break", clip, pressAfter: 0.4, times: 1)
    }
}
