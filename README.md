<p align="center">
  <img src="assets/logo.png" width="128" alt="Mdroid logo">
</p>

<h1 align="center">Mdroid 2.0</h1>

<p align="center">Mirror and control Android phones and iPhones side-by-side from your Mac — screen, touch, keyboard, and sound.<br>
Connect 2+ devices at once. Works with any Apple ID on iOS. Native Swift/AppKit, no Electron.</p>

## Highlights in 2.0
- **Unified Android + iOS Devices Hub:** Live cards for all connected USB & Wi-Fi devices with platform filters (`All / iOS / Android`), status pills, and 1-click **Mirror All** + **Tile Side-by-Side** (`⌥⌘T`).
- **Multi-Device Demos (2+ Phones Simultaneously):** Mirror two iPhones at once, an iPhone + Android side-by-side, or multiple Android devices — with per-window **Audio Mute** (`⌥⌘M`) and **Float on Top** (`⌥⌘P`).
- **iOS Mirroring with No Apple ID Lock-In:** Uses macOS's native CoreMediaIO USB pipeline to mirror any trusted iPhone or iPad at 60fps with sound — no matching Apple ID required.
- **Full iOS Touch, Swipe, Scroll & Keyboard Control:** Bundles a lightweight zero-dependency Swift XCUITest control helper (`IOSControlRunner/`) tunneled per-device over `/var/run/usbmuxd` (supporting 2+ iPhones simultaneously, no Homebrew `iproxy` required).
- **Interactive First-Run Onboarding & Walkthrough:** Animated 5-step walkthrough with live permission/Xcode/ADB checks, an interactive mini-phone gesture playground, and shortcut reference (re-open anytime with `⇧⌘?`).

## How it works
- **Android:** Pushes [scrcpy](https://github.com/Genymobile/scrcpy) server (v5.0.1, Apache-2.0) over `adb`. Hardware H.264 decoding (VideoToolbox), raw PCM audio via `AVAudioEngine`, automatic USB → Wi-Fi handoff, and Android 11+ QR Wi-Fi pairing.
- **iOS:** Native 60fps video + audio capture via `CoreMediaIO` + `AVFoundation` (nothing installed on the iPhone, any Apple ID). Optional touch, swipe, scroll, keyboard, clipboard, and hardware button control via the bundled Swift `IOSControlRunner` over pure-Swift `USBMux` tunnels.

## Requirements
- macOS 14+ (Apple silicon or Intel)
- **Android:** `adb` installed; Android 5+ for mirroring, **Android 11+ for sound**
- **iOS:** Any iPhone/iPad via USB + tap **Trust** for instant 60fps mirroring & sound; **Xcode + iOS Developer Mode** for touch & keyboard control

## Build from source
```bash
VERSION=2.0.0 ./build.sh            # → build/Mdroid.app and build/Mdroid.zip
VERSION=2.0.0 ./build.sh --install  # also copies it to /Applications
open "build/Mdroid.app"
```
CLI options:
- `--hub` — open straight to the Devices Hub
- `--mirror-all` — mirror all ready phones side-by-side immediately
- `--onboarding` — launch the interactive onboarding walkthrough
- `--serial <serial-or-udid>` — mirror a specific Android or iOS device

## Controls
| Mac | Android & iPhone |
|---|---|
| Click / drag | Tap / swipe |
| Hold click | Long press |
| Scroll / two-finger trackpad | Smooth scroll |
| Right-click, Esc, `⌘B` | Back (Android Back / iOS edge swipe-back) |
| Middle-click, `⇧⌘H` | Home |
| `⇧⌘S` | Recent apps / App Switcher |
| `⌘↑` / `⌘↓` | Volume up / down |
| `⌘P` | Power / Lock |
| `⇧⌘R` | Rotate |
| `⇧⌘N` / `⇧⌘C` | Notifications / Control Center (iOS) |
| `⇧⌘T` | Toggle iOS Touch Control |
| `⇧⌘O` | Turn Android screen off/on while mirroring |
| `⌥⌘M` | Mute / unmute window audio |
| `⌥⌘P` | Pin / float window on top |
| `⇧⌘M` | Mirror all ready phones side-by-side |
| `⌥⌘T` | Tile all open phone windows side-by-side |
| `⌘V` / `⌘C` | Paste Mac clipboard to phone / copy phone clipboard to Mac |
| `⌘S` | Save instant screenshot to Desktop |
| `⌘N` / `⇧⌘?` | Devices Hub / Interactive Walkthrough & User Guide |
| Drop `.apk` / `.ipa` | Install app on Android / iPhone |
| Drop any other file (Android) | Copies to Downloads |

## Layout
| File | What |
|---|---|
| `PhoneDevice.swift` | Unified Android + iOS device model |
| `USBMux.swift` | Pure-Swift `/var/run/usbmuxd` device listing & per-device TCP tunnels |
| `IOSDevices.swift` | CoreMediaIO + `usbmuxd` + `devicectl` iOS discovery & signing team detection |
| `IOSMirrorSession.swift` | Native 60fps iOS video + audio capture (`AVCaptureSession`) & instant screenshot |
| `IOSControlClient.swift` | Cached `xcodebuild` runner + low-latency HTTP touch/drag/scroll/keyboard client |
| `IOSControlRunner/` | Lightweight zero-dependency Swift XCUITest HTTP control server |
| `OnboardingWindowController.swift` | Animated 5-step first-run onboarding & walkthrough with live checks |
| `OnboardingVisualView.swift` | Interactive CoreAnimation demos & gesture playground |
| `LauncherWindowController.swift` | Upgraded Devices Hub with live cards, platform filters, and demo layout tools |
| `MirrorWindowController.swift` | Unified Android + iOS mirror window, per-window mute/pin, and toolbar |
| `MirrorView.swift` | Shared hardware video view & Android/iOS mouse/trackpad/keyboard input mapping |
| `ADB.swift` / `MirrorSession.swift` / `Control.swift` / `VideoRenderer.swift` / `AudioPlayer.swift` | Android scrcpy client |
| `Wireless.swift` / `PairingController.swift` / `SetupGuideView.swift` / `USBPhones.swift` | Android Wi-Fi & guided USB setup |

## Credits
The Android on-device server is [scrcpy-server](https://github.com/Genymobile/scrcpy) by Genymobile and Romain Vimont, licensed under Apache-2.0 (see `Resources/scrcpy-LICENSE`). Mdroid is not affiliated with scrcpy, Genymobile, or Apple.
