import Foundation

enum RelayError: LocalizedError {
    case unsupportedMac
    case sourceNotRunning(String)
    case noOutputDevice
    case unsupportedTapFormat(String)
    case rendererFailed(String)
    case captureFailed(String)
    case cleanupFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedMac:
            "Spatial Audio on Mac requires Apple silicon."
        case .sourceNotRunning(let name):
            "\(name) has no available audio stream. Open it and start playback, then refresh."
        case .noOutputDevice:
            "macOS has no default audio output device."
        case .unsupportedTapFormat(let detail):
            "The source produced an audio format this relay cannot handle (\(detail))."
        case .rendererFailed(let detail):
            "The spatial audio renderer stopped (\(detail))."
        case .captureFailed(let detail):
            "Audio capture failed (\(detail))."
        case .cleanupFailed(let detail):
            "Spatial Relay could not fully release the audio tap (\(detail)). It attempted to restore direct output; quit the app before retrying."
        }
    }
}
