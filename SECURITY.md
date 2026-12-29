# Security and audio privacy

## When to send a private report

Send a private report if one of these problems occurs.

- Spatial Relay captures audio from an app outside the [source selection](docs/audio-routing.md#capture-limits).
- Capture continues after you stop the relay.
- Spatial Relay saves audio to a file or sends audio through a network.
- Direct playback does not start again after you quit Spatial Relay.
- Spatial Relay captures audio without the necessary macOS permission.

## How to send a report

1. Contact the repository owner, [@raffaele-99](https://github.com/raffaele-99), through an existing private channel.
2. If you have no private channel, request one in a [repository issue](https://github.com/raffaele-99/spatial-relay/issues/new?title=Private%20security%20contact%20requested). Do not include details of the problem.
3. Send the details only through the private channel.

Include the app version or commit, macOS version, source app, and output model. Give the sequence of actions and the result. Specify whether direct playback started again after you stopped the relay.

Do not send audio, passwords, or unedited diagnostic logs. Remove personal names, device identifiers, and file paths from the report.
