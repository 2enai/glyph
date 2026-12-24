import Foundation

/// The local models Glyph can use. Every file is checked against a SHA-256, so Hugging Face and
/// ModelScope are interchangeable and nothing unexpected gets loaded. The revision is for
/// Hugging Face; ModelScope always serves its newest one.
public struct ModelSpec: Sendable, Identifiable, Hashable {
    public struct File: Sendable, Hashable {
        public let path: String
        public let size: Int64
        public let sha256: String
    }
    public let id: String
    public let repo: String
    public let revision: String
    public let files: [File]
    public var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }
}

extension ModelSpec {
    public static let asrLarge = ModelSpec(
        id: "Qwen3-ASR-1.7B-8bit", repo: "mlx-community/Qwen3-ASR-1.7B-8bit",
        revision: "a8379a2e2f9e313c9292cdf1af4055ab56d50d55",
        files: [
            .init(path: "config.json", size: 7188, sha256: "1b76b3b6c655fc54595da025f7a96474ad9fa86363303fbdd61a7d8483ccfaf7"),
            .init(path: "tokenizer_config.json", size: 12487, sha256: "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c"),
            .init(path: "vocab.json", size: 2776833, sha256: "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
            .init(path: "merges.txt", size: 1671853, sha256: "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
            .init(path: "model.safetensors", size: 2463307541, sha256: "bf304b009cc7eca79283056f787b44c952d24ac22cec787b39732bba3c23c13c"),
        ])
    public static let asrSmall = ModelSpec(
        id: "Qwen3-ASR-0.6B-8bit", repo: "mlx-community/Qwen3-ASR-0.6B-8bit",
        revision: "89e96d92ba34aca20b3e29fb10cc284097d1219f",
        files: [
            .init(path: "config.json", size: 7187, sha256: "5d104a945fed08728ab010f12bf3ce5ab4d0794bba276d81bff5bd83ae9d2be0"),
            .init(path: "tokenizer_config.json", size: 12487, sha256: "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c"),
            .init(path: "vocab.json", size: 2776833, sha256: "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
            .init(path: "merges.txt", size: 1671853, sha256: "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
            .init(path: "model.safetensors", size: 1006229426, sha256: "b5bfe4abc1b4c6e58b633096682ec2b6297298add1527119936107d211adf0e8"),
        ])
    public static let polisher = ModelSpec(
        id: "Qwen3.5-2B-4bit", repo: "mlx-community/Qwen3.5-2B-4bit",
        revision: "674aaa7240b91e8012fcad5d791b7dfe5ba90207",
        files: [
            .init(path: "config.json", size: 3113, sha256: "beb7fc5a6e0405fe332821cf1a8ef7b69bb390a8c8933171647de5579debf949"),
            .init(path: "tokenizer_config.json", size: 1139, sha256: "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182"),
            .init(path: "tokenizer.json", size: 19989343, sha256: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
            .init(path: "chat_template.jinja", size: 7755, sha256: "273d8e0e683b885071fb17e08d71e5f2a5ddfb5309756181681de4f5a1822d80"),
            .init(path: "model.safetensors", size: 1722271785, sha256: "713fe7e5d3c3965f7106b0d0ee17615f7869c23c8d327996df8c1196fbcf07d5"),
        ])
    public static let all = [asrLarge, asrSmall, polisher]
}
