# Playback controls

[Install Spatial Relay](installation.md) before you start. The relay is off each time you open Spatial Relay.

## Start playback

The source app supplies the audio. Spatial Relay sends this audio to the Mac output. macOS controls the Spatial Audio mode for Spatial Relay.

1. Connect your [compatible AirPods](https://support.apple.com/guide/airpods/dev00eb7e0a3/web) to the Mac.
2. In **System Settings → Sound → Output**, select the AirPods.
3. If the source app has an output selector, select the same AirPods.
4. Start stereo playback in the source app.
5. If the relay controls are closed, click the waveform icon in the menu bar.
6. If the source name is incorrect, [select the source app](#source-selection).
7. Set the switch to **on**.
8. If macOS shows the system audio dialog, click **Allow**.
9. Make sure that the meter shows a signal.
10. During playback, open the AirPods menu in the menu bar.
11. For **Spatial Relay**, select **Spatial Audio → Fixed**.

**Fixed** gives you Spatial Audio without head tracking. The meter shows the source signal only.

<img src="images/controls.webp" width="350" alt="The relay is on. The source is Live. The output is AirPods Max at 48 kHz.">

## Direct playback

If the relay is on, press the shortcut (default **⌥⌘S**) to stop it. The source app sends audio directly to the output. To start the relay again, press the shortcut again.

You can also set the switch to off for direct playback. To stop the relay and close Spatial Relay, click **Quit**.

## Source selection

Spatial Relay saves the selection immediately. A change of source stops the relay.

1. In the relay controls, click the source name.
2. In **Search apps**, enter part of the app name or its bundle identifier.
3. Select the app.

The controls show the selected source name. The switch is off after a change of source.

<img src="images/applications.webp" width="350" alt="The check mark in the Running section identifies Live as the source.">

## Keyboard shortcut

The default shortcut is **Option–Command–S**. You can use it when a different app is active. A change to the shortcut does not stop the relay.

1. In the relay controls, click the gear icon.
2. Below **Toggle shortcut**, click the shortcut button.
3. When **Press keys…** shows, press a key with **Command**, **Option**, or **Control**.
4. Make sure that the button shows the correct shortcut.
5. Click **Save**.

<img src="images/settings.webp" width="350" alt="Settings shows the default shortcut, the × button, Reset, and Save.">

| Task | Action |
| --- | --- |
| Cancel key entry | Press **Escape**. |
| Remove the shortcut | If key entry is active, press **Escape**. Click **×**. Then click **Save**. |
| Set the default shortcut | Click **Reset**. Then click **Save**. |
| Discard changes | Click the back arrow before you click **Save**. |

## Menu bar icons

Click the waveform icon to open or close the relay controls. The audio path stays the same.

| Icon | Indication or instruction |
| --- | --- |
| Waveform in a circle (outline) | The relay is off. |
| Waveform in a filled circle | The relay is on. |
| Three dots in a circle | Wait for the waveform or the warning triangle. |
| Warning triangle | The relay is off. Open the controls to read the error message. |

[Correct a playback problem](troubleshooting.md) · [Documentation](README.md)
