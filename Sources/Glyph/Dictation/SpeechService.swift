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

    /// Itself, or while its model is not there, one that is.
    func usable(_ isInstalled: (ModelSpec) -> Bool) -> EngineChoice? {
        if spec.map(isInstalled) ?? true { return self }
        return Self.allCases.first { $0.spec.map(isInstalled) ?? false }
    }
}

/// Owns the models and runs one inference at a time.
actor SpeechService {
    private let store: ModelStore
    private var asr: (id: String, model: Qwen3ASRModel)?
    private var polisher: TextPolisher?
    /// Stays when the models go.
    private var prefixes: TextPolisher.Prefixes = [:]
    /// The newest pass. The next one hears the same and a little more.
    private var draft: [Int] = []
    /// What the model said during this dictation. Nothing is tidied twice.
    private var answers: [String: String] = [:]
    /// What the last words were spoken in, if the recognizer says.
    private var language: String?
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
            let polisher = try await TextPolisher.load(from: self.store.directory(.polisher), prefixes: self.prefixes)
            (self.polisher, self.prefixes) = (polisher, polisher.prefixes)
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
            language = nil
            return try await apple?.engine.transcribe(samples: samples, vocabulary: vocabulary) ?? ""
        }
        guard let model = asr?.model else { return "" }
        let context = vocabulary.joined(separator: ", ")
        let heard = model.transcribe(samples: samples, context: context, draft: draft, onPartial: onPartial, shouldStop: shouldStop)
        let text = heard.text
        draft = heard.tokens
        if !text.isEmpty { language = heard.language }
        // On near-silence the model can recite its own prompt. That is never what was said.
        let echoed = vocabulary.count >= 3 && text.hasPrefix(vocabulary.prefix(3).joined(separator: ", "))
        return echoed ? "" : text
    }

    /// Without the hesitation. Um is a word of its own in German and in Portuguese.
    func tidy(_ text: String) async -> String {
        ["German", "Portuguese"].contains(language) ? text : TextNormalizer.stripFillers(await polish(TextNormalizer.decimals(text)))
    }

    /// Tidies each sentence that needs it. A sentence the model changed too much stays as spoken.
    private func polish(_ text: String) async -> String {
        guard PolishGate.passages(text).contains(where: \.needsPolish) else { return text }
        try? await loadPolisher()
        guard let polisher else { return text }
        return PolishGate.tidy(text) { step, body in
            let question = "\(step) \(body)"
            if let known = answers[question] { return known }
            let answer = try? polisher.polish(body, as: step == .correct ? TextPolisher.correct : TextPolisher.tidy)
            answers[question] = answer
            return answer
        }
    }
    /// Nothing of a dictation stays behind, and what the passes needed goes back to the system.
    func forget() {
        (draft, answers) = ([], [:])
        Memory.clearCache()
    }

    /// Frees the models, unless something was recognized since `mark`.
    func unload(ifIdleSince mark: Int) {
        guard mark == generation else { return }
        asr = nil
        polisher = nil
        Memory.clearCache()
        // Every new model draws random weights before the real ones are loaded, and MLX keeps the
        // whole chain of draws until somebody asks for a number.
        MLXRandom.seed(0)
        malloc_zone_pressure_relief(nil, 0)
    }
    var idleMark: Int { generation }
}
