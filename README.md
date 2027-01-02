# Hjärna Talk (HT)

A personal macOS immersion studio for working with Mandarin and Russian listening material, with Finnish, Swedish, and English as translation targets. Written in Swift, AppKit, and SwiftUI (with AI-assisted development) for one user's sentence-mining workflow — not a general-purpose commercial app.

![Hjärna Talk main workspace](screenshot1.png)

![Hjärna Talk Multi-Window Study Flow](screenshot2.png)

**Multi-window study flow:**

- **System Audio capture (`Hjärna Talk 1`, right):** Captures a Mandarin line from YouTube (`这个视频告诉我们...`) and breaks it down into words, radicals, and component meanings (`Structure:`).
- **One-click lookup (`Safari`, left):** Clicking **`诉`** (*sù* — sue/plead) inside **`告诉`** (*gàosu* — tell) launches a direct search leading straight into a Chinese courtroom drama (*《心诉》* *Sentencing*).
- **Live pronunciation scratchpad (`Hjärna Talk 2`, foreground):** A second independent workspace window tests speaking related terms aloud (`律师，老师` — *lawyer, teacher*, `83%` confidence) and inspects their shared **`师`** (*shī* — master/specialist) root without disturbing the main transcript.

![Hjärna Talk Phrase Vault Sound & Tone Search Highlighting](screenshot4.png)

- **Phrase Vault Sound & Tone Search (`screenshot4.png`):** Searching **`意`** (*yì*) with **Sound** + **Other tones** enabled highlights every exact character, homophone, and cross-tone match (`一` *yī*, `以` *yǐ*, `已` *yǐ*, `意` *yì*, `议` *yì*, `艺` *yì*) in bold gold across all matching phrases, alongside live character/radical decomposition in the main window.

### End-to-End Study Loop (`左右` — "Left & Right" → "Around / Approximately")

| **1. Live YouTube Audio Capture** | **2. Pronunciation Mirror, Radicals & Etymology** | **3. One-Click Native YouTube Immersion** |
| :---: | :---: | :---: |
| ![Live YouTube audio capture of 一个月3000块左右](screenshot5-about1.png) | ![Hanzi Explorer, AI etymology, and second HT window for speaking](screenshot6-about2.png) | ![One-click YouTube search for 左右](screenshot7-about3.png) |
| **System audio tap (`⌘R`)** captures **`一个月3000 块左右`** straight from a YouTube lesson with the timestamp locked (`0:01:05`). Area B translates *"About 3000 yuan a month"*, while Area C splits **`左右`** literally as *"left and right"*. | Open a **second HT window** to test speaking the line yourself via **Pronunciation Mirror**, inspect **左** (`ナ + 工`) and **右** (`ナ + 口`) in **Hanzi Explorer**, and check an AI etymology note explaining how *left hand + right hand* evolved into *"around / approximately"*. | Click **`左右`** in Area C to jump straight to YouTube results—surfacing native Shorts (*"举起你拿筷子的手！那就是右手！"* — *"Raise the hand you hold chopsticks with! That's the right hand!"*) to lock the character into visual memory. |

### Screen Region OCR (`⌥⌘§`)

![Screen Region OCR capturing 否決權 from a Taiwan Bar video](screenshot8-ocr.png)

Drag-selecting any on-screen text with **`⌥⌘§`** runs off-main-thread `ScreenCaptureKit` + `Vision` OCR (`zh-Hans`, `zh-Hant`, `ru-RU`, `en-US`)—pulling stylized Traditional Chinese graphics like **`否決權`** (*"Veto power"*) straight from a Taiwan Bar (*臺灣吧*) video into Area A for instant translation and radical breakdown.

## Overview

HT turns played audio into a three-area desktop workspace without reaching for the mouse:

- **Zero-mouse sentence mining.** A global hotkey grabs selected text from anywhere on macOS, or captures System Audio / microphone dictation into Area A using `SFSpeechRecognizer` and ScreenCaptureKit's process tap.
- **Offline-first translation.** Area B defaults to Apple's on-device `Translation` framework. Nothing contacts a cloud service unless you explicitly press the manual AI button (`⌘⇧A`), which sends one OpenRouter request to compare an alternative translation against the local one. No automatic cloud calls, no retries, results cached by text hash.
- **Honest acoustic pronunciation feedback.** In microphone mode only, HT reads `SFTranscriptionSegment` confidence and competing alternatives to underline words whose recognition was ambiguous and show what the recognizer thought it heard. This is a hint derived from dictation confidence, not a phonetic score or accent assessment.

