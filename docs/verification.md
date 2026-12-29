# Verification

| Change | Test |
| --- | --- |
| Source selection, keyboard shortcuts, or audio timing | [Unit tests and static analysis](#unit-tests-and-static-analysis) |
| Audio capture or direct playback | [Installed app test](#installed-app-test) |
| Delay, continuity, or recovery | [Latency test](latency.md) |
| Controls or Spatial Audio mode | [Playback check](#playback-check) |
| Release archive | [Release package](#release-package) |

## Unit tests and static analysis

These checks do not start audio capture. For the Xcode version, refer to [Requirements](installation.md#requirements).

1. In Terminal, go to the root of the repository.
2. Start the tests and the analysis.

   ```sh
   xcodebuild \
     -project SpatialRelay.xcodeproj \
     -scheme SpatialRelay \
     -configuration Debug \
     -destination 'platform=macOS,arch=arm64' \
     -derivedDataPath build \
     ARCHS=arm64 CODE_SIGNING_ALLOWED=NO \
     test analyze
   ```

3. Make sure that Xcode shows no errors in the tests or the analysis.

The [continuous integration workflow](../.github/workflows/ci.yml) also makes a Release build. It makes sure that the executable includes the `arm64` architecture.

## Installed app test

This test uses the saved source app for three cycles. In each cycle, the relay operates for approximately 6 seconds. Then the test stops the relay.

1. [Install the app](installation.md#install-the-app).
2. [Select the source app](playback.md#source-selection).
3. Start continuous playback in the source app through the AirPods.
4. In the relay controls, click **Quit**.
5. Keep playback active until the test stops.
6. In Terminal, start the test.

   ```sh
   logs=$(mktemp -d)
   open -W \
     --stdout "$logs/test.log" \
     --stderr "$logs/errors.log" \
     "$HOME/Applications/Spatial Relay.app" \
     --args --smoke-test
   ```

7. If macOS shows the system audio dialog, click **Allow**.
8. After the test, read the two log files.

   ```sh
   cat "$logs/test.log" "$logs/errors.log"
   ```

9. Make sure that the log shows `all resources released` for each cycle.
10. Make sure that the last line of the test log starts with `PASS`.
11. Make sure that you hear direct playback.

If you start the executable directly, macOS can use the audio permission of Terminal for the test.

### Test results

| Indication | Interpretation |
| --- | --- |
| `peak` is zero | The tap did not detect a signal. Refer to [System audio access](troubleshooting.md#system-audio-access). |
| `dropped` is more than zero | The capture buffer did not have space for the audio block. |
| `expired` is more than zero | The scheduler discarded audio blocks because the time available for playback was too short. |
| `CLEANUP FAILURE` | The app could not release all resources. Refer to [Audio tap release](troubleshooting.md#spatial-relay-cannot-release-the-audio-tap). |

The test measures the signal and the playback clock. It cannot identify the Spatial Audio mode.

## Playback check

1. Open Spatial Relay.
2. If there is no shortcut, [set a shortcut](playback.md#keyboard-shortcut).
3. Do the [playback procedure](playback.md#start-playback).
4. If the relay controls are closed, click the waveform icon.
5. Make sure that the switch stays on.
6. Press the shortcut.
7. Make sure that you hear direct playback.
8. Press the shortcut again.
9. Make sure that you hear the spatial effect again.
10. Click **Quit**.
11. Make sure that direct playback starts again.

## Release package

This procedure makes a local archive. It does not install the app or publish a release.

1. From the repository root, start the package script.

   ```sh
   ./Scripts/package-release.sh
   ```

2. In the `build` folder, find the archive and its checksum file.

   | File | Contents |
   | --- | --- |
   | `SpatialRelay-<version>-arm64.zip` | Spatial Relay for Apple silicon and the MIT license |
   | `SpatialRelay-<version>-arm64.zip.sha256` | SHA-256 checksum of the archive |

3. In Terminal, go to the `build` folder.

   ```sh
   cd build
   ```

4. In the command, replace `<version>` with the version in the file name.
5. Compare the archive with the checksum file.

   ```sh
   shasum -a 256 -c "SpatialRelay-<version>-arm64.zip.sha256"
   ```

6. Make sure that the result is `OK`.

The script gets the version from `MARKETING_VERSION` in the app target. The app has an ad hoc signature without Apple notarization. The archive does not include [Spatial Timing](latency.md).

[Contributing](../CONTRIBUTING.md) · [Documentation](README.md)
