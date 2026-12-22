// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Glyph",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.33.0"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
    ],
    targets: [
        // Qwen3-ASR inference, vendored from mlx-audio-swift (MIT). See ThirdPartyNotices.md.
        .target(
            name: "QwenASR",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXFast", package: "mlx-swift"),
                .product(name: "MLXFFT", package: "mlx-swift"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(name: "GlyphCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "Glyph",
            dependencies: ["GlyphCore", "QwenASR"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "glyph-eval", dependencies: ["GlyphCore", "QwenASR"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "GlyphCoreTests", dependencies: ["GlyphCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
