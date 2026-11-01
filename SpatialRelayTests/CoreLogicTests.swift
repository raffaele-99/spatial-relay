import AppKit
import Carbon
import CoreAudio
import CoreMedia
import XCTest
@testable import SpatialRelay

@MainActor
private final class FakeShortcutBackend: ShortcutRegistering {
    var registered: [UInt32: GlobalShortcut] = [:]
    var events: [String] = []
    var shouldFail = false
    private var nextToken: UInt32 = 1

    func register(_ shortcut: GlobalShortcut) throws -> UInt32 {
        if shouldFail { throw SettingsError.shortcutUnavailable(-9878) }
        let token = nextToken
        nextToken += 1
        registered[token] = shortcut
        events.append("register")
        return token
    }

    func unregister(_ token: UInt32) {
        registered.removeValue(forKey: token)
        events.append("unregister")
    }
}

final class CoreLogicTests: XCTestCase {
    private let exampleSource = SourceApplication(bundleIdentifier: "com.example.Player", name: "Example Player", bundlePath: "/Applications/Example Player.app")

    func testApplicationCatalogKeepsSelectedIdentityAndPrioritizesRunningApps() {
        let duplicate = SourceApplication(bundleIdentifier: "COM.EXAMPLE.PLAYER", name: "Different display name", bundlePath: "/Applications/Another Version.app")
        let running = SourceApplication(bundleIdentifier: "com.example.beta", name: "Beta", bundlePath: nil)
        let installed = SourceApplication(bundleIdentifier: "com.example.alpha", name: "Alpha", bundlePath: nil)
        let companion = SourceApplication(bundleIdentifier: SourceApplication.companionBundleID, name: "Companion", bundlePath: nil)
        let choices = ApplicationCatalog.choices(current: exampleSource, running: [duplicate, running, companion], installed: [installed, duplicate])
        XCTAssertEqual(choices.map(\.source), [running, exampleSource, installed])
        XCTAssertEqual(choices.map(\.isRunning), [true, true, false])
    }

    func testApplicationCatalogSearchesNamesAndBundleIDs() {
        let choices = ApplicationCatalog.choices(current: exampleSource, running: [], installed: [.ableton])
        XCTAssertEqual(ApplicationCatalog.filter(choices, query: "  EXAMPLE  ").map(\.source), [exampleSource])
        XCTAssertEqual(ApplicationCatalog.filter(choices, query: "com.ableton").map(\.source), [.ableton])
        XCTAssertEqual(ApplicationCatalog.filter(choices, query: "   "), choices)
        XCTAssertTrue(ApplicationCatalog.filter(choices, query: "missing app").isEmpty)
    }

