import Foundation
import MLX
import MLXNN
import MLXLMCommon

/// Dictation-oriented generation on top of the vendored model: greedy decoding with
/// vocabulary context, token streaming and cooperative cancellation.
extension Qwen3ASRModel {
    public struct Transcript: Sendable {
        public let text: String
        public let language: String?
        public let tokenCount: Int
        /// False when decoding stopped early because `shouldStop` returned true.
        public let finished: Bool
    }

    /// - Parameters:
    ///   - samples: mono 16 kHz float PCM.
    ///   - context: free text placed in the system prompt. Qwen3-ASR biases recognition
    ///     towards words that appear here, so this is where the user's vocabulary goes.
    ///   - language: force a language, or nil to auto-detect (best for mixed zh/en speech).
    ///   - onPartial: called with the text decoded so far, at most every few tokens.
    ///   - shouldStop: polled once per token.
    public func transcribe(
        samples: [Float],
        context: String = "",
        language: String? = nil,
        maxTokens: Int = 4096,
        onPartial: ((String) -> Void)? = nil,
        shouldStop: () -> Bool = { false }
    ) -> Transcript {
        guard let tokenizer, samples.count >= 1600 else {
            return Transcript(text: "", language: nil, tokenCount: 0, finished: true)
        }

        let (features, mask, audioTokens) = preprocessAudio(MLXArray(samples))
        let inputIds = buildPrompt(numAudioTokens: audioTokens, context: context, language: language)
        let audioFeatures = getAudioFeatures(features, featureAttentionMask: mask)
        eval(audioFeatures)
        if shouldStop() { return Transcript(text: "", language: nil, tokenCount: 0, finished: false) }

        let embeds = model.embedTokens(inputIds)
        let inputEmbeds = mergeAudioFeatures(
            inputsEmbeds: embeds, audioFeatures: audioFeatures.asType(embeds.dtype), inputIds: inputIds)

        let cache = makeCache()
        // Only the last position's logits are needed, so prefill skips the LM head.
        let hidden = model(inputsEmbeds: inputEmbeds, cache: cache)
        var next = logits(hidden[0..., (-1)..., 0...])[0..., -1, 0...].argMax(axis: -1)
        asyncEval(next)

        let eos: Set<Int> = [151645, 151643]
        var tokens: [Int] = []
        var finished = false

        while tokens.count < maxTokens {
            let token = next.item(Int.self)
            if eos.contains(token) { finished = true; break }
            tokens.append(token)
            if shouldStop() { break }

            // Greedy decoding on noise can fall into a loop. Bail out once the tail repeats.
            if Self.isLooping(tokens) { finished = true; break }

            let ids = MLXArray([Int32(token)]).expandedDimensions(axis: 0)
            next = logits(model(inputIds: ids, cache: cache))[0..., -1, 0...].argMax(axis: -1)
            asyncEval(next)

            if let onPartial, tokens.count % 4 == 0 {
                let partial = parseGeneratedChunk(tokenizer.decode(tokens: tokens), forcedLanguage: language)
                // The first tokens are the "language X<asr_text>" header, not speech.
                if partial.language != nil, !partial.text.hasPrefix("language "), !partial.text.hasSuffix("\u{FFFD}") {
                    onPartial(partial.text)
                }
            }
        }

        let parsed = parseGeneratedChunk(tokenizer.decode(tokens: tokens), forcedLanguage: language)
        let isHeaderOnly = parsed.text.hasPrefix("language ") || parsed.language?.lowercased() == "none"
        return Transcript(
            text: isHeaderOnly ? "" : Self.collapseLoop(parsed.text),
            language: parsed.language, tokenCount: tokens.count, finished: finished)
    }

    private func logits(_ hidden: MLXArray) -> MLXArray {
        if let lmHead { return lmHead(hidden) }
        return model.embedTokens.asLinear(hidden)
    }

    /// True when the last tokens are one short pattern repeated many times.
    static func isLooping(_ tokens: [Int]) -> Bool {
        for period in 1...8 {
            let repeats = period == 1 ? 16 : 8
            let span = period * repeats
            guard tokens.count >= span else { continue }
            let tail = Array(tokens.suffix(span))
            if (period..<span).allSatisfy({ tail[$0] == tail[$0 - period] }) { return true }
        }
        return false
    }

    /// If decoding stopped on a loop, keep a single copy of the repeated tail.
    static func collapseLoop(_ text: String) -> String {
        let chars = Array(text)
        for period in 1...24 {
            var count = 0
            var i = chars.count - 1
            while i - period >= 0, chars[i] == chars[i - period] { count += 1; i -= 1 }
            if count >= period * 7, count >= 12 {
                return String(chars[0..<(chars.count - count)])
            }
        }
        return text
    }
}
