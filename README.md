# Phone Pad

Use your phone as an Xbox controller on the same Wi-Fi. Run Phone Pad on Windows, scan the QR code, and play.

## Windows

1. Download the latest **PhonePad-Windows.zip** from [Releases](../../releases).
2. Unzip and run `phone_pad.exe`.
3. Allow the ViGEm driver when Windows asks — that is the virtual Xbox pad.
4. Connect your phone to the same Wi-Fi and scan the QR code (Safari or Chrome).
5. Tap **Mic** on the pad if you want the phone microphone on this PC. Recordings use **CABLE Output** after VB-Cable is installed from setup.

Your Windows speakers and headset stay as Windows set them. Phone Pad does not steal playback.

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
- PC game audio to the phone, phone mic to the PC
- One-time setup for ViGEm and VB-Cable
