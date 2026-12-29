# Troubleshooting

## The source app is missing

1. Open the source app.
2. In the relay controls, click the source name.
3. Clear **Search apps**.
4. Find the app in the **Running** section.

The list also includes apps in the Applications folders. If two apps have the same bundle identifier, the list shows only one of them.

## The switch is not available

The relay must have a source process and an output device. The **Running** section can include apps without an audio stream.

1. Select the AirPods as the Mac output.
2. If the source app has an output selector, select the same output.
3. If you use Ableton Live, make sure that the audio engine is on.
4. Start playback in the source app.
5. In the relay controls, click **Refresh audio devices** (the circular arrow).

The controls show the output name and the sample rate. The switch is available when Spatial Relay finds the source process and the output.

## There is no sound

1. Set the switch to off.
2. Listen for direct playback.
3. If there is no sound, correct the output selection or the volume in the source app.
4. When you hear direct playback, set the switch to on.
5. If the meter stays at zero, do the [access check](#system-audio-access).

If the meter shows a signal, compare the output name in the controls with the Mac output name. If the names are different, do the [output change procedure](#the-relay-stops-after-a-change).

## System audio access

1. In the relay controls, click **Quit**.
2. Open **System Settings → Privacy & Security → Screen & System Audio Recording**.
3. If **Spatial Relay** is in the list, give it access to system audio.
4. Open **Spatial Relay** from the Applications folder in your home folder.
5. Do the [playback procedure](playback.md#start-playback).

[Access to system audio](https://support.apple.com/guide/mac-help/mchld6aa7d23/mac) is sufficient. Screen capture is not necessary.

## There is sound without the spatial effect

1. Make sure that you have [compatible AirPods](https://support.apple.com/guide/airpods/dev00eb7e0a3/web).
2. Start playback in the source app.
3. Set the switch to on.
4. In the AirPods menu, find **Spatial Relay**.
5. For **Spatial Relay**, select **Spatial Audio → Fixed**.

macOS saves the mode for each app. A filled waveform icon shows that the relay is on. The icon does not identify the mode.

## The sound has a delay

The relay and Bluetooth transmission each add audio delay.

1. Set the relay switch to off.
2. Compare the delay with the relay off and on.
3. For an instrument, use direct playback.

## The relay stops after a change

An output change can stop the relay. This can also occur if the source app replaces its audio process.

1. If the relay is on, set the switch to off.
2. Make sure that the Mac and the source app use the same output.
3. If the error gives two sample rates, set the source and the output to the same rate.
4. Start playback again.
5. Click **Refresh audio devices**.
6. Set the switch to on.

## Spatial Relay cannot release the audio tap

1. Click **Quit**.
2. Make sure that you can hear direct playback before you open Spatial Relay again.
3. If direct playback does not start, [send a private report](../SECURITY.md).

## The shortcut is not available

A different app can have the same shortcut. If macOS rejects a new shortcut, Spatial Relay keeps the previous shortcut.

1. Use the switch to control the relay.
2. [Set a different shortcut](playback.md#keyboard-shortcut).
3. During playback, press the new shortcut.
4. Make sure that the waveform icon changes.

[Playback controls](playback.md) · [Documentation](README.md)
