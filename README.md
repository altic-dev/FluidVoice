# FluidVoice

<p align="center">
  <a href="https://github.com/altic-dev/FluidVoice/stargazers"><img src="https://img.shields.io/github/stars/altic-dev/FluidVoice?style=social" alt="GitHub stars"/></a>
  <a href="https://github.com/sponsors/altic-dev"><img src="https://img.shields.io/badge/Sponsor-GitHub%20Sponsors-ea4aaa?logo=githubsponsors&logoColor=white" alt="Sponsor FluidVoice"/></a>
  <a href="https://x.com/fluidvoiceapp"><img src="https://img.shields.io/badge/X-%40fluidvoiceapp-black?logo=x&logoColor=white" alt="X @fluidvoiceapp"/></a>
  <br />
  <a href="#supported-models"><img src="https://img.shields.io/badge/Speech-Fluid%20Speech%20Pro%20%7C%20Mini%20%7C%20Pico-blue" alt="Fluid Speech Pro, Mini and Pico"/></a>
  <a href="#fluid-intelligence"><img src="https://img.shields.io/badge/Cleanup-Fluid%201.1%20Ripple%20%7C%20Splash-blue" alt="Fluid 1.1 Ripple and Splash"/></a>
  <br /><br />
  <a href="https://trendshift.io/repositories/16601?utm_source=repository-badge&utm_medium=badge&utm_campaign=badge-repository-16601" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/repositories/16601" alt="altic-dev%2FFluidVoice | Trendshift" width="250" height="55"/></a>
</p>

**Free, open-source, offline voice-to-text dictation and local meeting transcription for macOS.** Dictate into any Mac app on Apple Silicon or Intel, clean up transcripts on-device with local AI, and record meetings with speaker labels, with no bot and no cloud required.

This repository hosts the GPLv3 **macOS app** (macOS 15 Sequoia and later). FluidVoice is also available for iPhone, Windows, and Linux via the downloads below.