Core loop: hear a phrase in YouTube/Safari → capture it → read the breakdown and translation → save it to a Phrase Vault playlist with the exact source timestamp.

## Core Features

### Capture and 3-area breakdown

The menu bar's **Keyboard Shortcuts…** button opens an in-app reference ordered by behavior, with a scope filter for Global, HT Main, Phrase Vault, and TV Display.

| Shortcut | Action |
| --- | --- |
| `Option+§` | Capture selected text into Area A (or activate HT and focus Area A if nothing is selected) |
| `Option+Command+§` (`⌥⌘§`) | Screen Region OCR (also the viewfinder button in Area A): drag over a screen region to read Chinese, Russian, or English text offline into Area A (`Esc` or right-click cancels) |
| `⌘M` (HT Main focused) | Toggle microphone dictation (Pronunciation Mirror) |
| `⌘M` (outside HT Main) | Toggle System Audio capture, inserting at the caret in Area A |
| `⌥M` (any app while HT runs) | Toggle the active HT Main microphone (start when off, stop when on; claims macOS `µ` typing while HT runs) |
| `⌘R` (pill ON, outside HT Main) | Start/stop a timestamped YouTube spot capture |
| `⌘↩` (while a capture save is pending) | Save the captured phrase with its YouTube timestamp |
| `⌘⇧A` (HT Main focused) | One-time manual OpenRouter translation into Area B |
| `⌘A` (HT Main, outside text boxes) | Speak Area A (keeps native Select All while editing text) |
| `⌘B` (HT Main focused) | Speak Area B |
| `⌥A` / `⌥B` (any app while HT runs, including Area A/B edit mode) | Speak Area A / Area B of the active HT Main window (claims macOS `å` / `∫` typing while HT runs) |
| `⌥←` / `⌥→` (Safari, HT Main, Phrase Vault, or TV Display) | Scrub Safari YouTube playback by ±1 s, even while Area A is being edited (also available as `-1s` / `+1s` buttons beside the clock) |
| `⌥Space` (Safari, HT Main, Phrase Vault, or TV Display) | Toggle YouTube Play/Pause (watch and Shorts), even while Area A is being edited |
| `Space` (outside text boxes, HT Main / Phrase Vault) | Toggle YouTube Play/Pause (watch and Shorts); types normally in text boxes |
| `←` / `→` (chunk step mode) | Step through Area C tokens in sync with Area A |
| `⌘X` (HT Main, no text selection) | Clear All (with confirmation) |

![Hjärna Talk Global Keyboard Shortcuts](screenshot3.png)

- **Area A** — the captured phrase. In chunk step mode, `←`/`→` advances through Area C tokens and highlights the corresponding span in Area A; `Esc` exits step mode.
- **Area B** — translation in the selected target language, on-device by default. If Apple's language pack is missing for a pair, HT says so instead of silently falling back to the network. A manual AI translation replaces Area B once so you can compare it with the offline result.
- **Area C** — Mandarin radical/compound token breakdown (with pinyin, HSK level, and built-in character/word data) or Russian case/ending and preposition-pattern grammar analysis. Includes word exploration and drill/training views.

### Safari YouTube integration

Reads the active Safari YouTube tab via Apple Events/JavaScript (`SafariYouTubeTimestampService`), preferring the actively playing or visible `<video>` element so preloaded Shorts do not shadow the real player. Video IDs are parsed from `youtu.be/<id>`, `watch?v=<id>`, `/shorts/<id>`, `/embed/<id>`, `/live/<id>`, and `/v/<id>`, and normalized to `https://www.youtube.com/watch?v=<id>&t=<seconds>s` so links work for Shorts as well as regular videos.

