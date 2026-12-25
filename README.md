<div align="center">
  <img src="assets/icon.png" alt="MacPowerToys Icon" width="112" height="112" />
  <h1>MacPowerToys</h1>
  <p>A native macOS menu bar utility suite for Apple Silicon, built with Swift 6, SwiftUI, and AppKit.</p>
  <p>
    <strong>English</strong> | <a href="README.zh-CN.md">简体中文</a>
  </p>
  <p>
    <img src="https://img.shields.io/badge/macOS-26.0%2B-000000?style=flat-square&logo=apple" alt="macOS 26.0+" />
    <img src="https://img.shields.io/badge/Apple%20Silicon-arm64%20only-FF8A24?style=flat-square" alt="Apple Silicon arm64" />
    <img src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
    <img src="https://img.shields.io/badge/Signing-ad%20hoc-6E7681?style=flat-square" alt="ad hoc signing" />
    <img src="https://img.shields.io/badge/UI-Simplified%20Chinese-2F81F7?style=flat-square" alt="UI Simplified Chinese" />
  </p>
</div>

MacPowerToys integrates six independently toggleable native tools into the macOS menu bar. Without configuring any AI service, per-app input source switching, system monitoring, and the Pomodoro timer work completely offline out of the box.

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <img src="assets/menu-bar.png" alt="Menu Bar Main Panel" />
      <br />
      <sub><b>Menu Bar Panel</b> — Live 60s CPU/Memory/GPU trends & Top 10 processes</sub>
    </td>
    <td align="center" width="50%">
      <img src="assets/pomodoro-hud.png" alt="Cyberpunk Pomodoro HUD" />
      <br />
      <sub><b>Pomodoro HUD</b> — Minimalist four-state display & 28-segment laser bar</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="assets/ocr-translate.png" alt="Region OCR & Translation" />
      <br />
      <sub><b>Region OCR & Translation</b> — Single-screen freeze frame & on-device Vision OCR</sub>
    </td>
    <td align="center" width="50%">
      <img src="assets/voice-capsule.png" alt="Hold-to-Talk Voice Input" />
      <br />
      <sub><b>Voice Input</b> — 96×22 Liquid Glass capsule & incremental cursor insertion</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="assets/recording.png" alt="Standalone Long Recording" />
      <br />
      <sub><b>Standalone Recording</b> — Segmented m4a capture, save first & ask before transcribing</sub>
    </td>
    <td align="center" width="50%">
      <img src="assets/ai-settings.png" alt="Unified AI Service Settings" />
      <br />
      <sub><b>Unified AI Settings</b> — Five isolated roles with native macOS controls</sub>
    </td>
  </tr>
</table>

## Features

| Module | Description | Default Shortcut |
| --- | --- | --- |
| **Input Method** | Automatically switches to your configured keyboard input source per application Bundle ID while preserving manual switches inside the same app instance. | Automatic on app switch |
| **System Monitor** | Displays 60-second system CPU, memory, and GPU trends, a top-10 process summary, full sortable process table, and two-step confirmed safe quit for user GUI apps. | Menu bar panel |
| **Selection & OCR Translation** | Reads safe text selections or freezes a single display with an adjustable crop box for local Apple Vision OCR, then translates via your configured endpoint. | Selection `⌃⌥T` / OCR `⌃⌥O` |
| **Voice Input** | Hold to speak with a non-activating 96×22 Liquid Glass audio capsule above the Dock, streaming incremental text into the active cursor with optional single-pass polish on release. | Hold `⌃⌥D` |
| **Standalone Recording** | Records long audio in recoverable CAF segments and atomically exports `.m4a`. Saves audio first, then asks whether to transcribe & polish to a `.txt` file or the clipboard. | Toggle `⌃⌥R` |
| **Pomodoro Timer** | Monotonic `SuspendingClock` countdown, minimalist cyberpunk HUD, conservative screen-lock freeze, atomic state recovery, and optional silent notifications. | Menu bar item |

## System Requirements

- **Hardware**: Apple Silicon (M-series, native `arm64` only). Intel Macs, Universal binaries, and Rosetta are not supported.
- **OS**: macOS 26.0 or later.
- **App UI Language**: Simplified Chinese (zh-Hans).
- **Bring Your Own AI Service**: No bundled inference engine, model weights, telemetry, cloud sync, or in-app auto-updater.

## Installation

Choose **one** installation channel to avoid keeping duplicate app bundles on disk. Verify your Mac is Apple Silicon running macOS 26.0+ before installing.

### Option 1: Homebrew (Recommended)

