# Phone Pad

**Use your phone as an Xbox controller on Windows.** Phone Pad runs on your Windows PC and serves a web pad to your phone on the same Wi-Fi. Scan the QR code, and play. No App Store install, no extra hardware.

[![Latest release](https://img.shields.io/github/v/release/haadi8149/phone-pad)](https://github.com/haadi8149/phone-pad/releases/latest)
[![Platform](https://img.shields.io/badge/platform-Windows%2010%2F11%20(64--bit)-0078D6)](#requirements)
[![Made with Flutter](https://img.shields.io/badge/made%20with-Flutter-02569B)](https://flutter.dev)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

<img src="assets/controller/xbox_photo.png" alt="Phone Pad virtual Xbox controller" width="520">

## Download and install

1. Download **[PhonePad-Setup.exe](https://github.com/haadi8149/phone-pad/releases/latest)** from the Releases page.
2. Run the installer. It installs Phone Pad and adds a Start Menu shortcut. Drivers are not installed until you choose them in the app.
3. On the driver page, install **Virtual Xbox controller** and **Virtual audio cable**, or tap **Later** and add them in Settings.
4. Connect your phone to the same Wi-Fi as the PC and scan the QR code with Safari or Chrome.
5. Tap **Mic** on the pad, then **Allow**, if you want the phone microphone on this PC. If the phone shows a certificate warning, tap **Advanced**, then **Continue**.

Or build from source: `flutter pub get` and `flutter build windows --release`. The app is in `build/windows/x64/runner/Release/`.

## What's new in 1.0.4

- **Later** and **Settings** open immediately. Driver checks no longer freeze those clicks.
- Driver detection uses the Windows services and sound devices already on the PC, so the app stays responsive.
- The QR code still uses the selected Wi-Fi address, and it updates when that address changes.
- **Mic** no longer sends the phone to a Cloudflare name the phone cannot open.
- If that microphone link fails, the phone stays on this PC. Accept the certificate warning if it appears, then allow the microphone.
- Closing Phone Pad still stops the pad, audio, and microphone helper.

> Requires Flutter 3.38+ and Visual Studio with the Windows desktop C++ workload. The installer is the easy path for most people.

## What is Phone Pad?

Phone Pad turns your phone into a wireless Xbox 360 controller for PC games. The Windows app makes a virtual controller with [ViGEm](https://github.com/nefarius/ViGEmBus), so games see a normal Xbox pad. Your phone opens a web page on the same Wi-Fi, so it works on iPhone and Android without any store install.

It can also send PC game audio to your phone and the phone microphone to your PC. That lets you play with your phone as the whole game pad and headset.

## Features

- **Virtual Xbox 360 controller** over ViGEm: sticks, D-pad, A/B/X/Y, bumpers, triggers, View, Menu, and Xbox buttons.
- **Phone web pad** on the same Wi-Fi. Scan the QR code or type the PC address. No App Store or Play Store install.
- **Phone camera launch.** The phone camera can open the pad from the QR code.
- **First-run driver page.** Install the Virtual Xbox driver, the Virtual audio cable, or skip and add them later in Settings.
- **Two audio modes.**
  - *Keep both:* copies PC sound to the phone and keeps your Windows speakers and headset as they are.
  - *Phone only:* silences this PC while you listen on the phone, then puts the previous playback devices back.
- **Phone mic to the PC.** Tap **Mic**, then allow the browser to use the phone microphone.
- **Gyro recenter.** Tap **Recenter** (target icon) on the pad, or go to Settings > Controller > Recenter gyro.
- **Clean pad layout.** Shoulder buttons stay clear, and the Menu button hides at the bottom.

## How to use the audio features

For Discord, WhatsApp, and Voice Recorder, pick **CABLE Output** as the recording device after setup.

Hold the phone how you play. Then tap **Recenter** (target icon) or go to Settings > Controller > Recenter gyro.

The `setup` folder next to the exe holds the ViGEm driver and library. VB-Cable is fetched only when you choose to install the audio driver.

## Requirements

- Windows 10 or Windows 11, 64-bit.
- A phone on the same Wi-Fi as the PC, with Safari or Chrome.
- The Virtual Xbox driver (ViGEmBus) for the virtual controller.
- The virtual audio cable (VB-Cable) for audio to and from the phone.

## Build from source

```bash
flutter pub get
flutter build windows --release
```

The Windows build is in `build/windows/x64/runner/Release/`.

You need [Flutter](https://flutter.dev) 3.38 or newer and Visual Studio with the **Desktop development with C++** workload. The repo also includes a GitHub Actions workflow (`.github/workflows/windows.yml`) that builds the Windows release on each push.

## Project structure

| Path | What it holds |
| --- | --- |
| `lib/` | Flutter and Dart code: desktop app, phone pad, and pad state |
| `assets/` | App icon, controller art, and button images |
| `dist/` | Windows installer (`PhonePad-Setup.exe`) and driver files |
| `installer/` | Inno Setup script and driver uninstall script |
| `windows/`, `android/`, `ios/` | Platform runners |
| `preview/` | HTML preview of the phone pad screens |
| `test/` | Flutter tests |

## FAQ

**Is Phone Pad free?**
Yes. It is open source under the MIT license.

**Does my phone need an app?**
No. The pad is a web page served by the PC on your local Wi-Fi. Open it with Safari or Chrome.

**Does it work with any game?**
It works with games that support an Xbox 360 controller on Windows, because the game sees a normal Xbox pad.

**Why do I need to install drivers?**
Windows needs the ViGEm driver to create a virtual Xbox controller. The virtual audio cable lets audio move between the PC and the phone. You can skip them at first and add them later in Settings.

**Can I use the phone microphone in Discord or a game?**
Yes. Install the virtual audio cable, pick **CABLE Output** as the recording device, then tap **Mic** on the pad and allow microphone access.

**Does the phone need to be on the same Wi-Fi?**
Yes. The phone and the PC must be on the same local network.

**What does "Phone only" audio mode do?**
It silences this PC while you listen on the phone, then puts your previous playback devices back.

## Links

- [Latest release](https://github.com/haadi8149/phone-pad/releases/latest)
- [Landing page](https://haadi8149.github.io/phone-pad/)
- [Report an issue](https://github.com/haadi8149/phone-pad/issues)

## License

MIT. See [LICENSE](LICENSE).