[Official Website (fluidvoice.com)](https://fluidvoice.com) · [Download for Mac](https://fluidvoice.com/fluid/get) · [Latest Releases](https://github.com/altic-dev/FluidVoice/releases/latest) · [Speech Models on Hugging Face](https://huggingface.co/FluidVoice-Labs) · [FluidVoice Meetings](https://fluidvoice.com/meet) · [Discord](https://discord.gg/VUPHaKSvYV)

> [!WARNING]
> **fluidvoice.org is not affiliated with, operated by, or endorsed by FluidVoice or Altic.** Its claims to be our official website are unauthorized. Please report misleading search results to your search provider.
>
> Our only official domains are **[fluidvoice.com](https://fluidvoice.com)**, **altic.dev**, and **fluidvoice.app**, and official binaries are published on [GitHub Releases](https://github.com/altic-dev/FluidVoice/releases).

## Download and Install

| Platform | Status | Download |
| --- | --- | --- |
| **macOS** | Available (macOS 15+) | [Download FluidVoice for Mac](https://fluidvoice.com/fluid/get) |
| **iPhone** | TestFlight beta | [Join the iPhone beta](https://fluidvoice.com/ios) |
| **Windows** | Beta | [Get the Windows beta](https://fluidvoice.com/windows) |
| **Linux** | Early beta | [Get the Linux beta](https://fluidvoice.com/linux) |
| **Android** | In progress | [Join the Android waitlist](https://fluidvoice.com/fluid/waitlist) |

### macOS installation and requirements

Install via Homebrew or download the latest `.dmg` from [GitHub Releases](https://github.com/altic-dev/FluidVoice/releases/latest):

```bash
brew install --cask fluidvoice
```

- **System:** macOS 15 (Sequoia) or later.
- **Hardware:** Fluid Speech, Qwen3 ASR, Parakeet, Nemotron, Cohere Transcribe, and local Fluid Intelligence cleanup run on **Apple Silicon**. **Intel Macs** support Whisper and Apple Speech.
- **Permissions:** Grant **Microphone** access for dictation and **Accessibility** access to insert text into other apps.
- **Offline use & storage:** Dictation works completely offline after the initial model download. Reserve disk space for your chosen [speech model](#supported-models) and optional [local cleanup model](#fluid-intelligence).

*Features and models vary by platform; the sections below describe the macOS app.*

## Features

- **100% Local Speech-to-Text** — Run [Fluid Speech](https://huggingface.co/FluidVoice-Labs), Nemotron Speech 3.5, Parakeet, Qwen3 ASR, Cohere Transcribe, Apple Speech, or Whisper directly on your Mac with zero cloud dependency.
- **On-Device AI Text Cleanup ([Fluid Intelligence](#fluid-intelligence))** — Automatically remove filler words and false starts, format lists, and apply per-app writing styles locally, or bring your own cloud AI provider (OpenAI, Groq, or custom endpoints).
- **Edit Mode (Beta)** — Write or rewrite text in place inside any app using the local Edit 1.1 model on Apple Silicon or your own AI provider.
- **Command Mode** — Control your Mac by voice to launch apps, run shortcuts, trigger system actions, and automate workflows.
- **Bot-Free Meeting Transcription ([FluidMeet](#fluidvoice-meetings-fluidmeet))** — Record online or in-person meetings locally with live captions, speaker labeling, summaries, export, and a local CLI for coding agents.
- **Global Hotkey & Smart Typing** — Trigger voice capture from any app, insert text directly via macOS Accessibility APIs, and optionally hold Space to mute mid-dictation.
- **Live Preview & Notch-Aware Overlay** — Real-time transcription overlay sized from minimal pill to large preview, with native MacBook notch support.
- **Custom Dictionary & Per-App Prompts** — Save names, technical jargon, instant text replacements (with experimental pronunciation training), and per-app cleanup styles.
- **Audio History, File Transcription & Global Search** — Locally transcribe audio files and voice notes, keep optional local dictation history with storage budgets and ZIP export, and search across dictations, meetings, dictionary entries, and settings.
- **Native macOS Experience** — Menu bar integration, adaptive light/dark theme, daily usage stats, and optional beta auto-updates. Every advanced feature is opt-in.

## Supported Models

These **local speech-to-text models** are built into the FluidVoice Mac app. Sizes are approximate and may change with updates.

| Model | Best for | Languages | Approx. size | Hardware |
| --- | --- | --- | --- | --- |
| [Fluid Speech Pro](https://fluidvoice.com/fluid/blog/fluidspeech-pro) | Highest-accuracy local dictation | [25 languages](#language-support) | 622 MiB | Apple Silicon |
| [Fluid Speech Mini](https://fluidvoice.com/labs/fluid-speech-mini) | Clear dictation in noisy environments | [25 languages](#language-support) | 650 MB | Apple Silicon |
| Fluid Speech Pico | Smallest Fluid Speech footprint | [25 languages](#language-support) | 154 MiB | Apple Silicon |
| Nemotron Speech 3.5 — Ultra Fast Low Latency | Streaming-capable multilingual dictation | ~40 languages | 668 MiB | Apple Silicon |
| Nemotron 3.5 Multilingual | Multilingual dictation | ~40 languages | 531 MiB | Apple Silicon |
| [Parakeet Flash (Beta)](https://huggingface.co/nvidia/parakeet_realtime_eou_120m-v1) | Live English dictation | English | 428 MiB | Apple Silicon |
| Parakeet TDT v3 | Fast multilingual dictation | [25 languages](#language-support) | 461 MiB | Apple Silicon |
| Parakeet TDT v2 | Fast English dictation | English | 443 MiB | Apple Silicon |
| Qwen3 ASR 1.7B | Multilingual dictation with auto language detection | 30 languages | 2.03 GiB | Apple Silicon |
| Cohere Transcribe | Multilingual dictation | [14 languages](#language-support) | 1.54 GiB | Apple Silicon |
| Apple Speech | Native macOS speech recognition | System-dependent | Built-in (macOS assets) | Apple Silicon + Intel |
| Whisper (Tiny / Base / Small / Medium / Large Turbo / Large) | Broadest language coverage & Intel Macs | Up to 99 languages | 44 MiB–1.55 GiB | Apple Silicon + Intel |

- **Fluid Speech Pro** is a 0.63B-parameter model that ranked #1 among open models under 1B parameters on the Open ASR Leaderboard at its November 2026 launch. See the [Fluid Speech Pro model card and benchmarks](https://huggingface.co/FluidVoice-Labs/fluid-speech-pro).
- **Fluid Speech Mini** in the Mac app supports 25 languages (the 253 MB figure and benchmarks in the [Mini research release](https://fluidvoice.com/labs/fluid-speech-mini) refer to the original October 2026 English release).

### Language Support

- **Fluid Speech (Pro, Mini, Pico) & Parakeet TDT v3 (25 languages):** Bulgarian, Croatian, Czech, Danish, Dutch, English, Estonian, Finnish, French, German, Greek, Hungarian, Italian, Latvian, Lithuanian, Maltese, Polish, Portuguese, Romanian, Russian, Slovak, Slovenian, Spanish, Swedish, and Ukrainian.
- **Cohere Transcribe (14 languages):** Arabic, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Mandarin, Polish, Portuguese, Spanish, and Vietnamese.

## Fluid Intelligence

Dictation runs as two independent local steps: **speech recognition** turns audio into text, and **Fluid Intelligence** optionally cleans up that text (removing fillers and false starts, formatting lists, and matching each app's writing style). No cloud account or API key is needed.

| Model | Best for | Approx. download |
| --- | --- | --- |
| **Fluid 1.1 Ripple** | Smaller, ~2x faster cleanup for lighter Macs | ~600 MB |
| **Fluid 1.1 Splash** | Higher accuracy on harder edits and corrections | ~750 MB |

- On lighter Apple Silicon Macs, **Fluid Speech Mini + Fluid 1.1 Ripple** (~1.25 GB combined) is a good starting point; the Dashboard also recommends models for your hardware.
- Ripple and Splash are research previews, so review edits before sending. Optional screen context is off by default.
- You can also use dictation with no cleanup, or connect your own cloud AI provider.

## FluidVoice Meetings (FluidMeet)

Record online or in-person meetings without a meeting bot on Apple Silicon Macs running macOS 15 or later. Recording, transcription, and automatic speaker labeling all run locally.

- **Live captions & speaker labels** — Follow meetings in real time and see who said what.
- **Local playback & editing** — Replay segments, edit transcripts, rename speakers, and merge speaker labels.
- **Meeting summaries** — Generate persistent summaries locally on your Mac or with your chosen cloud AI provider.
- **Smart meeting detection** — Select the meeting app and microphone, with start/end prompts and a cancellable stop countdown.
- **Redo & export** — Re-transcribe saved audio in another supported language, or export Markdown, plain text, and JSON with timestamps and speaker names.
- **AI assistant integrations** — Let Claude Code, Codex, and other local tools read saved meeting transcripts via FluidMeet's integration settings and local API.

### FluidVoice CLI on macOS

The bundled `fluidvoice` CLI lets you list, search, and read saved FluidMeet transcripts and summaries from your terminal, even when FluidVoice is closed. Only `meet live` needs the app open.

Symlink the bundled binary into `~/.local/bin` (adjust the source path if installed outside `/Applications`):

```bash
mkdir -p "$HOME/.local/bin"
ln -s "/Applications/FluidVoice.app/Contents/Helpers/fluidvoice" "$HOME/.local/bin/fluidvoice"
```

If `~/.local/bin` is not in your `PATH`, add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc`.

Enable access in **FluidMeet settings → Integrations** (add a coding agent skill or select **Other agents → Copy instructions**), then run:

```bash
fluidvoice status
fluidvoice meet list --since 7d
fluidvoice meet show latest
fluidvoice meet summary latest
fluidvoice meet search "next steps"
fluidvoice meet live
fluidvoice --help
```

Use `fluidvoice meet live` to follow the transcript of the meeting being recorded. Add `--json` for one JSON event per line.

### Live transcript over the local API

With the local API enabled, `GET /v1/meetings/live/stream` sends the same events as Server-Sent Events. It returns `404` when no meeting is being recorded.

```bash
curl -N http://127.0.0.1:47733/v1/meetings/live/stream
```

| Event | Meaning |
| --- | --- |
| `started`, `ended` | The meeting being streamed, by `sessionID`. |
| `status` | Whether live captions are `available`, `degraded` or `unavailable`, and why. |
| `partial` | Unfinished text. A later `partial` with the same `id` replaces it. |
| `utterance` | Final text. Replaces the `partial` with the same `id`. |
| `discarded` | The `partial` with this `id` was dropped. |

## Demos

### Command Mode — Control your Mac by voice

https://github.com/user-attachments/assets/ffb47afd-1621-432a-bdca-baa4b8526301

### Edit Mode — Write or rewrite text in any app

https://github.com/user-attachments/assets/c57ef6d5-f0a1-4a3f-a121-637533442c24

### Fluid Intelligence — On-device text cleanup

<table>
  <tr>
    <td width="50%" align="center"><b>Email Template</b></td>
    <td width="50%" align="center"><b>Flowers</b></td>
  </tr>
  <tr>
    <td width="50%"><video src="https://github.com/user-attachments/assets/36747e9d-1ea3-4d27-8d38-eaacb6d57285" width="100%"></video></td>
    <td width="50%"><video src="https://github.com/user-attachments/assets/5f6063ab-0506-4687-b825-c7bf4ab66ed6" width="100%"></video></td>
  </tr>
  <tr>
    <td width="50%" align="center"><b>Change Time & Name</b></td>
    <td width="50%" align="center"><b>Emoji</b></td>
  </tr>
  <tr>
    <td width="50%"><video src="https://github.com/user-attachments/assets/6c7a7c4c-17a8-453d-8eff-1aa1fa9f6077" width="100%"></video></td>
    <td width="50%"><video src="https://github.com/user-attachments/assets/04e00f3d-a602-448d-9bde-50b5e8f61ac6" width="100%"></video></td>
  </tr>
  <tr>
    <td width="50%" align="center"><b>Hyphens & Numbers</b></td>
    <td width="50%"></td>
  </tr>
  <tr>
    <td width="50%"><video src="https://github.com/user-attachments/assets/47175f2b-9f06-452e-b892-42488e4ba536" width="100%"></video></td>
    <td width="50%"></td>
  </tr>
</table>

## Quick Start

1. **Install and grant permissions** — Follow the [macOS installation steps](#macos-installation-and-requirements).
2. **Choose a global hotkey** — Set a shortcut in Settings to dictate from any app. See [Hotkey troubleshooting](docs/HOTKEY_TROUBLESHOOTING.md) for mouse buttons and F13–F19 keys.
3. **Pick a speech model** — Start with **Fluid Speech Pro** for accuracy, **Mini** for noisy rooms, **Pico** for the smallest download, or **Whisper** on Intel Macs.
4. **(Optional) Enable local cleanup** — Turn on **Fluid Intelligence** (Ripple or Splash) for on-device text cleanup without an API key.
5. **(Optional) Bring your own AI provider** — Add an OpenAI, Groq, or custom API key in Settings. Keys are stored in macOS Keychain (select **Always allow** when prompted).
6. **(Optional) Join beta releases** — Enable `Settings → Automatic Updates → Beta Releases` for early features.

> **Tip — Hold Space to Mute:** Enable **Settings → Dictation → Hold Space to Mute** (off by default) to pause listening during hands-free dictation without ending the recording. Hold Space to mute (muted audio is excluded from transcripts and audio history), release to resume; quick taps (≤250 ms) still type a space.

## Building from Source

```bash
git clone https://github.com/altic-dev/FluidVoice.git
cd FluidVoice
open Fluid.xcodeproj
```

Build and run in Xcode. Swift Package Manager resolves all public dependencies automatically. Under **FluidVoice → Signing & Capabilities → Automatically manage signing**, select your team (a free Personal Team works).

Or build from the command line:

```bash
# Signed Debug build (writes to DerivedData/Build/Products/Debug/FluidVoice Debug.app)
./build.sh

# Specify a team when you have certificates for multiple teams
FLUIDVOICE_DEVELOPMENT_TEAM=YOUR_TEAM_ID ./build.sh

# Unsigned fallback for CI or contributors without a signing identity
./build.sh unsigned
```

Keep launching the signed `DerivedData/Build/Products/Debug/FluidVoice Debug.app` after rebuilds so macOS preserves Accessibility permissions. Unsigned builds may require re-granting Accessibility, Screen Recording, and Microphone permissions after each rebuild.

Enable the pre-commit hook once per clone to format staged Swift files and prevent accidental team ID commits:

```bash
git config core.hooksPath .githooks
```

### Running Tests

```bash
# Signed local run
xcodebuild test -project Fluid.xcodeproj -scheme Fluid -destination 'platform=macOS'

# Unsigned CI run
xcodebuild test -project Fluid.xcodeproj -scheme Fluid -destination 'platform=macOS' CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
```

## Contributing

Contributions are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a PR; non-compliant PRs will not be reviewed or merged and may be closed.

- **Link a tracking issue** on every PR, including bug fixes and small changes (a Discussion alone is not sufficient).
- **Get approval first** for major features or UI/UX changes. Propose major features in [GitHub Discussions (Ideas)](https://github.com/altic-dev/FluidVoice/discussions/new?category=ideas), wait for maintainer approval, then link both the Discussion and tracking issue.
- **Keep PRs focused and verifiable** — one feature or fix per PR, following the PR template with reproduction steps, testing results (including any checks you couldn't run), and screenshot/video evidence (before-and-after for UI/UX changes).
- **AI-assisted contributions require human review** — a human must vet the full diff, verify behavior, and briefly state AI usage and checks performed. See [AI-assisted contribution guidelines](CONTRIBUTING.md#ai-assisted-contributions).
- **Check `git diff`** before committing and never commit personal team IDs or API keys.

## Privacy & Analytics

FluidVoice is **local-first**. Your audio, transcripts, prompts, AI responses, commands, and clipboard contents never leave your Mac.

In **Settings → Dictation → Privacy**, you can control two telemetry switches 

- **Share daily usage** — Sends a daily ping using a random ID to count active users per week.
- **Share detailed analytics** — Sends a separate installation ID, app version, platform, feature/model usage, setup progress, model downloads, text insertion speed, and hardware details. 

Turning off either switch clears its unsent reports and local ID; turning it back on generates a new ID. Analytics never include audio, transcripts, prompts, AI responses, commands, or clipboard contents.

## Support & Community

If FluidVoice is useful to you, starring the repository helps more people discover it, and you can support ongoing development and open speech model training on [GitHub Sponsors](https://github.com/sponsors/altic-dev).

- **Discord:** [Join the FluidVoice Discord](https://discord.gg/VUPHaKSvYV)
- **X:** [@fluidvoiceapp](https://x.com/fluidvoiceapp)

## License & Acknowledgments

- The **FluidVoice Mac app** is licensed under the [GNU General Public License v3.0 (GPLv3)](LICENSE) as of February 23, 2026 (earlier releases used Apache License 2.0).
- The **Fluid Speech Pro weights** are licensed under [Creative Commons Attribution 4.0 (CC BY 4.0)](https://creativecommons.org/licenses/by/4.0/).
- Fast mode for Cohere v2 and Cohere v2 Nano adapts code from Bradley Farquharson’s [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) ([MIT License](Sources/Fluid/Resources/cohere-metal-LICENSE.txt)).
