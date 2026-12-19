# Phone Pad

Use your phone as an Xbox controller on the same Wi-Fi. Run Phone Pad on Windows, walk through setup, scan the QR code, and play.

## Publish / install

For most people, run **PhonePad-Setup.exe**. It installs Phone Pad and a Start Menu shortcut. Drivers are not installed until you choose them in the app.

Portable option: unzip **PhonePad-Windows.zip** on any Windows 10/11 PC (64-bit). No Flutter install is required.

1. Open the unzipped folder and run `phone_pad.exe`.
2. On the driver page, review Virtual Xbox controller and Virtual audio cable (both marked Important). Install one, install all, or tap Later and add them in Settings.
3. Connect the phone to the same Wi-Fi and scan the QR code (Safari or Chrome).
4. Tap **Mic** on the pad, then Allow, if you want the phone microphone on this PC.

The `setup` folder next to the exe holds the ViGEm driver and library. VB-Cable is fetched only when you choose to install the audio driver.

Keep both copies PC sound to the phone and leaves your Windows speakers and headset as they are. Phone only silences this PC while you listen on the phone, then puts the previous playback devices back.

For Discord, WhatsApp, and Voice Recorder, pick **CABLE Output** as the recording device after setup. Hold the phone how you play, then tap **Recenter** (target icon) or Settings → Controller → Recenter gyro.

## Build from source

```bash
flutter pub get
flutter build windows --release
```

The app is in `build/windows/x64/runner/Release/`.

Requires Flutter 3.38+ and Visual Studio with the Windows desktop C++ workload.

## What it includes

- Virtual Xbox 360 pad over ViGEm
- Phone web pad (same Wi-Fi, no App Store install)
- First-run driver page: install Virtual Xbox, virtual audio, or skip and add them later in Settings
- PC game audio to the phone, phone mic to the PC
- Gyro recenter on the pad and in Settings
