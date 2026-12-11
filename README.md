# Better Voice

[![CI](https://github.com/drkpxl/better-voice/actions/workflows/ci.yml/badge.svg)](https://github.com/drkpxl/better-voice/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform: macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple&logoColor=white)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-required-black?logo=apple&logoColor=white)

A macOS menu-bar app with two halves: on-device dictation, and meeting transcription with speakers told apart. Everything — transcription and speaker recognition — is processed locally on your Mac; your audio never leaves the machine.

> **Official builds are notarized.** The `.dmg` from [voice.baselinemakes.com](https://voice.baselinemakes.com/#download) is signed with a Developer ID and notarized by Apple, so it installs by drag-and-drop with no Gatekeeper workaround. In-app updates via Sparkle. Builds you compile yourself are **not** notarized — see [Building from source](#building-from-source).

## What it does

**Dictation** (menu bar): tap your hotkey to start and again to stop, or hold it while you talk and let go — the text is inserted at your cursor in any app, typically in under 300 ms. Esc cancels. A live transcript shows under the recording indicator while you talk: it re-transcribes on every pause, so words can sharpen as the sentence completes, and finished sentences lock in. Transcription runs on-device with Cohere Transcribe 2 Nano (MLX), built into the app, which recognizes 14 languages. Your clipboard is restored afterwards, and the last ten dictations are in the menu bar (**Recent Dictations**) in case one lands in the wrong place.

Your vocabulary fixes spellings with exact word-boundary replacement, and replacements catch words the model mishears ("Kuba needs" → "Kubernetes"). English filler words ("um", "uh") are removed by a deterministic word-list pass — no language model runs on your dictated text.

**Shortcuts**: Toggle Dictation, Start/Stop Meeting Recording, Import Meeting Recording, Transcribe Audio (returns the text), and Get Last Dictation are available in the Shortcuts app and Spotlight.

**Meetings**: drag in a recording (or ⌘N/⌘O), or record a call live with **Start Meeting Recording** / the meeting hotkey — that captures your mic and this Mac's audio output as two tracks, so your own voice is labelled as you and everyone else is told apart by voice. Better Voice transcribes and separates the speakers locally, then shows the transcript in its window as Markdown: a title, the date, duration, number of speakers and the speech engine that produced it, then each turn under a speaker heading with a `MM:SS` timestamp. **Copy** puts the whole Markdown on the clipboard; **Save…** writes it to a `.md` file wherever you choose (it remembers the last folder).

Name the speakers right on that screen: each voice gets a text field, prefilled when Better Voice recognizes it from an earlier meeting, with a couple of quotes to help you place it. The transcript updates as you type, and Better Voice remembers the voice for next time once you copy, save or finish.

A copy of every finished transcript is also written to `~/Library/Application Support/BetterVoice2/Transcripts/` (Settings → General → **Open Transcripts Folder**), and kept up to date as you rename speakers, so closing the window or quitting never loses one. Processing keeps running if you close the window — the menu bar shows progress, and you get a notification when the transcript is ready. There's no in-app library; the transcript is yours to copy or save.

## How it's put together

Transcription and diarization need no language model and have almost nothing to configure. A speech model produces the words with timings (Cohere Transcribe 2 Nano, via MLX); [FluidAudio](https://github.com/FluidInference/FluidAudio) works out who spoke when; the two are joined into speaker turns. Everything here is deterministic and reproducible, and nothing is summarized or rewritten.

## Requirements

- macOS 26 (Tahoe) or later.
- Apple silicon.

## Permissions

- **Microphone** — for dictation and live meeting recording.
- **System Audio Recording** — only for live meeting recording, to capture the other side of a call.
- **Accessibility** — to detect the dictation hotkey and type at your cursor.

## Privacy

Transcription and speaker recognition run locally on your Mac — your audio never leaves the machine. Transcripts stay on your disk, in the Transcripts folder and wherever you choose to save them. Nothing passes through our servers — we don't run any.

## Install

1. Download the `.dmg` from [voice.baselinemakes.com](https://voice.baselinemakes.com/#download).
2. Drag **BetterVoice2.app** to `/Applications`.
3. Launch it and grant the permissions it asks for (Microphone and Accessibility; System Audio Recording is requested the first time you record a meeting).

The build is notarized, so no `xattr` / Gatekeeper workaround is needed. After the first install, updates arrive in-app via Sparkle (menu bar → **Check for Updates…**).

## Building from source

Requires Xcode 26.5. From `client/`:

```
make run      # build, sign with a local dev cert, launch, tail the log
swift build   # compile only
```

**A note on signing.** Only the official builds distributed from [voice.baselinemakes.com](https://voice.baselinemakes.com/#download) are Developer-ID-signed and Apple-notarized. A build you compile yourself is signed with a local self-signed certificate — fine for running on your own machine via `make run`, but if you copy that app to another Mac, macOS Gatekeeper will flag it as coming from an unidentified developer (right-click → **Open** to bypass, or clear the quarantine flag with `xattr -cr /path/to/BetterVoice2.app`). `make run` (dev channel) also strips the Sparkle feed URL, so dev builds don't self-update.

## Acknowledgements

Better Voice stands on:

- **[FluidAudio](https://github.com/FluidInference/FluidAudio)** — on-device speaker diarization (Apache-2.0).
- **[Sparkle](https://sparkle-project.org)** — in-app updates for the official builds (MIT).
- **[Cohere Transcribe 2 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano)** — the on-device speech model (Apache-2.0), run through [mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift) (MIT).

## License

[MIT](LICENSE). Dependency licenses (Apache-2.0 for FluidAudio, MIT for Sparkle) apply to their respective code.
