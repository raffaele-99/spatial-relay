# Spatial Relay

A macOS menu-bar companion that sends a selected application's stereo output through Apple's Spatialize Stereo renderer. It defaults to Ableton Live.

Based on [Spatial Relay by shevlfs](https://github.com/shevlfs/spatial-relay), used under its MIT license. This fork adds a menu-bar control panel, a configurable source application, and a recordable global keyboard shortcut.

## Use

1. Open Spatial Relay. Select your AirPods as the Mac's output. If your source app has its own output-device setting, select the same AirPods there (System Default in Live also works when it follows the AirPods).
2. Start playback in the source app, then turn on the switch beside the level meter. In Live, its audio engine must be enabled. Allow **System Audio Recording** if macOS asks.
3. While the relay is running, open the macOS AirPods/Sound menu. For **Spatial Relay**, select **Spatial Audio → Fixed**. Fixed provides the effect without head tracking.

Click the companion's waveform icon in the menu bar to open the dropdown, then use the switch to turn the relay on or off. Opening or closing the dropdown does not change audio routing. **Option–Command–S** toggles the relay directly by default. A filled icon means the relay is enabled; an outline means it is bypassed. Click outside the dropdown to dismiss it; **Quit** stops the relay and exits.

The compact dropdown uses native macOS popover styling and Liquid Glass buttons on macOS 26 or later, with standard buttons on earlier versions.

The global shortcut does not require Accessibility access. If another application has registered the shortcut, the controls show that it is unavailable and the menu-bar toggle remains usable.

The app starts bypassed. The switch reflects relay routing; Apple's Spatial Audio setting is controlled separately in the AirPods menu. Select Fixed once for the intended listening mode.

## Settings

Click the source app selector to open a searchable app list inside the same dropdown. Running apps appear first, followed by apps found in the Applications folders; the current source has a checkmark. Selecting an app saves it immediately and returns to the controls. Choosing a different app stops the current relay and restores direct audio; enable the relay to listen to the new source. One source app is selected at a time.

Click the gear to switch to shortcut **Settings** inside the same dropdown. The back arrow returns to the relay controls.

- **Toggle shortcut:** click the shortcut button, then press a key combination containing Command, Option, or Control. Escape cancels recording. The **×** button clears the shortcut while leaving the dropdown toggle available.
- **Save** applies and remembers the shortcut across launches, then returns to the controls. Going back or dismissing the dropdown discards unsaved shortcut edits. **Reset** selects Option–Command–S; click Save to apply.

Changing only the shortcut leaves audio running. The old shortcut is temporarily suspended during recording, then restored until Save. If macOS rejects the new registration, the old binding and saved settings remain intact. A shortcut can still overlap an application's ordinary menu commands, so choose a combination you do not use there.

## Behavior

The app taps audio processes matching the selected application's bundle ID, its helper bundle IDs, or executables inside its application bundle. The companion excludes itself. Other applications continue playing directly. The source's direct output is suppressed only while the process tap is being read. Bypass discards queued relay audio, stops capture, and releases the private aggregate device and tap so the source plays directly again.

Audio stays in memory as stereo Float32 PCM. The relay does not save or transmit audio. It warms up Apple's renderer with silence while the source still plays directly. Once capture begins, each Core Audio callback publishes a complete stereo block with its hardware timestamp and wakes the playback worker.

The worker converts capture time to a presentation deadline using the I/O period, the device's output latency, and a scheduling margin of at least 60 ms or three output periods, whichever is longer. It compares the renderer's clock with this target while audio plays. After a stall it skips expired blocks and fades in for up to 2 ms. Repeated missed deadlines can add up to 40 ms of headroom. The margin can return to baseline at a break in the stream after 30 seconds without a miss. The scheduling margin is only part of the delay you hear.

Changing output devices or restarting the source's audio process stops the relay. Start it again after selecting the new output. Changes between Fixed, Head Tracked, and Off in the AirPods menu can briefly interrupt audio while Apple's renderer reconfigures.

## Build and install

Requires an Apple silicon Mac, macOS 14.2 or later, and Xcode 26 or later. Run:

```sh
./Scripts/install-local.sh
```

This builds a locally signed Release app and installs it into `~/Applications/Spatial Relay.app`. Quit an existing copy before reinstalling.

## Verify

Run the transport, process-selection, settings-persistence, and shortcut-registration tests:

```sh
xcodebuild -project SpatialRelay.xcodeproj -scheme SpatialRelay -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build CODE_SIGNING_ALLOWED=NO test
```

### Measure digital delay and continuity

The optional [latency probe](Tools/LatencyProbe) builds separately using the app's capture bridge, scheduler and renderer. It generates a quiet, deterministic stereo signal in a helper process and taps only the helper and its own renderer. macOS may ask for System Audio Recording permission for Spatial Timing. The probe compares both channels in memory and saves only test statistics. It never changes the default device, source selection, volume or AirPods settings.

Use BlackHole 2ch at 48 kHz for a silent test, or select AirPods at 48 kHz for a real output route. The arguments are the route, signal duration in seconds (2–120), and an optional simulated worker stall in milliseconds (0 or 100–800). Run one example at a time. The script reuses the signed probe until its sources change. Use `./Scripts/check-latency.sh build` to compile and verify it without starting audio.

```sh
./Scripts/check-latency.sh blackhole 10 0
./Scripts/check-latency.sh blackhole 10 420
./Scripts/check-latency.sh airpods 30 0
```

The probe matches the input and output waveforms in 128-frame windows, checks continuity, and reports the difference between their Core Audio timestamps. A normal run must stay within the scheduling margin plus two output periods and 5 ms, with at most 3 ms of measured variation. A stall run must also recover once, skip only the expected interval within the analysis tolerance, and resume without replaying stale audio. Unmatched output and skipped input can describe the same gap. Do not add those counts. This test measures digital relay delay. It cannot establish Bluetooth or acoustic latency, or verify that macOS applied the Fixed spatial effect.

### Check the installed app

With the selected source playing and its output set to the AirPods, quit the normal app and launch its smoke test through LaunchServices. This uses the saved source setting, performs three six-second relay/bypass cycles, checks for signal and expired frames, and verifies that each stop releases the tap resources. The scheduled host delay includes the route's reported hardware latency. The pending PCM figure covers only blocks waiting in the capture ring.

```sh
open -W --stdout /tmp/spatial-relay-smoke.log --stderr /tmp/spatial-relay-smoke-errors.log ~/Applications/Spatial\ Relay.app --args --smoke-test
cat /tmp/spatial-relay-smoke.log
```

The smoke test temporarily changes the source's audio routing and may trigger the macOS audio-capture permission prompt. It stores no audio. Keep the source playing throughout all three cycles. Listen with Apple's mode set to Fixed to verify the audible spatial effect. Check that the menu-bar click only opens the dropdown, and that the switch and your chosen shortcut toggle the relay.

Launch with `open`, rather than executing the binary from a terminal. macOS can attribute a directly launched binary's capture request to the terminal, reject it for lacking an audio-capture usage description, and deliver silent buffers without a capture API error.

## License

MIT. See [LICENSE](LICENSE).
