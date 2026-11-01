import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class RelayViewModel: ObservableObject {
    enum CheckState {
        case ready
        case warning
        case unavailable
    }

    struct Message: Equatable {
        enum Kind {
            case info
            case warning
            case error
        }

        let kind: Kind
        let text: String
    }

    @Published private(set) var sourceDetail = "Looking for the source application…"
    @Published private(set) var sourceState: CheckState = .warning
    @Published private(set) var outputDetail = "Looking for the current output…"
    @Published private(set) var outputState: CheckState = .warning
    @Published private(set) var message: Message?
    @Published private(set) var isRelaying = false
    @Published private(set) var isBusy = false
    @Published private(set) var meterLevel: CGFloat = 0
    @Published private(set) var latencyLabel = "~80 ms prebuffer"
    @Published var shortcutAvailable = false
    @Published var shortcutError: String?
    @Published private(set) var configuration: RelayConfiguration
    @Published private(set) var sourceIcon: NSImage
    var registerShortcut: ((GlobalShortcut?) throws -> Void)?
    var setShortcutRecording: ((Bool) -> Void)?
    @Published var isShowingSettings = false
    @Published var isShowingApplications = false

    private let coordinator: AudioRelayCoordinator
    private let settingsStore: RelaySettingsStore
    private let startupQueue = DispatchQueue(
        label: "com.lucafuda.AbletonSpatial.startup",
        qos: .userInitiated
    )
    private var discovery: RelayDiscovery?
    private var meterTimer: Timer?
    private var healthTick = 0
    private var startupOperationID: UUID?
    private var terminationCleanupIsRunning = false
    private var terminationCompletions: [() -> Void] = []
    private(set) var isReadyToTerminate = false

    init(settingsStore: RelaySettingsStore = RelaySettingsStore()) {
        self.settingsStore = settingsStore
        let configuration = settingsStore.load()
        self.configuration = configuration
        sourceIcon = Self.applicationIcon(for: configuration.source)
        coordinator = AudioRelayCoordinator(source: configuration.source)
    }

    static func applicationIcon(for source: SourceApplication) -> NSImage {
        let workspace = NSWorkspace.shared
        if let path = source.bundlePath, FileManager.default.fileExists(atPath: path) {
            return workspace.icon(forFile: path)
        }
        if let url = workspace.urlForApplication(withBundleIdentifier: source.bundleIdentifier) {
            return workspace.icon(forFile: url.path)
        }
        return workspace.icon(for: .applicationBundle)
    }

    var shortcutDescription: String {
        guard let shortcut = configuration.shortcut else { return "Global shortcut: Not set" }
        return shortcutAvailable ? "Global shortcut: \(shortcut.displayName)" : "Shortcut unavailable; use the menu bar icon."
    }

    var outputName: String { discovery?.outputDevice?.name ?? outputDetail }

    var outputSampleRate: String? {
        guard let sampleRate = discovery?.outputDevice?.sampleRate else { return nil }
        return (sampleRate / 1_000).formatted(.number.precision(.fractionLength(0...1))) + " kHz"
    }

    func saveConfiguration(_ candidate: RelayConfiguration, completion: @escaping @MainActor @Sendable (Error?) -> Void) {
        guard !isBusy, !isReadyToTerminate else { completion(SettingsError.busy); return }
        guard candidate.isValid else { completion(SettingsError.invalidConfiguration); return }
        let previous = configuration
        let changesShortcut = candidate.shortcut != previous.shortcut
        do {
            if changesShortcut { try registerShortcut?(candidate.shortcut) }
            if candidate.source == previous.source {
                try settingsStore.save(candidate)
                configuration = candidate
                completion(nil)
                return
            }
        } catch {
            completion(error)
            return
        }

        // Stop the old source before publishing or persisting the replacement.
        isBusy = true
        meterTimer?.invalidate()
        meterTimer = nil
        let coordinator = coordinator
        startupQueue.async { [weak self] in
            let result = Result { try coordinator.setSource(candidate.source) }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isBusy = false
                    self.isRelaying = false
                    self.meterLevel = 0
                    do {
                        try result.get()
                        try self.settingsStore.save(candidate)
                        self.configuration = candidate
                        self.sourceIcon = Self.applicationIcon(for: candidate.source)
                        self.message = nil
                        self.refresh()
                        completion(nil)
                    } catch {
                        if changesShortcut {
                            do { try self.registerShortcut?(previous.shortcut) }
                            catch { self.shortcutError = error.localizedDescription }
                        }
                        self.message = Message(kind: .error, text: error.localizedDescription)
                        completion(error)
                    }
                }
            }
        }
    }

    deinit {
        MainActor.assumeIsolated {
            meterTimer?.invalidate()
            coordinator.stop()
        }
    }

    var canToggleRelay: Bool {
        if isRelaying { return !isBusy }
        return !isBusy &&
            discovery?.outputDevice != nil &&
            !(discovery?.sourceProcesses.isEmpty ?? true)
    }

    var menuBarSymbolName: String {
        if isBusy { return "ellipsis.circle" }
        if isRelaying { return "waveform.circle.fill" }
        if message?.kind == .error { return "exclamationmark.triangle.fill" }
        return "waveform.circle"
    }

    var menuBarStatusText: String {
        if isBusy { return "Spatial Relay is changing audio state" }
        if isRelaying { return "Spatial Relay is active" }
        if message?.kind == .error { return "Spatial Relay needs attention" }
        return "Spatial Relay is stopped"
    }

    func refresh() {
        // Reopening the menu-bar window calls this view's onAppear again. Do not
        // make the main actor wait on Core Audio while a permission prompt or
        // pipeline startup is already running on the coordinator queue.
        guard !isRelaying, !isBusy else { return }

        do {
            let discovery = try coordinator.discover()
            self.discovery = discovery
            message = nil
            apply(discovery)
        } catch {
            discovery = nil
            sourceDetail = "Unable to inspect audio processes"
            sourceState = .unavailable
            outputDetail = "Unable to inspect the current output"
            outputState = .unavailable
            message = Message(kind: .error, text: error.localizedDescription)
        }
    }

    func toggleRelay() {
        guard !isBusy, !isReadyToTerminate else { return }
        if isRelaying {
            stopRelay()
        } else {
            startRelay()
        }
    }

    func prepareForTermination(completion: @escaping () -> Void) {
        if isReadyToTerminate {
            completion()
            return
        }

        terminationCompletions.append(completion)
        guard !terminationCleanupIsRunning else { return }
        terminationCleanupIsRunning = true

        startupOperationID = nil
        meterTimer?.invalidate()
        meterTimer = nil
        isRelaying = false
        isBusy = true
        meterLevel = 0

        // The serial startup queue gives cleanup strict ordering after a tap
        // creation that may still be waiting for the privacy prompt. AppKit's
        // terminate-later reply keeps the process alive, while leaving the main
        // actor and menu responsive until the source has been safely unmuted.
        let coordinator = coordinator
        startupQueue.async { [weak self] in
            _ = coordinator.stop()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isBusy = false
                    self.isReadyToTerminate = true
                    self.terminationCleanupIsRunning = false
                    let completions = self.terminationCompletions
                    self.terminationCompletions.removeAll()
                    completions.forEach { $0() }
                }
            }
        }
    }

    func quitApplication() {
        NSApplication.shared.terminate(nil)
    }

    private func startRelay() {
        isBusy = true
        message = nil
        let operationID = UUID()
        startupOperationID = operationID
        let coordinator = coordinator

        // Tap creation can wait for Core Audio or a privacy prompt. Keep it off
        // the main actor so the window and progress indicator stay responsive.
        startupQueue.async { [weak self] in
            let result: Result<RelayDiscovery, Error>
            do {
                let discovery = try coordinator.start { [weak self] error in
                    Task { @MainActor in
                        self?.handlePipelineFailure(error)
                    }
                }
                result = .success(discovery)
            } catch {
                result = .failure(error)
            }

            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.completeStart(result, operationID: operationID)
                }
            }
        }
    }

    private func completeStart(
        _ result: Result<RelayDiscovery, Error>,
        operationID: UUID
    ) {
        guard startupOperationID == operationID else { return }
        startupOperationID = nil
        isBusy = false

        switch result {
        case .success(let discovery):
            self.discovery = discovery
            apply(discovery)
            isRelaying = true
            if let output = discovery.outputDevice, !output.isLikelySpatialAudioHeadphones {
                message = Message(
                    kind: .warning,
                    text: "Relay active, but \(output.name) does not look like Spatial Audio-capable AirPods. Choose your AirPods as the Mac's output, then restart the relay."
                )
            } else {
                message = nil
            }
            startMetering()
        case .failure(let error):
            let cleanupFailure = coordinator.stop()
            isRelaying = false
            message = Message(
                kind: .error,
                text: startFailureMessage(cleanupFailure ?? error)
            )
        }
    }

    private func stopRelay() {
        startupOperationID = nil
        isBusy = true
        meterTimer?.invalidate()
        meterTimer = nil
        isRelaying = false
        meterLevel = 0
        let coordinator = coordinator
        startupQueue.async { [weak self] in
            let cleanupFailure = coordinator.stop()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.terminationCleanupIsRunning else { return }
                    self.isBusy = false
                    self.message = cleanupFailure.map {
                        Message(kind: .error, text: $0.localizedDescription)
                    }
                    self.refreshRouteRowsPreservingMessage()
                }
            }
        }
    }

    private func handlePipelineFailure(_ error: Error) {
        startupOperationID = nil
        meterTimer?.invalidate()
        meterTimer = nil
        isRelaying = false
        isBusy = false
        meterLevel = 0
        message = Message(kind: .error, text: error.localizedDescription)
        refreshRouteRowsPreservingMessage()
    }

    private func startMetering() {
        meterTimer?.invalidate()
        healthTick = 0
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRelaying else { return }

                let metrics = self.coordinator.metrics()
                let shapedPeak = CGFloat(pow(max(0, min(1, metrics.peakLevel)), 0.45))
                self.meterLevel = max(shapedPeak, self.meterLevel * 0.72)
                self.latencyLabel = metrics.droppedFrameCount == 0
                    ? "~80 ms prebuffer"
                    : "\(metrics.droppedFrameCount) frames dropped"

                self.healthTick += 1
                if self.healthTick >= 8 {
                    self.healthTick = 0
                    if let failure = self.coordinator.healthFailure() {
                        let cleanupFailure = self.coordinator.stop()
                        self.handlePipelineFailure(cleanupFailure ?? failure)
                    }
                }
            }
        }
    }

    private func apply(_ discovery: RelayDiscovery) {
        if discovery.sourceProcesses.isEmpty {
            sourceDetail = "Open \(configuration.source.name) and start playback"
            sourceState = .unavailable
        } else {
            let activeCount = discovery.sourceProcesses.filter(\.isRunningOutput).count
            sourceDetail = activeCount > 0
                ? "Audio stream detected"
                : "Connected; waiting for playback"
            sourceState = activeCount > 0 ? .ready : .warning
        }

        if let output = discovery.outputDevice {
            outputDetail = "\(output.name) · \(Int(output.sampleRate.rounded())) Hz"
            outputState = output.isLikelySpatialAudioHeadphones ? .ready : .warning
        } else {
            outputDetail = "No default output device"
            outputState = .unavailable
        }

        guard message == nil || message?.kind != .error else { return }

        #if !arch(arm64)
        message = Message(kind: .error, text: RelayError.unsupportedMac.localizedDescription)
        #else
        if discovery.sourceProcesses.isEmpty {
            message = Message(kind: .warning, text: "Open \(configuration.source.name), start playback through your AirPods, then click Refresh.")
        } else if let output = discovery.outputDevice, !output.isLikelySpatialAudioHeadphones {
            message = Message(kind: .warning, text: "The current output does not look like Spatial Audio-capable AirPods. Connect AirPods before starting the relay.")
        } else if !isRelaying {
            message = nil
        }
        #endif
    }

    private func refreshRouteRowsPreservingMessage() {
        let savedMessage = message
        do {
            let discovery = try coordinator.discover()
            self.discovery = discovery
            apply(discovery)
        } catch {
            discovery = nil
            sourceDetail = "Unable to inspect audio processes"
            sourceState = .unavailable
            outputDetail = "Unable to inspect the current output"
            outputState = .unavailable
        }
        message = savedMessage
    }

    private func startFailureMessage(_ error: Error) -> String {
        let description = error.localizedDescription
        if description.localizedCaseInsensitiveContains("permission") ||
            description.localizedCaseInsensitiveContains("denied") ||
            description.localizedCaseInsensitiveContains("operation not permitted") ||
            description.localizedCaseInsensitiveContains("'perm'") ||
            description.contains("560492391") ||
            description.localizedCaseInsensitiveContains("!hog") {
            return "\(description) Allow Spatial Relay in System Settings → Privacy & Security → Screen & System Audio Recording, then relaunch it."
        }
        return description
    }
}
