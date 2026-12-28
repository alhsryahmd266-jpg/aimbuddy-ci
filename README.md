# aimbuddy-ci

CI only. This repo holds the emulator check for the AimBuddy builds and nothing else: no app
source, no keys, no secrets.

The app itself lives in a private repo and is built there. Each build is published as a release
in `aim-models`, one tag per build, with the APK as an asset. This repo downloads that APK and
drives it on an x86_64 Android emulator.

## What the check does

`.github/workflows/touch-test.yml`:

1. takes the newest release in `aim-models` that carries a `.apk`, preferring an asset whose name
   contains `x86`, or a specific one with the `release_tag` input, or any link with `apk_url`;
2. refuses to go on if the APK has no `lib/x86_64/` code, and says which ABIs it did find;
3. boots an x86_64 emulator with KVM and runs `tools/uitest/on-emulator.sh`.

The script installs the APK, launches it, taps through the screen-capture consent, then opens the
panel, presses stop and start, opens Settings, flips the view mode and reads the readout. Each step
leaves a screenshot and a UI dump in `/tmp/uitest`, uploaded as the `touch-ui` artifact. It exits
non-zero if a required step fails, so the run goes red with the screen it failed on.

## Running it on a phone

The same script runs anywhere `adb` and a phone are:

```
tools/uitest/run-local.sh path/to/AimBuddy.apk
tools/uitest/run-local.sh https://github.com/.../AimBuddy-x86_64.apk
```

It checks the APK's ABIs against the attached phone, runs the identical steps, and leaves
`report.txt`, the screenshots and `logcat.txt` in `/tmp/uitest`.
