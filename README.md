<p align="center"><img src="docs/icon.png" width="128" alt="An ink ring above a valley in fog"></p>

<h1 align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/name-dark.png"><img src="docs/name.png" width="190" alt="Glyph"></picture></h1>

**Give voice a shape.** Voice input for the Mac that works in any app and runs entirely on your machine.

[简体中文](README.zh-CN.md)

Press Control twice, talk, press it once more. The text appears where your cursor is. Made for people who talk to their AI all day, and it works just as well for email. Speak any language [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) knows.

<p align="center"><img src="docs/dictation.gif" width="640" alt="Pressing Control twice, talking, and pressing it once more: a request to fix a web page appears in a text field, then a sentence in which Friday was corrected to Monday"></p>
<p align="center"><img src="docs/settings.png" width="640" alt="The settings window: an ink ring that starts a dictation, on a foggy background"></p>

- **Local.** Speech recognition (Qwen3-ASR) and tidying up (Qwen3.5) run on the GPU through [MLX](https://github.com/ml-explore/mlx-swift). Your voice and your text never leave the Mac.
- **Live.** Text shows up while you talk, usually final within a second after you stop.
- **Tidy, not creative.** A small language model removes fillers and keeps the corrected version when you correct yourself. Every edit is checked by plain code. If it changed what you said, your own words are used.
- **Any trigger, also several at once.** Control, Fn, Option or right Command, a foot pedal, a gamepad, a Stream Deck, a script, a soundcore Work recorder.

Needs a Mac with Apple silicon and macOS 26. The interface is in English and Chinese. It follows the system, or pick one in General.

## Install

### Download

1. Get the zip from [Releases](https://github.com/2enai/glyph/releases/latest), unpack it, and move Glyph into Applications before you open it.
2. Open it. It is signed by Marumaru, LLC and checked by Apple, so macOS only asks once whether you want to open something from the internet.

New versions show up in the menu. One click installs them, and your permissions stay.

Coming from 1.4 or older? Replace the app by hand this once. macOS then wants the permissions again: if the switch for Glyph is already on, remove Glyph from the list and add it again.

### Build it yourself

You need Xcode 26. The first build takes several minutes.

```bash
git clone https://github.com/2enai/glyph.git
cd glyph
scripts/build.sh --install
```

This puts Glyph into `/Applications`, signed with the Apple Development certificate in your keychain. Without one it gets a temporary signature, and macOS asks for the permissions again after every build.

### Set up

The **Get Started** page lists what is missing:

1. **Speech model**: click Download. It is 1.0 GB. The 1.7B model under **Recognition** is surer about English terms inside Chinese, 2.5 GB. An interrupted download continues where it stopped. Then you can click the ring and try a sentence.
2. **Microphone**: click Allow.
3. **Accessibility**: turn Glyph on in System Settings. It is needed to notice the shortcut and to put text into other apps.
4. **Dictation**: macOS may use the same shortcut for its own dictation. Change it there, or pick another key for Glyph under **General**.

After that Glyph lives in the menu bar. To get the window back, open Glyph again from Applications.

## Use

| To | Do this |
| --- | --- |
| start | press Control twice |
| finish | press Control once |
| push to talk | hold the second press, let go to finish |
| cancel | press esc |
| undo a cancel | click your words next to ↩ in the menu bar menu, within five minutes |
| copy something you said | click it in the menu bar menu. The last three are right there, 20 more under **More History** |

**Other keys.** Under **General** tick as many as you like: Control, Fn (the Globe key), Option, right Command and right Option. With Control and Fn, both start a dictation and either one finishes it. Fn starts with a single press, and so can the two on the right: press once and talk, or hold the key and let go when done. In a password field the right Command and Option keys always take two presses, because macOS hides from Glyph whether you pressed ⌘V or only ⌘. If macOS switches the input source or opens the emoji panel at the same time, Glyph shows you where to turn that off.

Where the text goes:

- **The cursor is in a text field:** it is typed there, and your clipboard is put back afterwards if macOS lets Glyph read it.
- **No text field, or a password field:** it goes to the clipboard.
- **The app does not say** (some web pages, for example): Glyph tries to type it and also leaves it on the clipboard. If nothing takes the text, it tells you to paste.

One recording can last up to ten minutes.

**The menu bar menu.** Change the microphone, the engine and the writing style there, without opening the settings.

**A silent microphone.** If the one you chose is plugged in but brings no sound, because its transmitter is off for example, Glyph goes on with another one that is connected and tells you. When it is not plugged in at all, Glyph uses the one your Mac uses.

**Vocabulary.** Add names and technical terms that often go wrong: **Vocabulary** in the menu bar menu, then **Add a Word…**. A few dozen are enough.

**Corrections.** When a word still comes out wrong, click **Correct** next to the sentence in **History** and fix it. If it was a misheard word, Glyph offers to remember it and writes it your way from then on.

**Writing style.** Under **Recognition** you can leave out the full stop at the end, for example for chat.

**Devices.** On the **Devices** page click **Connect a Button**, then press the button on your pedal, macro pad, presenter or gamepad. This needs the Input Monitoring permission, and Glyph has to be opened again after you grant it. Once a button is chosen, Glyph listens to that device only. It does not swallow the key the device sends, so if it types a character, first remap it to F13–F19.

**soundcore Work recorder.** Choose **Connect the Recorder** in the menu bar menu, then press the recorder to start and press it again to finish. Glyph never looks for it by itself, and does not use Bluetooth until you ask. While it is connected to the Mac, your phone cannot use it. Newer firmware accepts only one owner, so a recorder that is bound to an account in another app has to be unbound there first, which can erase the recordings on it. Export them before. Glyph is not affiliated with Anker or soundcore.

**Scripts.** Turn on **Let links control Glyph** on the **Devices** page. Then open `glyph://toggle`, `glyph://start`, `glyph://finish` or `glyph://cancel`, for example with `open -g glyph://toggle`.

## Models

| Engine | Errors, synthetic speech | Errors, real speech | Download |
| --- | --- | --- | --- |
| Qwen3-ASR 1.7B | 1.9% | about 13.5% | 2.5 GB |
| Qwen3-ASR 0.6B (default) | 4.2% | 13.3% | 1.0 GB |
| Apple's recognizer | 24.5% | 36.4% | none |

This is the hard case: people who switch between English and Chinese in the middle of a sentence, with errors counted per English word and Chinese character. The samples are small, 14 synthetic sentences and 40 recordings from the [ASCEND](https://huggingface.co/datasets/CAiRE/ASCEND) corpus, so use the numbers to compare engines and not as a benchmark.

Tidying up uses Qwen3.5 2B, another 1.7 GB. It is optional.

On an M1 Pro, 6 to 8 seconds of speech take 0.4 to 1.5 seconds after you stop. With tidying up, the 1.7B model uses about 4.3 GB of memory and the 0.6B model about 2.9 GB. It is freed after five minutes without use, or as soon as you stop talking when macOS runs short of memory. Loading the models again takes about two seconds and happens while you talk. On a Mac that is out of memory it can take more than ten.

## Privacy

- Audio stays in memory and is dropped as soon as it is recognized. After a cancel or an error it is kept for five minutes, so that you can recover it. What you record with a soundcore Work also stays on the recorder.
- Nothing you say leaves the Mac, and text that Glyph puts on the clipboard is not offered to your other devices.
- Glyph goes online to download models, from Hugging Face or ModelScope. It asks both which one is faster, unless you choose one under **Recognition**. Every file is checked against a SHA-256 in the source code. Language files for Apple's recognizer are downloaded by macOS.
- Once a day Glyph asks GitHub for the newest version. You can turn that off under **General**. An update is installed only when you click it, and only if it is signed by the same developer. A Glyph without a certificate opens the download page instead.
- The shortcut listener looks at the trigger key, esc, and whether any other key or mouse button was pressed. It does not record which one.
- The last 100 texts are kept on this Mac, together with what you said before it was tidied up. They are not encrypted. You can turn that off under **General**.
- Links that start a recording are ignored until you allow them, because any app or web page could open one.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how the code is laid out and how to test it.

## License

[MIT](LICENSE). Parts of the speech recognition code come from [mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift), also MIT. The models are Apache 2.0. Details are in [ThirdPartyNotices.md](ThirdPartyNotices.md).
