# Narrateify

Disclaimer: I vibe-coded this app because I needed it. Feel free to use & change it however you want.

> A macOS menu-bar app that narrates any text on demand — selected text, a
> screen region (via OCR), or the clipboard — with a global hotkey.

Narrateify lives in your menu bar (no Dock icon) and speaks text using the TTS
engine of your choice: macOS's **built-in Apple voices** (zero setup),
**ElevenLabs** or **OpenAI** in the cloud, or **Kokoro** and **Chatterbox**
running entirely **locally and free** on your Mac.



[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey)
![Swift](https://img.shields.io/badge/Swift-5-orange)

---

## Features

- **Narrate from anywhere** with global hotkeys:
  | Shortcut | Action |
  |----------|--------|
  | `⌃⌥R` | Narrate the **currently selected text** (in any app) |
  | `⌃⌥S` | Drag-select a **screen region**, OCR it, and narrate the text |
  | `⌃⌥V` | Narrate whatever text is on the **clipboard** |
  | `⌃⌥N` | Open **Quick Narrate** (type or paste text) |
  | `⌃⌥F` | **Read from here**: from the text cursor (or the text under the pointer) to the end |
  | `⌃⌥T` | Speak a **summary** of the selected text |
  | `⌃⌥L` | Add the selection to your **Inbox** (listen later) |
  | `⌃⌥C` | **Continue listening** where you left off |
  | `⌃⌥[` / `⌃⌥]` | Previous / next **sentence** |
  | `⌃⌥Space` | Play / pause the current narration |
  | `⌃⌥X` | Stop playback |

  All shortcuts are **customizable** in *Settings → General → Shortcuts*.
- **Five TTS engines**, switchable at any time:
  - **Apple (built-in)** — macOS's on-device voices; free, offline, no API key,
    nothing to install.
  - **ElevenLabs** (cloud) — premium voices, multilingual.
  - **OpenAI** (cloud) — `gpt-4o-mini-tts`, `tts-1`, `tts-1-hd`.
  - **Kokoro-82M** (local) — fast, lightweight, free & offline.
  - **Chatterbox** (local) — expressive, multilingual (23 languages), free & offline.
- **Quick Narrate** window (`⌃⌥N`) — type or paste text and narrate it directly.
- **File narration** — narrate **PDF, EPUB, Word (.docx/.doc), OpenDocument,
  RTF, HTML, Markdown and text** files (one or many), with a **reading queue**
  that plays items back-to-back.
- **Long-form listening** — **resume where you left off**, skip by
  **sentence** or **chapter** (chapters come from EPUB chapters, PDF bookmarks,
  document headings, or detected section titles), and a **follow-along
  transcript** that highlights each word for *every* engine (exact timing for
  ElevenLabs and Kokoro) and seeks when you click.
- **Audiobook export** — save any recording, or a whole History group, as a
  chaptered **.m4b** for Apple Books and other audiobook players.
- **Read-later Inbox** — save text or links from anywhere; while your Mac is
  idle and plugged in they're prepared with a free voice so they play
  instantly.
- **Summarize, then narrate** — hear a 1–5 minute spoken summary of a long
  article or paper (uses your OpenAI key).
- **Speaks math, code and tables** — LaTeX and math symbols are read as words,
  code blocks become a short note, and tables are read row by row.
- **Multiple voices** — quoted dialogue in a second voice, or a separate voice
  per speaker in transcripts and chats.
- **Voice cloning (Chatterbox)** — record or import a short sample and narrate
  in that voice, entirely on your Mac.
- **Shortcuts & automation** — Shortcuts actions (Narrate Text / Web Page /
  Document, Add to Inbox, Make Narration Audio File, Continue Listening, …) and
  `narrateify://` links (see *Settings → General → Automation*).
- **Cloud usage control** — identical requests replay the saved recording for
  free, and large cloud requests ask first (showing characters and ElevenLabs
  credits), offering a free voice instead.
- **Quick Guide** — a short, built-in tour of the features (menu → *Quick
  Guide*). After an update it opens on what's new. Skip it any time, or turn it
  off entirely in *Settings → General → Quick Guide*.
- **Customizable menu** — in *Settings → Menu*, remove what you don't use,
  reorder items, add dividers, and add extra actions (Read Article from Copied
  Link, Add Clipboard to Inbox, Play/Pause, Transcript, History, Auto-Narrate
  Clipboard toggle).
- **Pauses during calls** — narration pauses when another app starts using
  the microphone and resumes afterwards.
- **Streaming playback** *(optional)* — starts playing the first part while the
  rest is still synthesizing, for long text.
- **Floating overlay** that shows synthesis progress and turns into a draggable
  mini media player, with an adjustable **playback speed** (0.75×–2×).
- **Now Playing integration** — the **F7/F8 media keys** and Control Center
  control play/pause/skip and show the current narration.
- **Voice previews** — audition any voice with one click, right in the picker,
  before selecting it (free hosted samples for ElevenLabs; on-the-fly otherwise).
- **Voice presets** — save engine + voice + model + sliders as named presets and
  switch in one click.
- **Live highlighting** — read text in a reader window that highlights each word
  as the Apple voice speaks it.
- **Selection without the clipboard** — selected text is read through the
  Accessibility API; apps that don't support it fall back to ⌘C, after which
  your clipboard is restored.
- **Auto-narrate the clipboard** *(optional)* — reads anything you copy.
- **History** with grouping, color-coding, sort, **search**, and filter — replay,
  **share** (AirDrop/Messages/Mail/Files, with friendly filenames), or reveal any
  past narration.
- **Cloud usage dashboard** — characters (and ElevenLabs credits) sent today,
  this month and all time, per engine, with an optional monthly limit. No
  dollar estimates: providers bill by plan, so only exact units are shown.
- **First-run onboarding** that walks through permissions and the hotkeys.
- **Local-model management** — install/uninstall from the UI, see exact disk
  usage and a performance profile, and auto-start your last-used local server
  at launch.
- **Built-in update check** against this repo's GitHub releases.
- **Privacy-first** — API keys are stored in the macOS **Keychain**, local
  engines never leave your machine, and the local servers bind to `127.0.0.1`
  only.

---

## Download

Grab the latest **`Narrateify.dmg`** from the
[**Releases**](https://github.com/yasarkaancan/Narrateify/releases/latest) page,
open it, and drag **Narrateify** into your **Applications** folder.

The app and DMG are **Developer ID-signed and notarized by Apple**, so they
launch with **no Gatekeeper warning** — just open and go.

### Homebrew

```sh
brew trust yasarkaancan/tap
brew install --cask yasarkaancan/tap/narrateify
```

Homebrew 7 asks you to trust a third-party tap before it installs anything from
it. That's what the first line does.

Update with `brew upgrade --cask narrateify`. Uninstall with
`brew uninstall --cask narrateify`. Add `--zap` to also delete settings,
history, and downloaded local voice models in `~/.narrateify`.

---

## Install (build from source)

Narrateify is built with [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`project.yml` is the source of truth; the `.xcodeproj` is generated and
git-ignored).

```bash
# 1. Install XcodeGen (once)
brew install xcodegen

# 2. Clone and generate the Xcode project
git clone https://github.com/yasarkaancan/Narrateify.git
cd Narrateify
xcodegen generate

# 3. Open and run
open Narrateify.xcodeproj
# then press ⌘R in Xcode
```

Requirements: **macOS 14+** and **Xcode 15+**. The waveform icon appears in your
menu bar on launch.

### Permissions

On first use of a hotkey, macOS will prompt for:

- **Accessibility** — to read selected text and "read from here".
- **Screen Recording** — for the screenshot-OCR feature.
- **Microphone** *(only if you record a voice clone)* — the sample stays on
  your Mac.

Grant both in **System Settings → Privacy & Security**, then **quit and
relaunch** (permission changes need a restart to take effect).

> The app is intentionally **unsandboxed** — the sandbox blocks posting
> keystrokes to other apps and launching `screencapture`, both of which
> Narrateify needs. Hardened Runtime stays on.

---

## Choosing a TTS engine

Open **Settings** from the menu-bar panel → **Models**, pick a provider, and
configure it. Each provider's page links to its official documentation.

### Apple (built-in) — local, free, zero setup

Pick **Apple (built-in)** and choose a **Voice**. It uses the same on-device
speech engine as the rest of macOS — no API key, no install, no network. Add
more voices (including high-quality **Premium** ✦ ones) in **System Settings →
Accessibility → Spoken Content → System Voice → Manage Voices**; newly installed
voices appear in the picker. This is the quickest way to start narrating.

### ElevenLabs (cloud)

Enter your **API key** and **Voice ID** (or load voices from the API and pick
one), then choose a model: `eleven_multilingual_v2` (quality),
`eleven_flash_v2_5` (speed), or `eleven_v3` (expressive). History shows the
credits each narration used (1 per character; Flash/Turbo 0.5).

### OpenAI (cloud)

Paste your **OpenAI API key**, choose a **voice** (alloy, nova, shimmer, …) and
a **model** (`gpt-4o-mini-tts`, `tts-1`, `tts-1-hd`).

### Kokoro — local, free, offline

1. Pick **Kokoro (local)** and click **Install Kokoro**. A Python virtualenv is
   created under `~/.narrateify/kokoro` and the model weights (a few hundred MB)
   download there.
2. Click **Start Server** (a local server on `127.0.0.1:8765`).
3. Pick a **Voice** (e.g. `af_heart`) and narrate.

Fast & lightweight (82M params) — runs smoothly on CPU. American/British English
voices work out of the box; other languages may need `espeak-ng`
(`brew install espeak-ng`).

### Chatterbox — local, free, multilingual

1. Pick **Chatterbox (local)** and click **Install Chatterbox**. A venv is
   created under `~/.narrateify/chatterbox`; this pulls PyTorch + several GB of
   weights.
2. Click **Start Server** (`127.0.0.1:8766`). On Apple silicon it uses the GPU
   (Metal/**MPS**), falling back to CPU otherwise.
3. Pick a **Language** and tune **Exaggeration** / **CFG** under Voice settings.

Compute-heavy (0.5B params) and best on Apple-silicon GPU — higher quality and
expressive across 23 languages. The server logs the active device and
per-request timing.

### Managing local models

Each local model's section shows its **performance profile**, **download size**
before install, and **exact disk usage** once installed (everything stays under
`~/.narrateify/<model>`). You can **Stop** a server any time — including
mid-startup — and **Uninstall** to reclaim all space. Quitting Narrateify shuts
the servers down so no Python process is left running.

In **Settings → General → Startup** you can **Launch at login** and
**Auto-start the last-used local model**, so it's ready to narrate immediately.

---

## Privacy & security

- **API keys** are stored in the macOS **Keychain** (encrypted at rest), not in
  `UserDefaults` or any file. Older builds stored them in `UserDefaults`; on
  first launch the app migrates them into the Keychain and deletes the
  plaintext copy.
- **Local engines** (Kokoro, Chatterbox) run fully on-device — no text leaves
  your Mac. Their HTTP servers bind to **`127.0.0.1`** only.
- **Cloud engines** send text to ElevenLabs / OpenAI over **HTTPS** only, using
  your own API key. Review their respective privacy policies.
- The **update check** is a single read-only request to the public GitHub
  Releases API. No analytics or telemetry of any kind.

---

## Project layout

| File | Responsibility |
|------|----------------|
| `NarrateifyApp.swift` | App entry; menu bar + Settings scenes |
| `AppDelegate.swift` | Background-agent setup; registers global hotkeys; launch tasks |
| `AppState.swift` | Settings + the capture → synthesize → play pipeline |
| `HotKeyManager.swift` | System-wide hotkeys via Carbon `RegisterEventHotKey` |
| `Shortcuts.swift` | Editable shortcut bindings + the recorder UI |
| `TextCapture.swift` | Reads the selection (Accessibility first, then `⌘C` with clipboard restore) |
| `AXText.swift` | Accessibility text reading: selection, "read from here" |
| `NarrationEngine.swift` | Voice config, cache key, large-request check, and the render pipeline |
| `Timeline.swift` | Word/sentence/chapter timing, heading detection |
| `TranscriptWindow.swift` | Follow-along transcript with click-to-seek |
| `AudiobookExporter.swift` / `MP4Chapters.swift` | Chaptered .m4b export (chapter atoms) |
| `Inbox.swift` | Read-later list + background preparation |
| `Summarizer.swift` / `OpenAIChat.swift` | Spoken summaries; shared OpenAI chat client |
| `SpokenFormatter.swift` | Math, code-block and table speech |
| `VoiceCasting.swift` | Dialogue / speaker-label voice segmentation |
| `VoiceClones.swift` | Chatterbox voice-clone clips (record/import) |
| `CallMonitor.swift` | Pause narration while the microphone is in use |
| `URLCommand.swift` / `AppIntents.swift` | `narrateify://` links and Shortcuts actions |
| `ScreenshotOCR.swift` | Native region capture + Vision OCR |
| `TTSProvider.swift` | Provider protocol + OpenAI/Kokoro/Chatterbox clients |
| `AppleTTS.swift` | Built-in on-device `AVSpeechSynthesizer` engine → WAV |
| `QuickNarrate.swift` | Type/paste-to-narrate window |
| `FileNarration.swift` | Document extraction (PDF/EPUB/DOCX/HTML/…) + reading-queue model |
| `LiveReader.swift` | Word-highlighting reader (live Apple speech) |
| `NowPlaying.swift` | Now Playing / media-key integration |
| `Presets.swift` | Saved voice presets + their Settings section |
| `Usage.swift` | Cloud usage (characters/credits) + the usage dashboard |
| `GuideModules.swift` / `Guide.swift` | Quick Guide lessons (data) and the guide window |
| `MenuLayout.swift` | Menu item catalog, saved layout, and the Settings → Menu editor |
| `Onboarding.swift` | First-run permissions/hotkeys wizard |
| `VoiceListPicker.swift` | Selectable voice list with per-row preview |
| `ElevenLabsClient.swift` | ElevenLabs TTS client + long-text chunking |
| `ServiceProvider.swift` | "Narrate with Narrateify" macOS Services entry |
| `KokoroServer.swift` / `ChatterboxServer.swift` | Local Python TTS servers (install/run/manage) |
| `LocalServerSupport.swift` | Disk-usage, byte formatting, port cleanup helpers |
| `AudioController.swift` | Queued playback + scrubbing |
| `Keychain.swift` | Secure API-key storage + legacy migration |
| `UpdateChecker.swift` | GitHub Releases update check |
| `MenuContent.swift` | Menu-bar popover UI |
| `SettingsView.swift` | Settings window (Models / General tabs) |
| `HistoryView.swift` | History tab: groups, color-coding, sort & filter |
| `NarrationHistory.swift` | Stored narrations + groups persistence |
| `SynthesisOverlay.swift` | Floating progress/player overlay |

---

## Contributing

Issues and pull requests are welcome. Because the Xcode project is generated:

1. Edit **`project.yml`** (not the `.xcodeproj`) to add files or change build
   settings, then run `xcodegen generate`.
2. Keep new source files in `Sources/` — they're picked up automatically.
3. Build before submitting: `xcodebuild -project Narrateify.xcodeproj -scheme Narrateify build`.
4. Run the tests: `xcodebuild -project Narrateify.xcodeproj -scheme Narrateify test`
5. Shipping a user-facing feature? Teach it in the **Quick Guide**: append a
   lesson to `Sources/GuideModules.swift` with `since:` set to the release
   version (1–3 short steps, optional "Try it" action). Users who update see it
   marked *New*. If it belongs in the menu bar panel, add a `MenuItemKind` in
   `Sources/MenuLayout.swift` (and to `defaultLayout` to show it by default —
   customized menus pick up new default items automatically).
   (unit tests live in `Tests/`).

### Cutting a release (maintainers)

Each release ships a drag-to-install DMG built by `scripts/make-dmg.sh`:

```bash
./scripts/make-dmg.sh                       # -> dist/Narrateify-<version>.dmg
gh release create vX.Y.Z dist/Narrateify-*.dmg --title "Narrateify vX.Y.Z" --notes "…"
```

Bump `MARKETING_VERSION` in `project.yml` before tagging. The in-app updater
compares the running version against the latest release tag, so the tag
(e.g. `v1.2.0`) must be ≥ the shipped version for users to be notified.

Once the release is live, update the Homebrew cask in
[yasarkaancan/homebrew-tap](https://github.com/yasarkaancan/homebrew-tap) so
`brew upgrade` picks it up:

```bash
./scripts/bump-cask.sh X.Y.Z   # downloads the DMG, updates version + sha256, pushes the tap
```

The script expects the tap checked out at `../homebrew-tap`; set
`NARRATEIFY_TAP_DIR` to use another path.

---

## Roadmap / known limitations

- **Selection capture** reads `kAXSelectedTextAttribute` first; apps that don't
  expose it (some web views, Electron apps) still need the `⌘C` fallback, which
  only works where `⌘C` copies.
- **Word timing** is exact for ElevenLabs and Kokoro and estimated for the other
  engines (shown as such in the transcript).
- **Streaming:** an opt-in streaming mode (Settings → General → Playback) starts
  playback while later chunks synthesize. Cross-chunk scrubbing is limited in
  that mode; a true `AVAudioEngine` scheduler would make it gapless and seekable.
- **Auto-update:** the app can download and open the latest release DMG, but does
  not yet self-install silently (a Sparkle appcast would enable that).

---

## License

[MIT](LICENSE) © 2026 Yasar Kaan Can
