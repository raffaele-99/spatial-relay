import AppKit
import Carbon
import Combine
import SwiftUI

@main
@MainActor
struct SpatialRelayApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = SpatialRelayApplicationDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class SpatialRelayApplicationDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let viewModel = RelayViewModel()
    private var statusItem: NSStatusItem?
    private let controlsPopover = NSPopover()
    private var observation: AnyCancellable?
    private lazy var shortcuts = ShortcutController(backend: CarbonShortcutBackend { [weak self] in
        self?.viewModel.toggleRelay()
    })
    private var terminationReplyIsPending = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Unit tests use this executable as their host without activating audio or a shortcut.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              NSClassFromString("XCTestCase") == nil else { return }

        if CommandLine.arguments.contains("--smoke-test") {
            runSmokeTest()
            return
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        observation = viewModel.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
        configureShortcuts()
        controlsPopover.behavior = .transient
        controlsPopover.animates = true
        controlsPopover.delegate = self
        let controller = NSHostingController(rootView: ContentView(viewModel: viewModel))
        controller.sizingOptions = [.intrinsicContentSize, .preferredContentSize]
        controlsPopover.contentViewController = controller
        viewModel.refresh()
        updateStatusItem()
        showControls()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showControls()
        return true
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let image = NSImage(systemSymbolName: viewModel.menuBarSymbolName, accessibilityDescription: "Spatial Relay")
        image?.isTemplate = true
        button.image = image
        button.title = ""
        button.toolTip = viewModel.menuBarStatusText
    }

    @objc private func statusItemClicked() {
        if controlsPopover.isShown {
            controlsPopover.performClose(nil)
        } else {
            showControls()
        }
    }

    @objc private func showControls() {
        guard let button = statusItem?.button else { return }
        viewModel.refresh()
        NSApp.activate(ignoringOtherApps: true)
        controlsPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        controlsPopover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        viewModel.setShortcutRecording?(false)
        viewModel.isShowingSettings = false
        viewModel.isShowingApplications = false
    }

    private func configureShortcuts() {
        viewModel.registerShortcut = { [weak self] candidate in
            guard let self else { return }
            try self.shortcuts.replace(with: candidate)
            self.viewModel.shortcutAvailable = self.shortcuts.isRegistered
            self.viewModel.shortcutError = nil
        }
        viewModel.setShortcutRecording = { [weak self] recording in
            guard let self else { return }
            if recording {
                self.shortcuts.suspend()
            } else {
                do {
                    try self.shortcuts.resume()
                    self.viewModel.shortcutError = nil
                } catch {
                    self.viewModel.shortcutError = error.localizedDescription
                }
            }
            self.viewModel.shortcutAvailable = self.shortcuts.isRegistered
        }
        do {
            try viewModel.registerShortcut?(viewModel.configuration.shortcut)
        } catch {
            viewModel.shortcutError = error.localizedDescription
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !viewModel.isReadyToTerminate else { return .terminateNow }
        if !terminationReplyIsPending {
            terminationReplyIsPending = true
            viewModel.prepareForTermination { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        shortcuts.shutdown()
    }

    private func runSmokeTest() {
        // Exercise real capture, rendering and cleanup using this app's privacy identity.
        // Only numeric transport metrics are printed; audio is never written to disk.
        DispatchQueue.global(qos: .userInitiated).async {
            let coordinator = AudioRelayCoordinator(source: RelaySettingsStore().load().source)
            var exitCode: Int32 = 0
            do {
                for cycle in 1...3 {
                    let discovery = try coordinator.start { error in
                        print("PIPELINE FAILURE: \(error.localizedDescription)")
                        fflush(stdout)
                    }
                    print("Cycle \(cycle): started for \(discovery.sourceProcesses.count) source process(es), output \(discovery.outputDevice?.name ?? "unknown")")
                    fflush(stdout)
                    var peak: Float = 0
                    for _ in 0..<30 {
                        Thread.sleep(forTimeInterval: 0.2)
                        peak = max(peak, coordinator.metrics().peakLevel)
                        if let error = coordinator.healthFailure() { throw error }
                    }
                    let metrics = coordinator.metrics()
                    print("Cycle \(cycle): \(metrics.capturedFrameCount) frames, \(metrics.callbackCount) callbacks, peak \(peak), dropped \(metrics.droppedFrameCount)")
                    print("Cycle \(cycle): renderer active \(metrics.playback.isRendering), playback clock \(metrics.playback.seconds) seconds")
                    let playback = metrics.playback
                    print("Cycle \(cycle): scheduled \(playback.scheduledFrames) frames, expired \(playback.discardedFrames), recoveries \(playback.recoveries)")
                    print("Cycle \(cycle): margin \(playback.schedulingMargin * 1000) ms, scheduled host delay \(playback.scheduledDelay * 1000) ms, pending PCM \(metrics.pendingMilliseconds) ms")
                    print("Cycle \(cycle): longest callback-to-worker delay \(playback.maximumWakeDelay * 1000) ms")
                    guard metrics.capturedFrameCount > 0, metrics.droppedFrameCount == 0 else {
                        throw RelayError.captureFailed("smoke test received no frames or dropped frames")
                    }
                    guard playback.scheduledFrames > 0, playback.isRendering, playback.seconds > 0 else {
                        throw RelayError.rendererFailed("the playback clock did not advance")
                    }
                    guard peak > 0 else {
                        throw RelayError.captureFailed("no signal detected. Check playback and System Audio Recording permission")
                    }
                    guard playback.discardedFrames == 0 else {
                        throw RelayError.rendererFailed("the scheduler missed a deadline")
                    }
                    let stopTime = Date()
                    if let error = coordinator.stop() { throw error }
                    guard coordinator.hasReleasedResources else { throw RelayError.cleanupFailed("resources remain after stop") }
                    print("Cycle \(cycle): stopped in \(Int(Date().timeIntervalSince(stopTime) * 1000)) ms; all resources released")
                    fflush(stdout)
                    Thread.sleep(forTimeInterval: 0.5)
                }
                print("PASS: three capture/playback/bypass cycles. Spatial effect still requires a listening check in Fixed mode.")
            } catch {
                print("FAIL: \(error.localizedDescription)")
                exitCode = 1
            }
            if let error = coordinator.stop() {
                print("CLEANUP FAILURE: \(error.localizedDescription)")
                exitCode = 1
            }
            fflush(stdout)
            exit(exitCode)
        }
    }
}
