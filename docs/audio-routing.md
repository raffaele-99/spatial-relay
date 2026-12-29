# Audio routing

Spatial Relay connects one source app to the default audio output of the Mac. The source app and Spatial Relay must use the same device. The output name in the controls identifies the Mac output.

## Audio paths

| Relay state | Path to the output |
| --- | --- |
| Off | Source app → Mac output |
| Start | The source app has direct playback while the Apple renderer processes silence. |
| On | Source app → Core Audio tap → Spatial Relay → Apple renderer → Mac output |
| Stop | Spatial Relay discards the audio in the queue. Core Audio lets the source app use direct playback again. |

A tap gives Spatial Relay access to the audio from the selected processes. Core Audio mutes their direct output only while Spatial Relay reads the tap. This prevents a second copy of the signal at the output.

The Apple renderer uses the Spatial Audio mode for **Spatial Relay**. A change to the mode can cause a short interruption. The switch in Spatial Relay does not change this mode.

## Capture limits

You can select one app at a time. For example, a browser can send audio from two tabs to the same audio process. Spatial Relay cannot select only one of those tabs.

The tap does not include Spatial Relay. It selects audio processes that have one or more of these properties.

- The process has the bundle identifier of the source app.
- The bundle identifier starts with the identifier of the source app and a period.
- The executable file is in the `Contents` folder of the selected app bundle.
- The process has no bundle identifier, and its app name agrees with the selected name.

If the source app moves playback to a different audio process, the relay can stop. [Start the relay again](troubleshooting.md#the-relay-stops-after-a-change) to select the new process.

## Audio data

A private aggregate device supplies the stereo signal from the tap. The tap and the output must have the same sample rate. The [latency test](latency.md) uses 48 kHz. The relay can use other sample rates.

Spatial Relay keeps the audio in memory as 32-bit floating-point samples. It does not save audio in files or send audio through a network.

The user preferences contain the source name, bundle identifier, and shortcut. If the app path is available, the preferences also contain that path.

[Playback controls](playback.md) · [Documentation](README.md)
