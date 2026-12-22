import AVFoundation
import Speech

/// Apple's on-device recognizer (the one behind system Dictation), macOS 26 API.
public actor AppleTranscriber {
    public enum Failure: LocalizedError {
        case unsupportedLocale(String), noAudioFormat
        public var errorDescription: String? {
            switch self {
            case .unsupportedLocale(let id): String(localized: "苹果系统识别不支持 \(id)")
            case .noAudioFormat: String(localized: "苹果系统识别没有可用的音频格式")
            }
        }
    }

    private let requested: Locale
    private var resolved: Locale?

    public init(locale: Locale) { requested = locale }

    /// Resolves the locale and lets the system download its speech assets when missing.
    public func prepare() async throws {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: requested) else {
            throw Failure.unsupportedLocale(requested.identifier)
        }
        resolved = locale
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [Self.module(locale)]) {
            try await request.downloadAndInstall()
        }
    }

    private static func module(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(
            locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
            reportingOptions: [], attributeOptions: [])
    }

    /// - Parameter samples: mono 16 kHz float PCM.
    public func transcribe(samples: [Float], vocabulary: [String]) async throws -> String {
        if resolved == nil { try await prepare() }
        guard let locale = resolved, samples.count >= 1600 else { return "" }
        let transcriber = Self.module(locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = vocabulary
            try await analyzer.setContext(context)
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Failure.noAudioFormat
        }
        let input = AnalyzerInput(buffer: try Self.buffer(samples, format: format))

        async let text = transcriber.results.reduce(into: "") { $0 += String($1.text.characters) }
        let last = try await analyzer.analyzeSequence(AsyncStream { $0.yield(input); $0.finish() })
        if let last {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func buffer(_ samples: [Float], format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count))!
        input.frameLength = input.frameCapacity
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        if format == source { return input }

        let capacity = AVAudioFrameCount(Double(samples.count) * format.sampleRate / 16_000) + 1024
        guard let converter = AVAudioConverter(from: source, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
        else { throw Failure.noAudioFormat }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            status.pointee = fed ? .endOfStream : .haveData
            defer { fed = true }
            return fed ? nil : input
        }
        if let error { throw error }
        return output
    }
}