Distributed via the custom tap [`breinzhang/homebrew-apps`](https://github.com/breinzhang/homebrew-apps) (points to the exact same GitHub Releases ZIP; not submitted to Homebrew official cask):

```sh
brew install --cask breinzhang/apps/macpowertoys
```

Homebrew will prompt to trust the third-party tap and cask. Review the repository details before proceeding.

### Option 2: GitHub Releases (Direct Download)

1. Download `MacPowerToys-<version>-arm64.zip` and `MacPowerToys-<version>-arm64.zip.sha256` from [GitHub Releases](https://github.com/breinzhang/MacPowerToys/releases).
2. Verify the archive checksum in your download folder and confirm it prints `OK`:

```sh
shasum -a 256 -c MacPowerToys-<version>-arm64.zip.sha256
```

3. Extract the ZIP archive and move `MacPowerToys.app` into `/Applications`.

## First Launch & Gatekeeper Notice

> [!IMPORTANT]
> **Expected Gatekeeper Block on First Launch**
>
> MacPowerToys is distributed using **ad hoc code signing** without a paid Apple Developer ID certificate or Apple notarization. Both GitHub Releases and Homebrew preserve the macOS quarantine attribute. On first launch—and on the first launch after upgrading to a new version—macOS will block the app and show a dialog stating that Apple cannot verify the app is free of malware. This is expected.

Do **not** disable Gatekeeper globally. After verifying the package came from this repository's official Releases page or `breinzhang/homebrew-apps` and passes SHA-256 verification, approve it individually following [Apple's official guide](https://support.apple.com/en-us/102445):

1. Try opening `MacPowerToys.app` from `/Applications`. When the blocked dialog appears, click **Done** (do **not** click *Move to Trash*).
2. Open **System Settings** → **Privacy & Security** and scroll down to the **Security** section.
3. Next to the message saying `"MacPowerToys.app" was blocked to protect your Mac`, click **Open Anyway**.
4. In the confirmation sheet, click **Open Anyway** again and authenticate with your administrator password or Touch ID. The app will then launch normally.

> [!WARNING]
> Stop immediately if macOS reports the app is damaged, your organization's management policy prohibits opening it, or the SHA-256 checksum does not match.

> [!NOTE]
> **After Upgrading**: Because each ad hoc build generates a new code directory hash (CDHash), upgrading to a newer version may require repeating the **Open Anyway** step once and re-approving affected macOS permissions (Accessibility, Screen Recording, Microphone, Notifications) or Keychain access if prompted.

## Permissions & Privacy

- **On-Demand Permissions**: MacPowerToys never requests permissions in bulk at startup. Accessibility, Screen Recording, Microphone, and optional Notifications are only requested when you use features that require them.
- **Five Isolated AI Roles**: Translation, dictation ASR, dictation polish, recording ASR, and recording polish each maintain independent endpoint profiles and login Keychain credentials with no silent fallback.
- **Strict Network Boundaries**: Plain HTTP is permitted **only** for literal loopback addresses (`127.0.0.1` and `[::1]`, bypassing system proxies). All remote endpoints require HTTPS with an API key, reject HTTP redirects, and never log plaintext secrets or user content.
- **Local-Only Media Handling**: OCR freeze frames and dictation audio stay strictly in memory and are never written to disk or uploaded unexpectedly. Standalone recordings are saved only to your selected directory and are always excluded from app data cleanup.

## Upgrade, Rollback & Uninstall

- **Upgrade**: Quit the running app first, then run `brew upgrade --cask macpowertoys` or replace `MacPowerToys.app` in `/Applications`. On first launch, the new version backs up existing settings and Pomodoro state together; paused timers never auto-resume.
- **Rollback**: Quit the newer version first. For Homebrew installs, run `brew uninstall --cask macpowertoys` before reinstalling a previously verified ZIP and restoring matching backups.
- **Uninstall & Cleanup**: Removing `MacPowerToys.app` or running `brew uninstall --cask macpowertoys` preserves your local data by default. To clear app settings, Pomodoro state, or backups before uninstalling, use **General Settings → Clean Local Data** inside the app (requires explicit selection and confirmation; never deletes your saved audio recordings or transcripts).

## Build from Source

Requires an Apple Silicon Mac running macOS 26.0+ and Xcode 27.3 (Swift 6):

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
scripts/build-app.sh
```

The Release bundle is built to `build/Build/Products/Release/MacPowerToys.app`. To build, verify every Mach-O binary, package the arm64 ZIP, and generate `.sha256` and manifest artifacts:

```sh
scripts/package-release.sh /tmp/macpowertoys-release
```

## Project Structure

```text
Sources/
  Core/          # Pure Swift 6 models, SettingsStore, LifecycleCoordinator, AIServiceClient (zero AppKit)
  AppShell/      # Dual NSStatusItem, non-activating main panel, 7-section settings, Carbon hotkeys
  InputMethod/   # Per-app Bundle ID rules, TIS enumeration & debounced switching
  Monitor/       # Mach/libproc/IOAccelerator sampling, process table & two-step safe quit
  Translation/   # Safe selection reader, single-screen freeze OCR & translation floating panel
  Dictation/     # 96×22 glass capsule, rolling ASR, single-pass polish & guarded AX target
  Pomodoro/      # SuspendingClock session, atomic snapshot, cyberpunk HUD & silent notifications
  Recording/     # Segmented CAF recorder, atomic m4a export, optional transcription & output safety
Tests/           # Real-dependency Swift Testing suites (no mocks)
```
