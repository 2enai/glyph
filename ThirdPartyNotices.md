# Third-party notices

Glyph builds on the following work. Of all this, only the three files from mlx-audio-swift are in the repository. Swift Package Manager fetches the other packages, and `scripts/build.sh` gets MLX's compiled shaders from its package on PyPI. The built app contains them, with the full license texts in `Glyph.app/Contents/Resources/Licenses`.

## Code

| Project | Used for | License |
| --- | --- | --- |
| [mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift) | `Sources/QwenASR/Qwen3ASRModel.swift`, `Qwen3ASRConfig.swift`, `DSP.swift` are trimmed copies from commit ea001a1 | MIT, text below |
| [mlx-swift](https://github.com/ml-explore/mlx-swift) | GPU inference | MIT, Copyright (c) 2023 ml-explore |
| [MLX](https://github.com/ml-explore/mlx) | part of mlx-swift, and the compiled shaders. Itself contains PocketFFT, metal-cpp, JSON for Modern C++, and code by the V8 project, NVIDIA, Filipe Maia and Norbert Juffa | MIT, Copyright © 2023 Apple Inc. |
| [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) | Qwen3.5 text model | MIT, Copyright (c) 2024 ml-explore |
| [swift-transformers](https://github.com/huggingface/swift-transformers) | Tokenizers | Apache 2.0 |
| [swift-huggingface](https://github.com/huggingface/swift-huggingface), [swift-jinja](https://github.com/huggingface/swift-jinja) | used by swift-transformers | Apache 2.0 |
| [swift-asn1](https://github.com/apple/swift-asn1), [swift-collections](https://github.com/apple/swift-collections), [swift-crypto](https://github.com/apple/swift-crypto), [swift-numerics](https://github.com/apple/swift-numerics), [swift-syntax](https://github.com/swiftlang/swift-syntax) | used by the packages above | Apache 2.0 |
| [EventSource](https://github.com/mattt/EventSource) | used by swift-huggingface | MIT, Copyright 2025 Mattt |
| [yyjson](https://github.com/ibireme/yyjson) | used by swift-transformers | MIT, Copyright (c) 2020 YaoYuan |

How the soundcore Work recorder talks was worked out by [tacshi/Soundcore](https://github.com/tacshi/Soundcore) (MIT, Copyright (c) 2026 Rocky Shi), [OpenBean](https://github.com/imraywang/openbean) (Apache 2.0) and [BeanMic](https://github.com/mas-works/BeanMic) (MIT, Copyright (c) 2026 mas-works). The code in `Sources/GlyphCore` that speaks to it was written for Glyph, with their notes and code as the reference. Glyph is not affiliated with Anker, soundcore or Feishu.

### mlx-audio-swift

MIT License

Copyright (c) 2025 Prince Canuma

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## Models

Downloaded at the user's request, not bundled. All Apache 2.0, by the Qwen team, converted to MLX by mlx-community.

- [Qwen3-ASR-1.7B-8bit](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit)
- [Qwen3-ASR-0.6B-8bit](https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-8bit)
- [Qwen3.5-2B-4bit](https://huggingface.co/mlx-community/Qwen3.5-2B-4bit)
