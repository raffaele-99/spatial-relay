import AppKit
import Carbon
import Combine

@MainActor
protocol ShortcutRegistering: AnyObject {
    func register(_ shortcut: GlobalShortcut) throws -> UInt32
    func unregister(_ token: UInt32)
}

@MainActor
final class ShortcutController {
    private let backend: any ShortcutRegistering
    private var token: UInt32?
    private(set) var shortcut: GlobalShortcut?
    private(set) var isSuspended = false
    var isRegistered: Bool { token != nil }

    init(backend: any ShortcutRegistering) { self.backend = backend }

    func replace(with candidate: GlobalShortcut?) throws {
        guard candidate?.isValid ?? true else { throw SettingsError.invalidConfiguration }
        if let candidate, let shortcut, candidate.hasSameBinding(as: shortcut), token != nil { return }
        // Reserve the new binding before releasing the old one. A conflict leaves it intact.
        let replacement = try candidate.map { try backend.register($0) }
        if let token { backend.unregister(token) }
        token = replacement
        shortcut = candidate
        isSuspended = false
    }

    func suspend() {
        if let token { backend.unregister(token) }
        token = nil
        isSuspended = true
    }

    func resume() throws {
        guard isSuspended else { return }
        try replace(with: shortcut)
    }

    func shutdown() {
        if let token { backend.unregister(token) }
        token = nil
    }
}

@MainActor
final class CarbonShortcutBackend: ShortcutRegistering {
    private let onPress: () -> Void
    private var handler: EventHandlerRef?
    private var registrations: [UInt32: EventHotKeyRef] = [:]
    private var nextID: UInt32 = 1

    init(onPress: @escaping () -> Void) { self.onPress = onPress }

    deinit {
        MainActor.assumeIsolated {
            for reference in registrations.values { UnregisterEventHotKey(reference) }
            if let handler { RemoveEventHandler(handler) }
        }
    }

    func register(_ shortcut: GlobalShortcut) throws -> UInt32 {
        if handler == nil {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var identifier = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
                guard status == noErr, identifier.signature == 0x41535054 else { return OSStatus(eventNotHandledErr) }
                return MainActor.assumeIsolated {
                    let backend = Unmanaged<CarbonShortcutBackend>.fromOpaque(context).takeUnretainedValue()
                    guard backend.registrations[identifier.id] != nil else { return OSStatus(eventNotHandledErr) }
                    backend.onPress()
                    return noErr
                }
            }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { throw SettingsError.shortcutUnavailable(status) }
        }
        let identifier = nextID
        nextID &+= 1
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                        EventHotKeyID(signature: 0x41535054, id: identifier),
                                        GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference)
        guard status == noErr, let reference else { throw SettingsError.shortcutUnavailable(status) }
        registrations[identifier] = reference
        return identifier
    }

    func unregister(_ token: UInt32) {
        if let reference = registrations.removeValue(forKey: token) { UnregisterEventHotKey(reference) }
    }
}

@MainActor
final class ShortcutRecorder: ObservableObject {
    @Published var candidate: GlobalShortcut?
    @Published private(set) var isRecording = false
    @Published private(set) var error: String?
    private var monitor: Any?
    private var focusObservers: [NSObjectProtocol] = []
    private let recordingChanged: (Bool) -> Void

    init(shortcut: GlobalShortcut?, recordingChanged: @escaping (Bool) -> Void) {
        candidate = shortcut
        self.recordingChanged = recordingChanged
    }

    deinit {
        MainActor.assumeIsolated {
            if let monitor { NSEvent.removeMonitor(monitor) }
            focusObservers.forEach(NotificationCenter.default.removeObserver)
        }
    }

    func start() {
        guard !isRecording else { stop(); return }
        error = nil
        isRecording = true
        recordingChanged(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, self.isRecording else { return false }
                if event.keyCode == 53 { self.stop(); return true }
                guard !event.isARepeat else { return true }
                guard let shortcut = GlobalShortcut(event: event) else {
                    self.error = "Include Command, Option, or Control with the key. Escape cancels."
                    return true
                }
                self.candidate = shortcut
                self.stop()
                return true
            }
            return handled ? nil : event
        }
        for name in [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification] {
            focusObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            })
        }
    }

    func stop() {
        guard isRecording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        focusObservers.forEach(NotificationCenter.default.removeObserver)
        focusObservers.removeAll()
        isRecording = false
        recordingChanged(false)
    }

    func clear() { stop(); candidate = nil; error = nil }
}
