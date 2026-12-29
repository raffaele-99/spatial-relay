# Local installation

## Requirements

- An Apple silicon Mac with macOS 14.2 or higher for playback
- [Xcode 26 or higher](https://developer.apple.com/xcode/system-requirements) on a compatible Mac for the build
- Git access to this repository

## Install the app

1. Open Xcode to complete the Xcode installation.
2. In Terminal, get a copy of the repository.

   ```sh
   git clone https://github.com/raffaele-99/spatial-relay.git
   cd spatial-relay
   ```

3. Get the active Xcode version.

   ```sh
   xcodebuild -version
   ```

4. If necessary, select Xcode 26 or higher in **Xcode → Settings → Locations → Command Line Tools**.
5. If Spatial Relay is open, click **Quit** in the relay controls.
6. From the root of the repository, start the installer.

   ```sh
   ./Scripts/install-local.sh
   ```

7. Make sure that the last line starts with `Installed`.
8. Open the app.

   ```sh
   open "$HOME/Applications/Spatial Relay.app"
   ```

The waveform icon shows in the menu bar. Spatial Relay starts with direct playback. For the audio setup, refer to [Start playback](playback.md#start-playback).

The installer makes a Release build with an ad hoc signature. It does a signature check before and after the copy to `~/Applications/Spatial Relay.app`.

## Update the app

1. In the relay controls, click **Quit**.
2. From the repository root, get the Git status.

   ```sh
   git status --short --branch
   ```

3. If the branch is not `main` or there are local changes, stop the update.
4. Get the changes from `origin`.

   ```sh
   git pull --ff-only origin main
   ```

5. If Git shows an error, stop the update.
6. Start the installer again.

   ```sh
   ./Scripts/install-local.sh
   ```

7. Open `~/Applications/Spatial Relay.app`.

## Remove the app

1. In the relay controls, click **Quit**.
2. Make sure that the source app has direct playback.
3. In Finder, move `~/Applications/Spatial Relay.app` to the Trash.

This procedure keeps the source selection and the shortcut in the macOS user preferences.

[Playback controls](playback.md) · [Documentation](README.md)
