import AppKit
import Carbon
import Foundation

struct SourceApplication: Codable, Equatable, Sendable {
    static let companionBundleID = "com.lucafuda.AbletonSpatial"
    static let ableton = SourceApplication(bundleIdentifier: "com.ableton.live", name: "Ableton Live", bundlePath: nil)

    let bundleIdentifier: String
    let name: String
    let bundlePath: String?

    var isValid: Bool {
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        return !identifier.isEmpty && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            identifier.lowercased() != Self.companionBundleID.lowercased() &&
            !identifier.lowercased().hasPrefix(Self.companionBundleID.lowercased() + ".")
    }
}

enum SourceProcessMatcher {
    static func matches(source: SourceApplication, bundleIdentifier: String, applicationName: String,
                        executablePath: String? = nil) -> Bool {
        guard source.isValid else { return false }
        let bundle = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ownBundle = SourceApplication.companionBundleID.lowercased()
        guard bundle != ownBundle, !bundle.hasPrefix(ownBundle + ".") else { return false }
        let target = source.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if bundle == target || bundle.hasPrefix(target + ".") { return true }
        // Some applications use a separate bundle-ID namespace for embedded audio helpers.
        if let root = source.bundlePath, let executablePath {
            let prefix = URL(fileURLWithPath: root).standardizedFileURL.path + "/Contents/"
            if URL(fileURLWithPath: executablePath).standardizedFileURL.path.hasPrefix(prefix) { return true }
        }
        // A name is only a fallback when macOS supplied no bundle identity.
        return bundle.isEmpty && applicationName.caseInsensitiveCompare(source.name) == .orderedSame
    }
}

struct GlobalShortcut: Codable, Equatable, Sendable {
    static let `default` = GlobalShortcut(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(optionKey | cmdKey), keyLabel: "S")
    static let supportedModifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey)

    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String

    var isValid: Bool {
        let modifierKeys: Set<UInt32> = [53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
        return keyCode < 128 && !modifierKeys.contains(keyCode) &&
            modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 &&
            modifiers & ~Self.supportedModifiers == 0 &&
            !keyLabel.isEmpty && keyLabel.count <= 16 &&
            keyLabel.rangeOfCharacter(from: .controlCharacters) == nil
    }

    var displayName: String {
        var result = ""
        if modifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        return result + keyLabel
    }

    func hasSameBinding(as other: GlobalShortcut) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    @MainActor
    init?(event: NSEvent) {
        var flags: UInt32 = 0
        if event.modifierFlags.contains(.control) { flags |= UInt32(controlKey) }
        if event.modifierFlags.contains(.option) { flags |= UInt32(optionKey) }
        if event.modifierFlags.contains(.shift) { flags |= UInt32(shiftKey) }
        if event.modifierFlags.contains(.command) { flags |= UInt32(cmdKey) }
        let labels: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 76: "⌤", 117: "⌦",
            115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
            123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
            105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20"
        ]
        self.init(keyCode: UInt32(event.keyCode), modifiers: flags,
                  keyLabel: labels[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "").uppercased())
        guard isValid else { return nil }
    }

    init(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }
}

struct RelayConfiguration: Codable, Equatable, Sendable {
    static let `default` = RelayConfiguration(source: .ableton, shortcut: .default)
    var source: SourceApplication
    var shortcut: GlobalShortcut?

    var isValid: Bool { source.isValid && (shortcut?.isValid ?? true) }
}

struct RelaySettingsStore {
    static let key = "relayConfiguration.v1"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> RelayConfiguration {
        guard let data = defaults.data(forKey: Self.key),
              let configuration = try? JSONDecoder().decode(RelayConfiguration.self, from: data),
              configuration.isValid else { return .default }
        return configuration
    }

    func save(_ configuration: RelayConfiguration) throws {
        guard configuration.isValid else { throw SettingsError.invalidConfiguration }
        defaults.set(try JSONEncoder().encode(configuration), forKey: Self.key)
    }
}

enum SettingsError: LocalizedError {
    case invalidConfiguration
    case invalidApplication
    case captureSelf
    case shortcutUnavailable(OSStatus)
    case busy

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration: "Choose an application and a shortcut containing Command, Option, or Control."
        case .invalidApplication: "Choose a macOS application (.app)."
        case .captureSelf: "Choose another application. The companion cannot capture its own output."
        case .shortcutUnavailable: "That shortcut could not be registered. It may already be in use. Choose another combination."
        case .busy: "Wait for the relay to finish switching, then try again."
        }
    }
}
