# Contributing to Spatial Relay

If the problem concerns audio privacy or capture without permission, follow the [security policy](SECURITY.md).

## Report a playback problem

1. Try the [troubleshooting procedure](docs/troubleshooting.md) for the symptom.
2. Search the [issues](https://github.com/raffaele-99/spatial-relay/issues) for the same symptom.
3. If there is no report, [open a bug report](https://github.com/raffaele-99/spatial-relay/issues/new?template=bug_report.yml).

Include the macOS version, the source app, the output model, and the sample rate. Give the steps to reproduce the problem. State the result with the relay on and with the relay off.

Remove personal names and file paths from screenshots and logs. Do not attach audio.

## Prepare a change

1. Create a branch from `main` for one change.
2. For a change to app logic, add or update a test.
3. For a change to the controls, update the applicable [playback instructions](docs/playback.md).
4. Do the [verification checks](docs/verification.md) for the change.
5. Open a pull request with `main` as the base branch.

For changes to audio routing, make sure that direct playback starts again when the relay stops or fails. Identify the output model and the checks that you did. Include the checks that you could not do.

Keep build products, signing credentials, Xcode user data, and audio files out of the commit.

Contributions are subject to the [MIT License](LICENSE).
