# Contributing

Issues and pull requests are welcome. For anything larger than a fix, please open an issue first.

Two things guide what goes in. Nothing the user says leaves the Mac. And the interface stays quiet: a small window, no animation, gone the moment the text is in place.

## Build

```bash
scripts/build.sh            # dist/Glyph.app
scripts/build.sh --install  # and move it to /Applications
scripts/build.sh --release  # and have Apple check it, and pack it into a zip for others
```

Xcode 26 is enough, the Metal Toolchain is not needed: the script downloads the compiled MLX shaders from PyPI and checks them. When you update mlx-swift, update `METAL_URL` and `METAL_SHA` in the script as well.

Permissions are tied to the signature. With an Apple Development certificate in the keychain they survive a rebuild. If the release certificate described below is there, every build uses it, so that a build of your own and a download can replace each other.

A release needs a Developer ID certificate and a login for Apple's notary service. Both live in a keychain of their own, `~/.glyph-signing/Library/Keychains/glyph-signing.keychain-db`, and its password is in the login keychain as `glyph-signing`. That way a release never stops to ask for a password.

## Layout

| Folder | What is in it |
| --- | --- |
| `Sources/Glyph/App` | start, menu bar, state, preferences |
| `Sources/Glyph/Dictation` | one dictation from microphone to text field, and the floating window |
| `Sources/Glyph/Triggers` | keyboard shortcut, external buttons, and the soundcore Work recorder |
| `Sources/Glyph/Settings` | the settings window, one file per page |
| `Sources/Glyph/Brand` | the ink ring and the icons made from it |
| `Sources/Glyph/Dev` | self-test and developer commands |
| `Sources/GlyphCore` | logic without models or windows: tap detection, focus rules, splitting long speech, checking edits, downloads, the language of the recorder |
| `Sources/QwenASR` | Qwen3-ASR and the tidying model, partly from mlx-audio-swift |
| `Sources/glyph-eval` | command line tool that measures recognition errors |

`DictationController` is the place to start reading. A dictation is recorded by `AudioRecorder`, recognized and tidied by `SpeechService`, and delivered by `TextInserter`, which asks `FocusPolicy` whether there is a text field.

### What the model does, and what code does

Whatever takes understanding is left to the model: which words are fillers, what somebody meant to say after "no wait". Please do not add lists of phrases for that, improve the prompts and examples in `TextPolisher` instead. Whatever has one right answer is plain code, such as the full stop that a user has switched off. Code also has the last word: `PolishGuard` compares every answer with what was said, and if in doubt the user's own words stay.

After `scripts/build.sh`, `swift run -c release glyph-eval polish <model folder> <lines.txt>` shows what the model answers, what the guard says and what comes out.

## Test

```bash
swift test
```

This covers `GlyphCore` and runs on every pull request. Everything that involves macOS is covered by the self-test, which uses the installed app the way a person does. It presses the shortcut, types into a test window and into real apps, and clicks through the settings.

```bash
scripts/selftest.sh                   # everything, about five minutes
scripts/selftest.sh typing settings   # some sections
```

| Section | Checks |
| --- | --- |
| `endurance` | many dictations in a row, cancelling, time limit, changing engines |
| `overlap` | the next dictation before the last one is done, Esc in between, and the clipboard |
| `recorder` | dictating through a soundcore Work recorder, which is simulated. Looking for one uses Bluetooth but never connects |
| `menu` | every line of the menu bar menu that does not open a window |
| `keys` | Fn, right Command and right Option, with one press, two, and held, and two shortcuts at once. No other app sees the presses. What you type or click meanwhile makes it try again |
| `update` | replacing a copy of Glyph with a newer one, and refusing what is changed, older or from somebody else. Needs a signing certificate |
| `hardware` | every microphone, a silent one, permissions, loading models. `GLYPH_MIC=<name>` tests only that one |
| `speed` | nothing, it only measures, and runs only when you name it |
| `typing` | the shortcut in all variants, and nine kinds of focus |
| `apps` | TextEdit, Terminal, Chrome and VS Code, each with an empty profile |
| `settings` | every control in the settings window, and what the menu bar menu opens |
| `words` | only adding a word from the menu bar icon, which is part of `settings` |

It needs Glyph in `/Applications` with its permissions and models. The last four sections use the screen: leave the keyboard and mouse alone, and they stop by themselves if another app comes to the front. Your settings and history are not touched.

To try audio files without any of that:

```bash
/Applications/Glyph.app/Contents/MacOS/Glyph --simulate recording.wav   # 16 kHz mono
scripts/demo.sh   # films docs/dictation.gif again from dist/Glyph.app, needs ffmpeg
```

Set `GLYPH_ENGINE` to `qwenSmall` or `apple` to use another engine.

## Interface texts

The Chinese text in the source is the key, and `Resources/en.lproj/Localizable.strings` holds the English. A test fails when one is missing. Use `L("…")` for anything that is passed around as a `String`; SwiftUI translates literals in `Text` and friends by itself.
