import Foundation
import GlyphCore
import MLX
import QwenASR

enum EngineChoice: String, Codable, CaseIterable {
    case qwenLarge, qwenSmall, apple
    var spec: ModelSpec? {
        switch self {
        case .qwenLarge: .asrLarge
        case .qwenSmall: .asrSmall
        case .apple: nil
        }
    }
}

/// Owns the models and runs one inference at a time.
actor SpeechService {
    private let store: ModelStore
    private var asr: (id: String, model: Qwen3ASRModel)?
    private var polisher: TextPolisher?
    private var apple: (id: String, engine: AppleTranscriber)?
    private var generation = 0
    private var loading: Task<Void, Error>?

    init(store: ModelStore) {
        self.store = store
        // Buffers kept for reuse between passes; anything above goes back to the system.
        Memory.cacheLimit = 512 << 20
    }

    /// Loads the recognizer. Called at launch and again the moment recording starts, so any
    /// loading overlaps with talking.
    func warmUp(engine: EngineChoice, appleLocale: String) async throws {
        try await loadRecognizer(engine, appleLocale: appleLocale)
    }

    func warmUpPolisher() async { try? await loadPolisher() }

    /// One load at a time. While a load waits for the disk the actor lets the next caller in,
    /// and pressing the shortcut right after launch would load the same model twice.
    private func exclusively(_ load: @escaping () async throws -> Void) async throws {
        while let loading { _ = try? await loading.value }
        let task = Task {
            defer { loading = nil }
            try await load()
        }
        loading = task
        try await task.value
    }

    private func loadRecognizer(_ engine: EngineChoice, appleLocale: String) async throws {
        let isLoaded = if let spec = engine.spec { asr?.id == spec.id } else { apple?.id == appleLocale }
        if !isLoaded { try await exclusively { try await self.load(engine, appleLocale: appleLocale) } }
        // Apple's recognizer runs outside of Glyph, so the big model is only in the way.
        if engine == .apple, asr != nil {
            asr = nil
            Memory.clearCache()
        }
    }

    private func load(_ engine: EngineChoice, appleLocale: String) async throws {
        if let spec = engine.spec {
            guard asr?.id != spec.id else { return }
            asr = nil
            Memory.clearCache()
            let model = try await Qwen3ASRModel.fromModelDirectory(store.directory(spec))
            // The first pass compiles GPU kernels. Do it now rather than on real speech.
            _ = model.transcribe(samples: [Float](repeating: 0, count: 16_000), maxTokens: 4)
            asr = (spec.id, model)
        } else {
            guard apple?.id != appleLocale else { return }
            let transcriber = AppleTranscriber(locale: Locale(identifier: appleLocale))
            try await transcriber.prepare()
            apple = (appleLocale, transcriber)
        }
    }

    private func loadPolisher() async throws {
        guard polisher == nil, store.isInstalled(.polisher) else { return }
        try await exclusively {
            guard self.polisher == nil else { return }
            self.polisher = try await TextPolisher.load(from: self.store.directory(.polisher))
        }
    }

    func transcribe(
        _ samples: [Float], engine: EngineChoice, appleLocale: String, vocabulary: [String],
        onPartial: (@Sendable (String) -> Void)? = nil, shouldStop: @escaping @Sendable () -> Bool = { false }
    ) async throws -> String {
        generation += 1
        try await loadRecognizer(engine, appleLocale: appleLocale)
        guard Loudness.containsSpeech(samples) else { return "" }
        if engine == .apple {
            return try await apple?.engine.transcribe(samples: samples, vocabulary: vocabulary) ?? ""
        }
        guard let model = asr?.model else { return "" }
        let context = vocabulary.joined(separator: ", ")
        let text = model.transcribe(samples: samples, context: context, onPartial: onPartial, shouldStop: shouldStop).text
        // On near-silence the model can recite its own prompt. That is never what was said.
        let echoed = vocabulary.count >= 3 && text.hasPrefix(vocabulary.prefix(3).joined(separator: ", "))
        return echoed ? "" : text
    }

    /// Tidies each sentence that needs it. A sentence the model changed too much stays as spoken.
    func polish(_ text: String) async -> String {
        let sentences = PolishGate.sentences(text)
        guard sentences.contains(where: PolishGate.needsPolish) else { return text }
        try? await loadPolisher()
        guard let polisher else { return text }
        return sentences.map { sentence in
            guard PolishGate.needsPolish(sentence) else { return sentence }
            let body = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let tidy = try? polisher.polish(body), PolishGuard.accepts(raw: body, polished: tidy) else { return sentence }
            // Keep the space or line break that separated it from its neighbours.
            let lead = sentence.prefix { $0.isWhitespace }, trail = sentence.reversed().prefix { $0.isWhitespace }
            return lead + tidy + String(trail.reversed())
        }.joined()
    }

    /// Frees the models, unless something was recognized since `mark`.
    func unload(ifIdleSince mark: Int) {
        guard mark == generation else { return }
        asr = nil
        polisher = nil
        Memory.clearCache()
    }
    var idleMark: Int { generation }
}
