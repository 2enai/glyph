// Developer tool: glyph-eval asr <model dir> <data.json> [vocabulary] | polish <model dir> <lines.txt>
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
case "polish":
    let polisher = try await TextPolisher.load(from: URL(fileURLWithPath: args[2]))
    _ = try polisher.polish("你好")
    for line in try String(contentsOfFile: args[3], encoding: .utf8).split(separator: "\n").map(String.init) {
        var out: String?
        let dt = try clock.measure { out = try polisher.polish(line) }
        let ok = PolishGuard.accepts(raw: line, polished: out ?? "")
        let final = TextNormalizer.normalize(PolishGate.needsPolish(line) && ok ? out! : line)
        print("\(PolishGate.needsPolish(line) ? "LLM " : "skip") \(ok ? "accept" : "REJECT") \(dt)\n   raw   \(line)\n   llm   \(out ?? "-")\n   final \(final)")
    }
default: print("usage: glyph-eval asr|polish …")
}
