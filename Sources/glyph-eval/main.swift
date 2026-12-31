// Developer tool: glyph-eval asr <model dir> <data.json> [vocabulary] | follow <model dir> <data.json> | polish <model dir> <lines.txt>
import AVFoundation
import Foundation
import GlyphCore
import QwenASR

setvbuf(stdout, nil, _IOLBF, 0)
func readSamples(_ path: String) throws -> [Float] {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
    precondition(file.processingFormat.sampleRate == 16_000, "expected 16 kHz")
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

let args = CommandLine.arguments
let clock = ContinuousClock()
switch args.dropFirst().first {
case "asr":
    struct Row: Codable { var path: String; var ref: String; var src: String; var hyp: String?; var dt: Double? }
    let data = URL(fileURLWithPath: args[3])
    var rows = try JSONDecoder().decode([Row].self, from: Data(contentsOf: data))
    let vocabulary = args.count > 4 ? args[4] : ""
    let base = data.deletingLastPathComponent().path
    let run: ([Float]) async throws -> String
    if args[2].hasPrefix("apple:") {
        let apple = AppleTranscriber(locale: Locale(identifier: String(args[2].dropFirst(6))))
        let words = vocabulary.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        run = { try await apple.transcribe(samples: $0, vocabulary: words) }
    } else {
        var loaded: Qwen3ASRModel!
        print("load", try await clock.measure {
            loaded = try await Qwen3ASRModel.fromModelDirectory(URL(fileURLWithPath: args[2]))
        })
        let model = loaded!
        run = { model.transcribe(samples: $0, context: vocabulary).text }
    }
    _ = try await run(try readSamples(base + "/" + rows[0].path))
    for i in rows.indices {
        let samples = try readSamples(base + "/" + rows[i].path)
        let dt = try await clock.measure { rows[i].hyp = try await run(samples) }
        rows[i].dt = Double(dt.components.attoseconds) / 1e18 + Double(dt.components.seconds)
    }
    try JSONEncoder().encode(rows).write(to: URL(fileURLWithPath: base + "/swift_out.json"))
case "follow":
    // glyph-eval follow <model dir> <data.json>: reads along as in a dictation, every pass with the
    // one before as its draft, and compares it with a pass that starts from nothing.
    struct Clip: Codable { var path: String }
    let data = URL(fileURLWithPath: args[3]), base = data.deletingLastPathComponent().path
    let model = try await Qwen3ASRModel.fromModelDirectory(URL(fileURLWithPath: args[2]))
    var passes = 0, different = 0, final = 0, with = Duration.zero, without = Duration.zero
    for clip in try JSONDecoder().decode([Clip].self, from: Data(contentsOf: data)) {
        let samples = try readSamples(base + "/" + clip.path)
        var draft: [Int] = []
        for end in stride(from: 12_800, to: samples.count + 16_000, by: 16_000) {
            let heard = Array(samples.prefix(end))
            var a = "", b = ""
            with += clock.measure {
                let pass = model.transcribe(samples: heard, draft: draft)
                (a, draft) = (pass.text, pass.tokens)
            }
            without += clock.measure { b = model.transcribe(samples: heard).text }
            passes += 1
            if a != b { different += 1 }
            if a != b, end >= samples.count { final += 1; print("\(clip.path) after \(Double(end) / 16_000)s\n   with    \(a)\n   without \(b)") }
        }
    }
    print("\(passes) passes, \(different) different, \(final) of them at the end, \(with / passes) with a draft, \(without / passes) without")
case "polish":
    let polisher = try await TextPolisher.load(from: URL(fileURLWithPath: args[2]))
    _ = try polisher.polish("你好")
    for line in try String(contentsOfFile: args[3], encoding: .utf8).split(separator: "\n").map(String.init) {
        var answers: [String] = []
        var final = ""
        let dt = clock.measure {
            final = TextNormalizer.normalize(TextNormalizer.stripFillers(PolishGate.tidy(TextNormalizer.decimals(line)) { step, body in
                let answer = try? polisher.polish(body, as: step == .correct ? TextPolisher.correct : TextPolisher.tidy)
                answers.append("\(step) \(PolishGuard.accepts(raw: body, polished: answer ?? "") ? "accept" : "REJECT") \(answer ?? "-")")
                return answer
            }))
        }
        print("\(dt)\n   raw   \(line)\n   llm   \(answers.isEmpty ? "skipped" : answers.joined(separator: " | "))\n   final \(final)")
    }
case "ask":
    // glyph-eval ask <model dir> <prompt.json> <lines.txt>: tries another prompt.
    let polisher = try await TextPolisher.load(from: URL(fileURLWithPath: args[2]))
    let prompt = try JSONDecoder().decode(TextPolisher.Prompt.self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))
    _ = try polisher.polish("你好", as: prompt)
    for line in try String(contentsOfFile: args[4], encoding: .utf8).split(separator: "\n").map(String.init) {
        var answer = ""
        let dt = try clock.measure { answer = try polisher.polish(line, as: prompt) ?? "-" }
        let isFine = PolishGuard.accepts(raw: line, polished: answer)
        print("\(dt)\n   raw   \(line)\n   llm   \(isFine ? "accept" : "REJECT") \(answer)\n   final \(isFine ? answer : line)")
    }
default: print("usage: glyph-eval asr|follow|polish …")
}