    func testApplicationCatalogScansSubfoldersButSkipsEmbeddedHelpers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ApplicationCatalogTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func createApp(_ relativePath: String, identifier: String) throws {
            let contents = root.appendingPathComponent(relativePath).appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": identifier, "CFBundleName": identifier, "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
        }
        try createApp("Main.app", identifier: "com.example.main")
        try createApp("Main.app/Contents/Helpers/Helper.app", identifier: "com.example.helper")
        try createApp("Audio/Nested.app", identifier: "com.example.nested")
        try createApp("Companion.app", identifier: SourceApplication.companionBundleID)
        XCTAssertEqual(Set(ApplicationCatalog.installed(in: [root]).map(\.bundleIdentifier)), ["com.example.main", "com.example.nested"])
    }

    func testSourceSelectionAcceptsOnlySelectedAppAndItsHelpers() {
        for bundle in ["com.example.Player", "COM.EXAMPLE.PLAYER", "com.example.Player.helper"] {
            XCTAssertTrue(SourceProcessMatcher.matches(source: exampleSource, bundleIdentifier: bundle, applicationName: "Helper"))
        }
        for bundle in ["com.ableton.live", "com.example.PlayerSpoof", "com.example.unrelated", SourceApplication.companionBundleID] {
            XCTAssertFalse(SourceProcessMatcher.matches(source: exampleSource, bundleIdentifier: bundle, applicationName: exampleSource.name))
        }
        XCTAssertTrue(SourceProcessMatcher.matches(source: .ableton, bundleIdentifier: "com.ableton.live", applicationName: "Live"))
    }

    func testSourceSelectionRecognizesEmbeddedHelperWithDifferentBundleID() {
        XCTAssertTrue(SourceProcessMatcher.matches(source: exampleSource, bundleIdentifier: "org.example.audiohelper", applicationName: "Audio Helper", executablePath: "/Applications/Example Player.app/Contents/Helpers/Audio.app/Contents/MacOS/Audio"))
        XCTAssertFalse(SourceProcessMatcher.matches(source: exampleSource, bundleIdentifier: "org.example.audiohelper", applicationName: "Audio Helper", executablePath: "/Applications/Example Player.app.backup/Contents/MacOS/Audio"))
        XCTAssertFalse(SourceProcessMatcher.matches(source: exampleSource, bundleIdentifier: "org.example.audiohelper", applicationName: "Audio Helper", executablePath: "/Applications/Example Player.app/Contents/../../Other.app/Contents/MacOS/Audio"))
    }

    func testSourceSelectionUsesExactNameOnlyWhenBundleIDIsMissing() {
        XCTAssertTrue(SourceProcessMatcher.matches(source: exampleSource, bundleIdentifier: "", applicationName: "example player"))
        XCTAssertFalse(SourceProcessMatcher.matches(source: exampleSource, bundleIdentifier: "", applicationName: "Example Player Spoof"))
        XCTAssertFalse(SourceProcessMatcher.matches(source: exampleSource, bundleIdentifier: "com.example.other", applicationName: "Example Player"))
    }

    func testCompanionCannotBeSelectedOrCaptured() {
        for bundle in [SourceApplication.companionBundleID, SourceApplication.companionBundleID + ".helper"] {
            let source = SourceApplication(bundleIdentifier: bundle, name: "Companion", bundlePath: nil)
            XCTAssertFalse(source.isValid)
            XCTAssertFalse(SourceProcessMatcher.matches(source: exampleSource, bundleIdentifier: bundle, applicationName: "Example Player", executablePath: "/Applications/Example Player.app/Contents/MacOS/Companion"))
        }
    }

    func testSettingsPersistSourceAndOptionalShortcutAcrossStoreInstances() throws {
        let suite = "AbletonSpatialTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RelaySettingsStore(defaults: defaults)
        XCTAssertEqual(store.load(), .default)
        XCTAssertEqual(store.load().shortcut?.displayName, "⌥⌘S")

        let custom = RelayConfiguration(source: exampleSource, shortcut: GlobalShortcut(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(controlKey | cmdKey), keyLabel: "J"))
        try store.save(custom)
        XCTAssertEqual(RelaySettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))).load(), custom)

        let disabled = RelayConfiguration(source: exampleSource, shortcut: nil)
        try store.save(disabled)
        XCTAssertEqual(RelaySettingsStore(defaults: defaults).load(), disabled)
    }

    func testInvalidOrCorruptSettingsFallBackWithoutOverwritingValidChoices() throws {
        let suite = "AbletonSpatialTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RelaySettingsStore(defaults: defaults)
        let valid = RelayConfiguration(source: exampleSource, shortcut: nil)
        try store.save(valid)
        let invalid = RelayConfiguration(source: SourceApplication(bundleIdentifier: SourceApplication.companionBundleID, name: "Self", bundlePath: nil), shortcut: nil)
        XCTAssertThrowsError(try store.save(invalid))
        XCTAssertEqual(store.load(), valid)

        defaults.set(try JSONEncoder().encode(invalid), forKey: RelaySettingsStore.key)
        XCTAssertEqual(store.load(), .default)
        defaults.set(Data("corrupt".utf8), forKey: RelaySettingsStore.key)
        XCTAssertEqual(store.load(), .default)
    }

    @MainActor
    func testShortcutRecordingRetainsPhysicalKeyAndRejectsUnmodifiedTyping() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .command], timestamp: 0, windowNumber: 0, context: nil, characters: "ß", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: UInt16(kVK_ANSI_S)))
        XCTAssertEqual(GlobalShortcut(event: event), .default)
        let unmodified = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: 0, context: nil, characters: "S", charactersIgnoringModifiers: "S", isARepeat: false, keyCode: UInt16(kVK_ANSI_S)))
        XCTAssertNil(GlobalShortcut(event: unmodified))
        XCTAssertFalse(GlobalShortcut(keyCode: UInt32(kVK_Escape), modifiers: UInt32(cmdKey), keyLabel: "Escape").isValid)
    }

    @MainActor
    func testShortcutReplacementIsTransactionalAndCanBeCleared() throws {
        let backend = FakeShortcutBackend()
        let controller = ShortcutController(backend: backend)
        try controller.replace(with: .default)
        let previousToken = try XCTUnwrap(backend.registered.keys.first)
        let replacement = GlobalShortcut(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(controlKey | cmdKey), keyLabel: "J")
        backend.shouldFail = true
        XCTAssertThrowsError(try controller.replace(with: replacement))
        XCTAssertEqual(controller.shortcut, .default)
        XCTAssertEqual(backend.registered, [previousToken: .default])
        XCTAssertTrue(controller.isRegistered)

        backend.shouldFail = false
        try controller.replace(with: replacement)
        XCTAssertEqual(Array(backend.events.suffix(2)), ["register", "unregister"])
        XCTAssertEqual(Array(backend.registered.values), [replacement])
        try controller.replace(with: nil)
        XCTAssertNil(controller.shortcut)
        XCTAssertFalse(controller.isRegistered)
        XCTAssertTrue(backend.registered.isEmpty)
    }

    @MainActor
    func testRecordingTemporarilyReleasesShortcutAndResumeRestoresIt() throws {
        let backend = FakeShortcutBackend()
        let controller = ShortcutController(backend: backend)
        try controller.replace(with: .default)
        try controller.replace(with: .default)
        XCTAssertEqual(backend.events, ["register"])
        controller.suspend()
        XCTAssertTrue(controller.isSuspended)
        XCTAssertEqual(controller.shortcut, .default)
        XCTAssertTrue(backend.registered.isEmpty)
        try controller.resume()
        XCTAssertTrue(controller.isRegistered)
        XCTAssertFalse(controller.isSuspended)
        XCTAssertEqual(Array(backend.registered.values), [.default])
        controller.shutdown()
        XCTAssertTrue(backend.registered.isEmpty)
    }

    @MainActor
    func testCarbonRegistrationDetectsOccupiedShortcutAndReleasesIt() throws {
        let shortcut = GlobalShortcut(keyCode: UInt32(kVK_F19), modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey), keyLabel: "F19")
        let owner = ShortcutController(backend: CarbonShortcutBackend {})
        let contender = ShortcutController(backend: CarbonShortcutBackend {})
        defer { owner.shutdown(); contender.shutdown() }
        try owner.replace(with: shortcut)
        XCTAssertThrowsError(try contender.replace(with: shortcut))
        XCTAssertTrue(owner.isRegistered)
        XCTAssertFalse(contender.isRegistered)
        owner.shutdown()
        try contender.replace(with: shortcut)
        XCTAssertTrue(contender.isRegistered)
    }

    @MainActor
    func testFailedShortcutSaveLeavesPreferencesUnchanged() throws {
        let suite = "AbletonSpatialTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RelaySettingsStore(defaults: defaults)
        let viewModel = RelayViewModel(settingsStore: store)
        viewModel.registerShortcut = { _ in throw SettingsError.shortcutUnavailable(-9878) }
        viewModel.saveConfiguration(RelayConfiguration(source: exampleSource, shortcut: nil)) { error in
            XCTAssertNotNil(error)
        }
        XCTAssertEqual(viewModel.configuration, .default)
        XCTAssertEqual(store.load(), .default)
        XCTAssertFalse(viewModel.isBusy)
    }

    @MainActor
    func testChangingOnlySourcePreservesShortcutWithoutReregistering() async throws {
        let suite = "AbletonSpatialTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RelaySettingsStore(defaults: defaults)
        let shortcut = GlobalShortcut(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(controlKey | cmdKey), keyLabel: "J")
        try store.save(RelayConfiguration(source: .ableton, shortcut: shortcut))
        let viewModel = RelayViewModel(settingsStore: store)
        viewModel.registerShortcut = { _ in
            XCTFail("Changing the source must not re-register an unchanged shortcut")
            throw SettingsError.shortcutUnavailable(-9878)
        }
        let candidate = RelayConfiguration(source: exampleSource, shortcut: shortcut)
        let error: Error? = await withCheckedContinuation { continuation in
            viewModel.saveConfiguration(candidate) { continuation.resume(returning: $0) }
        }
        XCTAssertNil(error)
        XCTAssertEqual(viewModel.configuration, candidate)
        XCTAssertEqual(store.load(), candidate)
        XCTAssertFalse(viewModel.isRelaying)
    }

    @MainActor
    func testChangingSourcePersistsAndLeavesRelayBypassed() async throws {
        let suite = "AbletonSpatialTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RelaySettingsStore(defaults: defaults)
        let viewModel = RelayViewModel(settingsStore: store)
        let backend = FakeShortcutBackend()
        let shortcuts = ShortcutController(backend: backend)
        try shortcuts.replace(with: .default)
        viewModel.registerShortcut = { try shortcuts.replace(with: $0) }
        let candidate = RelayConfiguration(source: exampleSource, shortcut: nil)
        let error: Error? = await withCheckedContinuation { continuation in
            viewModel.saveConfiguration(candidate) { continuation.resume(returning: $0) }
        }
        XCTAssertNil(error)
        XCTAssertEqual(viewModel.configuration, candidate)
        XCTAssertEqual(store.load(), candidate)
        XCTAssertFalse(viewModel.isRelaying)
        XCTAssertFalse(viewModel.isBusy)
        XCTAssertTrue(backend.registered.isEmpty)
    }

    func testAirPodsOutputDetectionIsCaseInsensitive() {
        let airPods = OutputDeviceInfo(
            id: 1,
            uid: "airpods",
            name: "TEST AIRPODS PRO",
            sampleRate: 48_000
        )
        let speakers = OutputDeviceInfo(
            id: 2,
            uid: "speakers",
            name: "MacBook Pro Speakers",
            sampleRate: 48_000
        )

        XCTAssertTrue(airPods.isLikelySpatialAudioHeadphones)
        XCTAssertFalse(speakers.isLikelySpatialAudioHeadphones)
    }

    func testOSStatusDescriptionShowsFourCharacterCode() {
        let status = OSStatus(bitPattern: 0x666D743F) // 'fmt?'
        XCTAssertEqual(CoreAudioFailure.describe(status), "'fmt?' / 1718449215")
        XCTAssertEqual(CoreAudioFailure.describe(-50), "-50")
    }

    func testRendererRecoveryRebasesAtLatestValidOutputTime() {
        let timescale: CMTimeScale = 48_000
        let currentTime = CMTime(value: 96_000, timescale: timescale)

        XCTAssertEqual(
            RendererRecoveryTimeline.restartFrame(
                currentTime: currentTime,
                suggestedFlushTime: CMTime(value: 72_000, timescale: timescale),
                timescale: timescale,
                fallbackFrame: 150_000
            ),
            96_000,
            "Flushed renderer timestamps must not force the live timeline backwards"
        )
        XCTAssertEqual(
            RendererRecoveryTimeline.restartFrame(
                currentTime: currentTime,
                suggestedFlushTime: CMTime(value: 120_000, timescale: timescale),
                timescale: timescale,
                fallbackFrame: 150_000
            ),
            120_000,
            "A later automatic-flush timestamp must remain eligible as the restart anchor"
        )
        XCTAssertEqual(
            RendererRecoveryTimeline.restartFrame(
                currentTime: .invalid,
                suggestedFlushTime: nil,
                timescale: timescale,
                fallbackFrame: 150_000
            ),
            150_000
        )
    }

    func testOutputReconfigurationGraceIncludesFiveSecondBoundary() {
        let start: UInt64 = 10_000
        XCTAssertTrue(
            OutputReconfigurationGrace.contains(
                startUptimeNanoseconds: start,
                nowUptimeNanoseconds: start + OutputReconfigurationGrace.durationNanoseconds
            )
        )
        XCTAssertFalse(
            OutputReconfigurationGrace.contains(
                startUptimeNanoseconds: start,
                nowUptimeNanoseconds: start + OutputReconfigurationGrace.durationNanoseconds + 1
            )
        )
    }

    func testCaptureRingPreservesStereoFramesAndConsumesPeak() throws {
        let bridge = SRAudioCaptureBridge()
        let input: [Float] = [0.25, -0.5, 0.75, -0.125, -0.2, 0.4]
        let data = input.withUnsafeBytes { Data($0) }

        bridge.debugEnqueueInterleavedFloat(data)

        XCTAssertEqual(bridge.availableFrameCount, 3)
        XCTAssertEqual(bridge.capturedFrameCount, 3)
        XCTAssertEqual(bridge.peakLevel, 0.75, accuracy: 0.0001)
        XCTAssertEqual(bridge.peakLevel, 0, accuracy: 0.0001)

        let firstChunk = try XCTUnwrap(bridge.dequeueChunk(withMaximumFrameCount: 2))
        XCTAssertEqual(firstChunk.frameCount, 2)
        XCTAssertEqual(floatArray(from: firstChunk.data), Array(input.prefix(4)))

        let secondChunk = try XCTUnwrap(bridge.dequeueChunk(withMaximumFrameCount: 8))
        XCTAssertEqual(secondChunk.frameCount, 1)
        XCTAssertEqual(floatArray(from: secondChunk.data), Array(input.suffix(2)))
        XCTAssertEqual(bridge.availableFrameCount, 0)
    }

    func testCaptureRingBoundsOverflowAndReportsDroppedFrames() {
        let bridge = SRAudioCaptureBridge()
        let capacity = 524_288
        let extraFrames = 17
        let input = [Float](repeating: 0.1, count: (capacity + extraFrames) * 2)

        bridge.debugEnqueueInterleavedFloat(input.withUnsafeBytes { Data($0) })

        XCTAssertEqual(bridge.availableFrameCount, UInt32(capacity))
        XCTAssertEqual(bridge.capturedFrameCount, UInt64(capacity))
        XCTAssertEqual(bridge.droppedFrameCount, UInt64(extraFrames))

        bridge.reset()
        XCTAssertEqual(bridge.availableFrameCount, 0)
        XCTAssertEqual(bridge.capturedFrameCount, 0)
        XCTAssertEqual(bridge.droppedFrameCount, 0)
    }

    func testCaptureRingPreservesOrderAcrossStorageWrap() throws {
        let bridge = SRAudioCaptureBridge()
        let capacity = 524_288
        let initialFrameCount = capacity - 2
        var initial = [Float]()
        initial.reserveCapacity(initialFrameCount * 2)
        for frame in 0..<initialFrameCount {
            initial.append(Float(frame))
            initial.append(-Float(frame))
        }
        bridge.debugEnqueueInterleavedFloat(initial.withUnsafeBytes { Data($0) })

        _ = try XCTUnwrap(
            bridge.dequeueChunk(withMaximumFrameCount: UInt32(initialFrameCount - 2))
        )

        let wrapped: [Float] = [
            1_000_001, -1_000_001,
            1_000_002, -1_000_002,
            1_000_003, -1_000_003,
            1_000_004, -1_000_004,
            1_000_005, -1_000_005,
            1_000_006, -1_000_006
        ]
        bridge.debugEnqueueInterleavedFloat(wrapped.withUnsafeBytes { Data($0) })

        let output = try XCTUnwrap(bridge.dequeueChunk(withMaximumFrameCount: 8))
        let expected = Array(initial.suffix(4)) + wrapped
        XCTAssertEqual(output.frameCount, 8)
        XCTAssertEqual(floatArray(from: output.data), expected)
    }

    func testApplicationBundleContainsStablePrivacyIdentity() {
        XCTAssertEqual(Bundle.main.bundleIdentifier, "com.lucafuda.AbletonSpatial")
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription"))
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundlePackageType") as? String, "APPL")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String, "AppIcon")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool, true)
    }

    private func floatArray(from data: Data) -> [Float] {
        data.withUnsafeBytes { bytes in
            Array(bytes.bindMemory(to: Float.self))
        }
    }
}