- A slim row above Area A holds a compact `⌘R` toggle pill (OFF by default), the selected Target Playlist dropdown, and a live monospaced YouTube clock (`mm:ss / mm:ss`, polled every 1.5 s while HT Main is visible).
- The global `⌘R` hotkey is registered only while the pill is ON and no HT Main window is key, so Safari Reload and other apps keep normal `⌘R` behavior when the pill is OFF.
- Pressing `⌘R` while armed snapshots Safari's exact `floor(currentTime)` (no offset), clears Areas A and B (preserving notes), stops active HT speech and pauses any playing Phrase Vault playlist in place, then starts System Audio capture and live-transcribes into Area A. Pressing `⌘R` or `⌘M` again stops capture normally.
- When capture stops with non-empty Area A and a captured start time, a `Save @ mm:ss (⌘↩)` pill appears. Clicking it or pressing `⌘↩` saves Area A, notes, and the timestamped YouTube URL to the selected playlist. The pending save is cleared by saving, replacing/clearing Area A, starting a new capture, recognition failure/empty result, or closing the window.
- The toolbar's "Capture paused YouTube spot" button saves the exact paused position with the current phrase without needing the pill.
- Plain `⌘M` System Audio capture is unchanged: no YouTube timestamp lookup and no `⌘R` pill involvement.

### Pronunciation Mirror (`⌘M` mic dictation)

With HT Main focused, `⌘M` toggles microphone dictation. HT evaluates live (partial and final) `SFTranscriptionSegment`s, recording each substring, its range in Area A, confidence, and distinct top alternatives. Every mic segment gets a hover tooltip (`Heard: … · <confidence> · Also close: …`, or `confidence n/a` when Apple supplies no score); a subtle dotted amber underline and a compact `Heard: …` feedback row flag ambiguous words when `alternatives.count > 1` or `0 < confidence < 0.75`. When no word crosses that threshold, a quiet status line shows the segment count and confidence range so the indicator's state is visible without hovering.

Mic dictation prefers Apple's on-device recognizer with the `.dictation` task hint when the selected locale supports it. This works through the same `SFSpeechRecognizer` locale path for any supported language (Mandarin, Russian, Finnish, Swedish, English). Pronunciation hints are cleared on Area A clear/replace and are never shown for System Audio capture.

### Phrase Vault

Saved phrases, playlists, notes, and timestamped source URLs live in a separate Phrase Vault window with search, playback (multi-voice AVSpeechSynthesis, repeat and Pimsleur-style modes), word-level playback highlighting, and local TV/receiver audio routing helpers. The Target Playlist dropdown includes **Phrase Vault (General)** to archive a phrase without adding it to a specific playlist. HT windows stay in Dark Mode regardless of the macOS Appearance setting.

## Requirements & Build

- macOS 26.5 or newer, Xcode with Swift 5 support.
- Permissions granted in System Settings → Privacy & Security: Screen Recording (System Audio process tap), Microphone, Speech Recognition, Accessibility (text capture / Apple Events), Automation (Safari, System Events, System Settings), and Local Network (AirPlay discovery).
- Apple's on-device translation language packs installed for the language pairs you use (downloadable from System Settings → General → Language & Region → Translation).

Build from the command line:

```sh
cd /Users/yourname/Documents/swift/HT
xcodebuild -project HT.xcodeproj -scheme HT -configuration Release -destination 'platform=macOS' build
```

The built app lands under `~/Library/Developer/Xcode/DerivedData/HT-*/Build/Products/Release/HT.app`. You can also open `HT.xcodeproj` in Xcode and run the `HT` scheme.

### Optional cloud AI (OpenRouter)

OpenRouter is strictly opt-in. Press `⌘⇧A` or the sparkles button in Area B for a single translation; HT never calls OpenRouter on its own. Add a free key from openrouter.ai in Phrase Vault → Settings → OpenRouter API key; it’s stored only in the macOS Keychain, never in source files or `UserDefaults`. Without a key, offline translation continues to work normally.

### Local data

Phrases and playlists are stored outside this repository in `~/Library/Application Support/HjarnaTalk/` (`phrases.json`, `playlists.json`, plus optional local overrides). Temporary audio captures are `.caf` files in the system temporary directory and are not kept. No user phrase data, recordings, or API keys are committed to this repo.
