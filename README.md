# <img src="SpatialRelay/Assets.xcassets/AppIcon.appiconset/AppIcon-128.png" width="46" height="46" align="absmiddle" alt=""> Spatial Relay

Listen to Ableton Live or another Mac app with Apple’s Spatial Audio on AirPods. Choose the source in the menu bar, then press <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>S</kbd> to compare spatial and direct playback. Other apps keep their usual output.

<picture>
  <source media="(max-width: 640px)" srcset="docs/images/controls.webp">
  <img src="docs/images/spatial-relay.webp" alt="Spatial Relay with Live selected as the source and AirPods Max as the output. The switch is on." width="980">
</picture>

## Install from source

Spatial Relay runs on Apple silicon with macOS 14.2 or later. For Spatial Audio, use [compatible AirPods](https://support.apple.com/guide/airpods/dev00eb7e0a3/web).

Build with [Xcode 26 or later](https://developer.apple.com/xcode/system-requirements) on a supported Mac. Quit any open copy of Spatial Relay first.

```sh
git clone https://github.com/raffaele-99/spatial-relay.git
cd spatial-relay
./Scripts/install-local.sh
open "$HOME/Applications/Spatial Relay.app"
```

The installer puts Spatial Relay in `~/Applications`. See how to [update](docs/installation.md#update-the-app) or [uninstall](docs/installation.md#remove-the-app) it.

## Listen with Spatial Audio

1. Select your AirPods as the Mac’s audio output. If your app has its own output setting, select the same AirPods there.
2. Start playback and click the waveform icon in the menu bar. Click the source name to choose an app. Ableton Live is the default.
3. Turn on the switch beside the meter. If macOS asks for permission to record system audio, click **Allow**.
4. While audio plays, open the AirPods menu in macOS. Choose **Spatial Audio → Fixed** for **Spatial Relay** to listen without head tracking.

Press **Option–Command–S** to toggle the relay without leaving your app. The relay starts off and adds delay when active. Use direct playback when playing an instrument.

Spatial Relay [processes audio in memory](docs/audio-routing.md#audio-data). It never saves audio or sends it over the network.

[Change the shortcut](docs/playback.md#keyboard-shortcut) · [Troubleshooting](docs/troubleshooting.md) · [Documentation](docs/README.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

Based on [Spatial Relay by shevlfs](https://github.com/shevlfs/spatial-relay). Released under the [MIT License](LICENSE).
