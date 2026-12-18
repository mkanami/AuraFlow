import AuraTerminalWallpaperCore
import AppKit
import Combine
import Foundation
import Testing
@testable import WallpaperControlApp

@Test @MainActor
func terminalLockButtonAppliesOnlyToLockScreenAndStartResetsItsTarget() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("TerminalLockButton-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let selection = WallpaperPreviewSelectionStore(selectionURL: root.appendingPathComponent("selection.json"))
    let controller = StubTerminalWallpaperController()
    let terminal = TerminalWallpaperViewModel(controller: controller, previewSelectionStore: selection,
        resolveExecutable: { _ in nil }, runtimeRecoveryInterval: 0)
    terminal.executable = "/usr/bin/printf"
    terminal.argumentsText = "terminal wallpaper"
    selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf")))
    let video = MockNativeWallpaperController()
    let model = AppViewModel(controller: video, catalogProvider: MockCatalogProvider(wallpapers: []),
        previewSelectionStore: selection)
    model.connectTerminalScaleControls(terminal)
    model.terminalCanStart = { terminal.canStart }
    model.terminalIsActive = { terminal.status.running }
    model.terminalStartAction = { terminal.start() }
    #expect(model.canApplyLockScreenOnly)
    model.applyLockScreenOnly()
    #expect(!model.canApplyLockScreenOnly, "A second click must not start another application")
    while terminal.isBusy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(controller.startCount == 1)
    #expect(controller.currentStatus.config.behavior.lockScreenOnly)
    #expect(video.startCallCount == 0 && video.lastConfiguredVideoURL == nil)
    #expect(!model.canStart && !model.canApplyLockScreenOnly)
    #expect(model.showOnLockScreenEnabled)

    terminal.scaleMode = .fit
    terminal.apply()
    while terminal.isBusy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(controller.currentStatus.config.behavior.lockScreenOnly, "Settings must not expose a Desktop window")
    terminal.restart()
    while terminal.isBusy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(controller.currentStatus.config.behavior.lockScreenOnly)
    terminal.stop()
    while terminal.isBusy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.canApplyLockScreenOnly)
    model.start()
    while terminal.isBusy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!controller.currentStatus.config.behavior.lockScreenOnly)
}

@Test @MainActor
func terminalLockButtonReportsFailureWithoutApplyingVideoOrChangingTheTarget() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("TerminalLockFailure-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let selection = WallpaperPreviewSelectionStore(selectionURL: root.appendingPathComponent("selection.json"))
    let controller = StubTerminalWallpaperController()
    controller.rejectStart = true
    let terminal = TerminalWallpaperViewModel(controller: controller, previewSelectionStore: selection,
        resolveExecutable: { _ in nil }, runtimeRecoveryInterval: 0)
    terminal.executable = "/usr/bin/printf"
    selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf")))
    let video = MockNativeWallpaperController()
    let model = AppViewModel(controller: video, catalogProvider: MockCatalogProvider(wallpapers: []),
        previewSelectionStore: selection)
    model.connectTerminalScaleControls(terminal)
    model.terminalCanStart = { terminal.canStart }
    model.terminalIsActive = { terminal.status.running }
    model.applyLockScreenOnly()
    while terminal.isBusy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.alertMessage == TerminalWallpaperControllerError.videoWallpaperAlreadyRunning.localizedDescription)
    #expect(!terminal.status.running && model.canApplyLockScreenOnly)
    #expect(video.startCallCount == 0)
}

private final class TerminalDiscoveryRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    private var cancellationValue = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    var cancellations: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancellationValue
    }

    func record() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    func recordCancellation() {
        lock.lock()
        cancellationValue += 1
        lock.unlock()
    }
}

private struct StubTerminalCatalogProvider: TerminalWallpaperCatalogProviding {
    let recorder: TerminalDiscoveryRecorder
    let items: [TerminalWallpaperCatalogItem]

    func discover(query: String) -> [TerminalWallpaperCatalogItem] {
        recorder.record()
        return items
    }
}

private struct CancellationAwareTerminalCatalogProvider: TerminalWallpaperCatalogProviding {
    let recorder: TerminalDiscoveryRecorder
    let betaItems: [TerminalWallpaperCatalogItem]

    func discover(query: String) -> [TerminalWallpaperCatalogItem] {
        recorder.record()
        if query == "alpha" {
            while !Task.isCancelled {
                Thread.sleep(forTimeInterval: 0.01)
            }
            recorder.recordCancellation()
            return makeDiscoveredTerminalItems(count: 1, prefix: "alpha")
        }
        return betaItems
    }
}

private final class StubTerminalWallpaperController: TerminalWallpaperControlling, @unchecked Sendable {
    private(set) var currentStatus: TerminalWallpaperStatus
    private(set) var startCount = 0
    var rejectStart = false
    var upgradeDeferred = true
    var sessionLocked = true
    private(set) var deferredUpdateChecks = 0
    private(set) var replacements = 0
    private(set) var lockScreenReconciliations = 0
    var statusProvider: (() -> TerminalWallpaperStatus)?

    init() {
        currentStatus = TerminalWallpaperStatus(
            running: false,
            config: .defaultConfig
        )
    }

    func status() throws -> TerminalWallpaperStatus { statusProvider?() ?? currentStatus }
    func reconcileLockScreenIfRunning() throws { lockScreenReconciliations += 1 }
    func reconcileDeferredRuntimeUpdateIfRunning() throws -> Bool {
        deferredUpdateChecks += 1
        guard upgradeDeferred, !sessionLocked else { return false }
        upgradeDeferred = false
        replacements += 1
        return true
    }
    func ensureCanStart() throws {
        if rejectStart { throw TerminalWallpaperControllerError.videoWallpaperAlreadyRunning }
    }
    func start(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        try ensureCanStart()
        startCount += 1
        currentStatus = TerminalWallpaperStatus(running: true, config: config)
        return currentStatus
    }
    func stop() throws -> TerminalWallpaperStatus {
        currentStatus.running = false
        return currentStatus
    }
    func terminate() throws -> TerminalWallpaperStatus { try stop() }
    func setPlaybackPaused(_ paused: Bool) throws -> TerminalWallpaperStatus {
        currentStatus.paused = paused
        return currentStatus
    }
    func restart(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        currentStatus = TerminalWallpaperStatus(running: true, config: config)
        return currentStatus
    }
    func update(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        currentStatus.config = config
        return currentStatus
    }
    private(set) var lockScreenPrograms: [TerminalLockScreenProgram?] = []
    func startLockScreenProgram(_ program: TerminalLockScreenProgram) throws -> TerminalWallpaperStatus {
        try ensureCanStart()
        lockScreenPrograms.append(program)
        currentStatus.config.lockScreenProgram = program
        currentStatus.config = currentStatus.config.normalized()
        return currentStatus
    }
    func removeLockScreenProgram() throws -> TerminalWallpaperStatus {
        lockScreenPrograms.append(nil)
        currentStatus.config.lockScreenProgram = nil
        return currentStatus
    }
    func resize(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        currentStatus.config = config
        return currentStatus
    }
    func setLaunchAtLogin(
        _ enabled: Bool,
        config: TerminalWallpaperConfig
    ) throws -> TerminalWallpaperStatus {
        currentStatus.config = config
        return currentStatus
    }
}

@Test(arguments: [false, true]) @MainActor
func terminalDeferredUpgradeRetriesWhenTheExistingProcessUnlocksWithoutAGUIReopen(missingWakeNotification: Bool) async throws {
    let controller = StubTerminalWallpaperController()
    _ = try controller.start(config: .defaultConfig)
    let events = NotificationCenter()
    let viewModel = TerminalWallpaperViewModel(controller: controller, resolveExecutable: { _ in nil },
        sessionEventCenter: events, runtimeRecoveryInterval: 0.05)
    events.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
    let deadline = Date().addingTimeInterval(terminalTestWaitLimit)
    while controller.deferredUpdateChecks == 0 {
        try #require(Date() < deadline)
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(controller.replacements == 0)
    controller.sessionLocked = false
    if !missingWakeNotification { events.post(name: NSWorkspace.didWakeNotification, object: nil) }
    while controller.replacements == 0 {
        try #require(Date() < deadline)
        try await Task.sleep(for: .milliseconds(5))
    }
    for _ in 0..<5 { viewModel.refresh(); try await Task.sleep(for: .milliseconds(20)) }
    #expect(controller.replacements == 1)
    #expect(controller.startCount == 1)
}

@Test @MainActor
func terminalDeferredUpgradeDiscardsAnInflightStoppedSnapshotWithoutRearmingTwice() async throws {
    let controller = StubTerminalWallpaperController()
    _ = try controller.start(config: .defaultConfig)
    let running = try controller.status()
    let events = NotificationCenter()
    let viewModel = TerminalWallpaperViewModel(controller: controller, resolveExecutable: { _ in nil },
        sessionEventCenter: events, runtimeRecoveryInterval: 0)
    // An upper bound only: a full parallel run can keep the utility queue
    // busy for seconds, and the passing case finishes in milliseconds.
    let deadline = Date().addingTimeInterval(20)
    while controller.lockScreenReconciliations == 0 {
        try #require(Date() < deadline)
        try await Task.sleep(for: .milliseconds(5))
    }
    let initialReconciliations = controller.lockScreenReconciliations
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let lock = NSLock()
    var nextStatusIsStale = true
    var staleStatusStarted = false
    controller.statusProvider = {
        let stale = lock.withLock {
            let stale = nextStatusIsStale
            nextStatusIsStale = false
            return stale
        }
        if stale {
            lock.withLock { staleStatusStarted = true }
            _ = release.wait(timeout: .now() + 20)
            var snapshot = running
            snapshot.running = false
            return snapshot
        }
        return running
    }
    viewModel.refresh()
    while !lock.withLock({ staleStatusStarted }) {
        try #require(Date() < deadline)
        try await Task.sleep(for: .milliseconds(5))
    }
    controller.sessionLocked = false
    events.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
    while controller.replacements == 0 {
        try #require(Date() < deadline)
        try await Task.sleep(for: .milliseconds(5))
    }
    release.signal()
    while viewModel.statusRefreshInFlight {
        try #require(Date() < deadline)
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(viewModel.status.running, "The old terminate/launch snapshot cannot overwrite a completed upgrade")
    viewModel.refresh()
    while viewModel.statusRefreshInFlight {
        try #require(Date() < deadline)
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(controller.replacements == 1 && controller.lockScreenReconciliations == initialReconciliations)
    #expect(viewModel.status.running)
}

@Test @MainActor
func terminalStartAndRestartDoNotShowUpdatedConfirmation() async throws {
    let controller = StubTerminalWallpaperController()
    let viewModel = TerminalWallpaperViewModel(controller: controller, resolveExecutable: { _ in nil })
    viewModel.start()
    while viewModel.isBusy { try await Task.sleep(nanoseconds: 1_000_000) }
    #expect(controller.startCount == 1)
    #expect(viewModel.status.running)
    #expect(viewModel.statusMessage == nil)
    viewModel.statusMessage = "Earlier confirmation"
    viewModel.restart()
    while viewModel.isBusy { try await Task.sleep(nanoseconds: 1_000_000) }
    #expect(viewModel.status.running)
    #expect(viewModel.statusMessage == nil)
    controller.rejectStart = true
    viewModel.start()
    while viewModel.isBusy { try await Task.sleep(nanoseconds: 1_000_000) }
    #expect(viewModel.errorMessage != nil)
    #expect(viewModel.statusMessage == nil)
}

@Test @MainActor
func terminalStatusPollingPublishesOnlyActualChanges() async throws {
    let controller = StubTerminalWallpaperController()
    let viewModel = TerminalWallpaperViewModel(controller: controller, resolveExecutable: { _ in nil })
    var changes = 0
    let observation = viewModel.objectWillChange.sink { changes += 1 }
    defer { observation.cancel() }
    // A refresh is skipped while earlier status work runs; the start below
    // queues a runtime recovery check. Under load that check can outlast the
    // next refresh, so wait for all of it instead of the read alone.
    func refreshAndSettle() async throws {
        while viewModel.hasPendingStatusWork { try await Task.sleep(nanoseconds: 1_000_000) }
        viewModel.refresh()
        while viewModel.hasPendingStatusWork { try await Task.sleep(nanoseconds: 1_000_000) }
    }
    for _ in 0..<4 { try await refreshAndSettle() }
    #expect(changes == 0)
    _ = try controller.start(config: .defaultConfig)
    try await refreshAndSettle()
    #expect(viewModel.status.running)
    #expect(changes == 1)
    _ = try controller.stop()
    try await refreshAndSettle()
    #expect(!viewModel.status.running)
    #expect(changes == 2)
}

@Test @MainActor
func terminalSettingsEditsStillPersistButMessagesCannotOverwriteSelection() async throws {
    let store = makePreviewSelectionStore()
    store.selectTerminal(.defaultConfig)
    let controller = StubTerminalWallpaperController()
    let viewModel = TerminalWallpaperViewModel(
        controller: controller, previewSelectionStore: store, resolveExecutable: { _ in nil }
    )
    viewModel.fontSize = 20
    viewModel.fontSize = 24
    viewModel.textScale = 1.5
    let deadline = Date().addingTimeInterval(terminalTestWaitLimit)
    while store.terminalConfiguration?.render.fontSize != 24
            || store.terminalConfiguration?.render.textScale != 1.5 {
        #expect(Date() < deadline)
        if Date() >= deadline { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(!controller.currentStatus.running)
    #expect(controller.startCount == 0)

    var newSelection = TerminalWallpaperConfig.defaultConfig
    newSelection.command.executable = "/usr/local/bin/new-preview"
    store.selectTerminal(newSelection)
    viewModel.statusMessage = "Status updated"
    viewModel.errorMessage = "Diagnostic only"
    viewModel.refresh()
    try await Task.sleep(nanoseconds: 200_000_000)
    #expect(store.terminalConfiguration == newSelection.normalized())

    store.selectVideo()
    viewModel.fontSize = 18
    try await Task.sleep(nanoseconds: 200_000_000)
    #expect(store.kind == .video)
    #expect(store.terminalConfiguration == nil)
}

private final class TerminalPresetAvailability: @unchecked Sendable {
    private let lock = NSLock()
    private var installed: Set<String>

    init(installed: Set<String> = []) { self.installed = installed }

    func resolve(_ item: TerminalWallpaperCatalogItem) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return installed.contains(item.id) ? "/usr/bin/true" : nil
    }

    func markInstalled(_ id: String) {
        lock.lock()
        installed.insert(id)
        lock.unlock()
    }
}

private final class StubTerminalWallpaperInstaller: TerminalWallpaperInstalling, @unchecked Sendable {
    private let lock = NSLock()
    private var installedIDs: [String] = []
    private var recordedStages: [String] = []
    let availability: TerminalPresetAvailability
    var shouldFail = false
    var needsHomebrew = false
    var homebrewAvailable: Bool { !needsHomebrew }
    func prepareHomebrew(onStage: @escaping @Sendable (String) -> Void) async throws {
        stage("Preparing Homebrew…", callback: onStage)
        needsHomebrew = false
    }

    init(availability: TerminalPresetAvailability) { self.availability = availability }

    var calls: [String] {
        lock.lock()
        defer { lock.unlock() }
        return installedIDs
    }

    var stages: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedStages
    }

    private func stage(_ value: String, callback: @Sendable (String) -> Void) {
        lock.lock()
        recordedStages.append(value)
        lock.unlock()
        callback(value)
    }

    private func record(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        installedIDs.append(id)
        return shouldFail
    }

    func install(
        preset: TerminalWallpaperPreset,
        onStage: @escaping @Sendable (String) -> Void
    ) async throws {
        let fail = record(preset.id)
        stage("Installing…", callback: onStage)
        if fail { throw TerminalWallpaperInstallError.commandFailed("mock failure") }
        availability.markInstalled(preset.id)
    }
}

private func makeDiscoveredTerminalItems(count: Int, prefix: String = "tool") -> [TerminalWallpaperCatalogItem] {
    (0..<count).map { index in
        TerminalWallpaperCatalogItem(
            id: "discovered:/usr/bin/true-\(prefix)-\(index)",
            title: index == 0 ? prefix : "\(prefix)-\(index)",
            subtitle: "Test terminal executable",
            category: index.isMultiple(of: 2) ? .applications : .utilities,
            systemImage: "terminal",
            executableCandidates: ["/usr/bin/true"]
        )
    }
}

@MainActor
private func makePreviewSelectionStore() -> WallpaperPreviewSelectionStore {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlow-preview-selection-tests-\(UUID().uuidString)", isDirectory: true)
    return WallpaperPreviewSelectionStore(selectionURL: directory.appendingPathComponent("selection.json"))
}

@MainActor
private func makeViewModel(
    provider: StubTerminalCatalogProvider
) -> TerminalWallpaperViewModel {
    TerminalWallpaperViewModel(
        controller: StubTerminalWallpaperController(),
        catalogProvider: provider
    )
}

@MainActor
private func waitForCatalogDiscovery(
    _ viewModel: TerminalWallpaperViewModel,
    recorder: TerminalDiscoveryRecorder
) async throws {
    try await terminalEventually { recorder.count > 0 && !viewModel.catalogIsLoading }
}

@Test @MainActor
func terminalCatalogStartsWithFourFeaturedWallpapersWithoutScanning() {
    let recorder = TerminalDiscoveryRecorder()
    let provider = StubTerminalCatalogProvider(recorder: recorder, items: [])
    let viewModel = makeViewModel(provider: provider)

    viewModel.prepareCatalogIfNeeded()

    #expect(viewModel.catalogItems.map(\.id) == ["asciiquarium", "lavat", "cmatrix", "pipes"])
    #expect(recorder.count == 0)
}

@Test @MainActor
func terminalCatalogFuzzyPresetMatchDoesNotScanWhileTyping() {
    let recorder = TerminalDiscoveryRecorder()
    let viewModel = makeViewModel(provider: StubTerminalCatalogProvider(recorder: recorder, items: []))

    viewModel.setCatalogSearch("lavac")

    #expect(viewModel.catalogItems.map(\.id) == ["lavat"])
    #expect(viewModel.catalogIsLoading)
    #expect(recorder.count == 0)
}

@Test func systemTerminalCatalogCachesExactQueriesUntilRefresh() {
    let recorder = TerminalDiscoveryRecorder()
    let items = makeDiscoveredTerminalItems(count: 1, prefix: "alpha")
        + makeDiscoveredTerminalItems(count: 1, prefix: "beta")
    let provider = SystemTerminalWallpaperCatalogProvider { query in
        recorder.record()
        return items.filter { $0.title.localizedCaseInsensitiveCompare(query) == .orderedSame }
    }

    #expect(provider.discover(query: "alpha").count == 1)
    #expect(provider.discover(query: "alpha").count == 1)
    #expect(recorder.count == 1)

    provider.refresh()
    _ = provider.discover(query: "alpha")
    #expect(recorder.count == 2)
}

@Test @MainActor
func terminalCatalogSearchShowsLoadingInsteadOfFalseNoMatchesDuringDebounce() {
    let recorder = TerminalDiscoveryRecorder()
    let provider = StubTerminalCatalogProvider(recorder: recorder, items: makeDiscoveredTerminalItems(count: 1))
    let viewModel = makeViewModel(provider: provider)

    viewModel.setCatalogSearch("lavat")

    #expect(viewModel.catalogIsLoading)
    #expect(recorder.count == 0)
}

@Test @MainActor
func terminalFeaturedPresetsKeepOriginalOrderAndUseOnlyReviewedFormulae() {
    let availability = TerminalPresetAvailability(installed: ["lavat", "pipes"])
    let viewModel = TerminalWallpaperViewModel(
        controller: StubTerminalWallpaperController(),
        resolveExecutable: { availability.resolve($0) },
        packageProvider: StubAvailableAnimationPackages(),
        previewReady: { _, _ in }
    )

    #expect(viewModel.featuredPresets.map(\.id) == ["asciiquarium", "lavat", "cmatrix", "pipes"])
    #expect(TerminalWallpaperPreset.featured.map(\.formula) == ["asciiquarium", "lavat", "cmatrix", "pipes-sh"])
    #expect(TerminalWallpaperPreset.preset(id: "discovered:/bin/sh") == nil)
}

@Test @MainActor
func terminalPresetInstallationThenPreviewAndSwitchDoesNotStartRuntime() async throws {
    let availability = TerminalPresetAvailability(installed: ["lavat"])
    let installer = StubTerminalWallpaperInstaller(availability: availability)
    let controller = StubTerminalWallpaperController()
    let previewStore = makePreviewSelectionStore()
    let viewModel = TerminalWallpaperViewModel(
        controller: controller,
        installer: installer,
        previewSelectionStore: previewStore,
        resolveExecutable: { availability.resolve($0) },
        packageProvider: StubAvailableAnimationPackages(),
        previewReady: { _, _ in }
    )

    viewModel.use(TerminalWallpaperPreset.preset(id: "asciiquarium")!.item)
    try await waitForTerminalAction(viewModel)
    #expect(installer.calls == ["asciiquarium"])
    #expect(controller.startCount == 0)
    #expect(previewStore.kind == .terminal)
    #expect(previewStore.terminalConfiguration?.command.catalogItemID == "asciiquarium")
    #expect(viewModel.isPreviewSelected(TerminalWallpaperPreset.preset(id: "asciiquarium")!.item))
    #expect(viewModel.statusMessage == nil)

    viewModel.use(TerminalWallpaperPreset.preset(id: "lavat")!.item)
    try await waitForTerminalAction(viewModel)
    #expect(installer.calls == ["asciiquarium"])
    #expect(controller.startCount == 0)
    #expect(previewStore.terminalConfiguration?.command.catalogItemID == "lavat")
    #expect(viewModel.statusMessage == nil)
}

@Test @MainActor
func terminalPresetInstallationFailureDoesNotLaunch() async throws {
    let availability = TerminalPresetAvailability()
    let installer = StubTerminalWallpaperInstaller(availability: availability)
    installer.shouldFail = true
    let controller = StubTerminalWallpaperController()
    let viewModel = TerminalWallpaperViewModel(
        controller: controller,
        installer: installer,
        resolveExecutable: { availability.resolve($0) },
        packageProvider: StubAvailableAnimationPackages(),
        previewReady: { _, _ in }
    )

    viewModel.use(TerminalWallpaperPreset.preset(id: "lavat")!.item)
    try await waitForTerminalAction(viewModel)
    #expect(controller.startCount == 0)
    #expect(viewModel.errorMessage?.contains("mock failure") == true)
    viewModel.refresh()
    try await Task.sleep(nanoseconds: 50_000_000)
    #expect(viewModel.errorMessage?.contains("mock failure") == true)
}

@Test @MainActor
func terminalPresetCanBootstrapMissingHomebrewThroughInstaller() async throws {
    let availability = TerminalPresetAvailability()
    let installer = StubTerminalWallpaperInstaller(availability: availability)
    installer.needsHomebrew = true
    let controller = StubTerminalWallpaperController()
    let previewStore = makePreviewSelectionStore()
    let viewModel = TerminalWallpaperViewModel(
        controller: controller,
        installer: installer,
        previewSelectionStore: previewStore,
        resolveExecutable: { availability.resolve($0) },
        packageProvider: StubAvailableAnimationPackages(),
        previewReady: { _, _ in }
    )

    viewModel.use(TerminalWallpaperPreset.preset(id: "pipes")!.item)
    try await waitForTerminalAction(viewModel)
    #expect(viewModel.needsHomebrew)
    #expect(installer.calls.isEmpty)
    #expect(previewStore.kind == .video)
    viewModel.prepareHomebrew()
    try await waitForTerminalAction(viewModel)
    viewModel.use(TerminalWallpaperPreset.preset(id: "pipes")!.item)
    try await waitForTerminalAction(viewModel)

    #expect(installer.stages == ["Preparing Homebrew…", "Installing…"])
    #expect(controller.startCount == 0)
    #expect(previewStore.terminalConfiguration?.command.catalogItemID == "pipes")
}

@Test @MainActor
func terminalPreviewSelectionDoesNotRunWallpaperConflictPreflight() async throws {
    let availability = TerminalPresetAvailability()
    let installer = StubTerminalWallpaperInstaller(availability: availability)
    let controller = StubTerminalWallpaperController()
    controller.rejectStart = true
    let previewStore = makePreviewSelectionStore()
    let viewModel = TerminalWallpaperViewModel(
        controller: controller,
        installer: installer,
        previewSelectionStore: previewStore,
        resolveExecutable: { availability.resolve($0) },
        packageProvider: StubAvailableAnimationPackages(),
        previewReady: { _, _ in }
    )

    viewModel.use(TerminalWallpaperPreset.preset(id: "lavat")!.item)
    try await waitForTerminalAction(viewModel)
    #expect(installer.calls == ["lavat"])
    #expect(controller.startCount == 0)
    #expect(viewModel.errorMessage == nil)
    #expect(previewStore.terminalConfiguration?.command.catalogItemID == "lavat")
}

@Test @MainActor
func terminalDiscoveredSearchDoesNotRunOrInstallAndRejectsUnregisteredItem() async throws {
    let recorder = TerminalDiscoveryRecorder()
    let controller = StubTerminalWallpaperController()
    let availability = TerminalPresetAvailability()
    let installer = StubTerminalWallpaperInstaller(availability: availability)
    let item = makeDiscoveredTerminalItems(count: 1, prefix: "mytool")[0]
    let previewStore = makePreviewSelectionStore()
    let viewModel = TerminalWallpaperViewModel(
        controller: controller,
        catalogProvider: StubTerminalCatalogProvider(recorder: recorder, items: [item]),
        installer: installer,
        previewSelectionStore: previewStore
    )

    viewModel.setCatalogSearch("mytool")
    try await waitForCatalogDiscovery(viewModel, recorder: recorder)
    #expect(viewModel.catalogItems.map(\.id) == ["local:true"])
    #expect(recorder.count == 1)
    #expect(installer.calls.isEmpty && controller.startCount == 0 && previewStore.kind == .video)
    viewModel.use(item)
    try await waitForTerminalAction(viewModel)

    #expect(installer.calls.isEmpty)
    #expect(controller.startCount == 0)
    #expect(previewStore.kind == .video)
    #expect(viewModel.errorMessage != nil)
}

@Test func terminalInstallerRejectsAnythingOutsideReviewedPresets() async {
    let invalid = [
        TerminalWallpaperPreset(id: "sh", description: "no", formula: "unsafe-formula"),
        TerminalWallpaperPreset(id: "lavat", description: "Flowing lava lamp", formula: "unsafe-formula"),
    ]
    for preset in invalid {
        do {
            try await SystemTerminalWallpaperInstaller().install(preset: preset) { _ in }
            Issue.record("An unapproved formula was accepted")
        } catch {
            #expect(error is TerminalWallpaperInstallError)
        }
    }
}

@Test @MainActor
func terminalWallpaperPreviewSummaryDoesNotUseDraftOrRuntimeSelection() throws {
    let store = makePreviewSelectionStore()
    let controller = StubTerminalWallpaperController()
    var active = TerminalWallpaperConfig.defaultConfig
    active.command = TerminalCommandConfiguration(catalogItemID: "cmatrix", executable: "/usr/bin/true")
    _ = try controller.start(config: active)
    let viewModel = TerminalWallpaperViewModel(controller: controller, previewSelectionStore: store)

    #expect(viewModel.previewTitle == nil)
    #expect(viewModel.activeWallpaperTitle == "CMatrix")
    viewModel.setExecutable("/usr/local/bin/draft-command")
    #expect(viewModel.previewTitle == nil)

    var preview = active
    preview.command.catalogItemID = "lavat"
    store.selectTerminal(preview)
    #expect(viewModel.previewTitle == "lavat")
    #expect(viewModel.activeWallpaperTitle == "CMatrix")
    #expect(viewModel.isActive(TerminalWallpaperPreset.preset(id: "cmatrix")!.item))
    #expect(!viewModel.isPreviewSelected(TerminalWallpaperPreset.preset(id: "cmatrix")!.item))
    #expect(viewModel.isPreviewSelected(TerminalWallpaperPreset.preset(id: "lavat")!.item))

    store.selectVideo()
    #expect(viewModel.previewTitle == nil)
    #expect(viewModel.activeWallpaperTitle == "CMatrix")
    store.selectWeb("web-project")
    #expect(viewModel.previewTitle == nil)
    #expect(controller.startCount == 1)
}

@Test @MainActor
func terminalWallpaperPreviewSummarySupportsCustomCommandsWithoutApplying() {
    let store = makePreviewSelectionStore()
    let controller = StubTerminalWallpaperController()
    let viewModel = TerminalWallpaperViewModel(controller: controller, previewSelectionStore: store)
    var configuration = TerminalWallpaperConfig.defaultConfig
    configuration.command = TerminalCommandConfiguration(executable: "/usr/local/bin/my-animation")
    store.selectTerminal(configuration)

    #expect(viewModel.previewTitle == "my-animation")
    #expect(viewModel.activeWallpaperTitle == nil)
    #expect(controller.startCount == 0)
}

@Test @MainActor
func terminalCustomPreviewUsesSelectionStateInsteadOfRepeatedInstructions() async throws {
    let store = makePreviewSelectionStore()
    let controller = StubTerminalWallpaperController()
    let viewModel = TerminalWallpaperViewModel(controller: controller, previewSelectionStore: store)
    viewModel.statusMessage = "Previous runtime action"

    #expect(viewModel.selectCustomExecutable(URL(fileURLWithPath: "/usr/local/bin/my-animation")))
    try await waitForTerminalAction(viewModel)
    #expect(viewModel.previewTitle == "my-animation")
    #expect(viewModel.statusMessage == nil)
    #expect(viewModel.errorMessage == nil)

    viewModel.statusMessage = "Previous runtime action"
    viewModel.showCurrentCommandInPreview()
    try await waitForTerminalAction(viewModel)
    #expect(viewModel.previewTitle == "my-animation")
    #expect(viewModel.statusMessage == nil)
    #expect(controller.startCount == 0)
}

private struct StubAvailableAnimationPackages: TerminalAnimationPackageProviding {
    func metadata(for preset: TerminalWallpaperPreset) async throws -> TerminalAnimationPackageMetadata {
        TerminalAnimationPackageMetadata(name: preset.formula, version: preset.compatibilityProfile!.verifiedVersions[0], disabled: false, executables: [preset.compatibilityProfile!.executable])
    }
}

@MainActor
private func waitForTerminalAction(_ viewModel: TerminalWallpaperViewModel) async throws {
    try await terminalEventually { !viewModel.isBusy }
    #expect(!viewModel.isBusy)
}

@Test @MainActor
func terminalApplyButtonAppearsOnlyWhileSettingsDifferFromTheAppliedOnes() async throws {
    let controller = StubTerminalWallpaperController()
    let terminal = TerminalWallpaperViewModel(controller: controller, resolveExecutable: { _ in nil },
                                              runtimeRecoveryInterval: 0)
    #expect(!terminal.hasUnappliedSettings, "Freshly loaded settings match the applied ones")

    // Scale applies at once and never asks for Apply.
    terminal.scaleMode = terminal.scaleMode == .fill ? .fit : .fill
    #expect(!terminal.hasUnappliedSettings)

    terminal.maxFPS += 5
    terminal.allDisplays.toggle()
    #expect(terminal.hasUnappliedSettings)
    terminal.discardUnappliedSettings()
    #expect(!terminal.hasUnappliedSettings)
    #expect(controller.currentStatus.config.render.maxFPS == terminal.maxFPS)

    terminal.fontSize += 2
    terminal.backgroundHex = "#102030"
    #expect(terminal.hasUnappliedSettings)
    terminal.apply()
    while terminal.isBusy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!terminal.hasUnappliedSettings)
    #expect(controller.currentStatus.config.render.fontSize == terminal.fontSize)
    #expect(controller.startCount == 0, "Apply changes the settings, not whether the wallpaper runs")
}

@MainActor
private func crossKindFixture(_ name: String) throws -> (AppViewModel, MockNativeWallpaperController, TerminalWallpaperViewModel,
                                                          StubTerminalWallpaperController, WallpaperPreviewSelectionStore, URL, () -> Void) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("CrossKind-\(name)-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let selection = WallpaperPreviewSelectionStore(selectionURL: root.appendingPathComponent("selection.json"))
    let controller = StubTerminalWallpaperController()
    let terminal = TerminalWallpaperViewModel(controller: controller, previewSelectionStore: selection,
        resolveExecutable: { _ in nil }, runtimeRecoveryInterval: 0)
    terminal.executable = "/usr/bin/printf"
    terminal.argumentsText = "terminal wallpaper"
    let video = MockNativeWallpaperController()
    let defaults = UserDefaults(suiteName: "CrossKind-\(name)")!
    defaults.removePersistentDomain(forName: "CrossKind-\(name)")
    let optimization = VideoOptimizationStore(defaults: defaults)
    optimization.save(VideoOptimizationSettings(enabled: false, allowAV1PassthroughOnHardwareDecode: true,
                                                transcodeH264ToHEVC: true, forceSoftwareAV1Encode: false, profile: .quality))
    let model = AppViewModel(controller: video, optimizationStore: optimization,
        catalogProvider: MockCatalogProvider(wallpapers: []), previewSelectionStore: selection)
    model.connectTerminalScaleControls(terminal)
    model.terminalCanStart = { terminal.canStart }
    model.terminalIsActive = { terminal.status.running }
    model.terminalStartAction = { terminal.start() }
    model.terminalRemoveAction = { terminal.stop() }
    let videoURL = root.appendingPathComponent("cross-kind.mp4")
    FileManager.default.createFile(atPath: videoURL.path, contents: Data(), attributes: nil)
    return (model, video, terminal, controller, selection, videoURL, {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: "CrossKind-\(name)")
    })
}

@MainActor
private func settleCrossKind(_ model: AppViewModel, _ terminal: TerminalWallpaperViewModel,
                             until condition: () -> Bool) async throws {
    try await terminalEventually(pollNanoseconds: 20_000_000) {
        condition() && !model.isReplacingWallpaper && !terminal.isBusy && !model.isLifecycleBusy
            && !model.lifecycleViewModel.hasActiveOrPendingLifecycleOperation
    }
}

@Test @MainActor
func applyReplacesAPlayingVideoWithATerminalAnimationWithoutRemoveFirst() async throws {
    let (model, video, terminal, controller, selection, videoURL, cleanup) = try crossKindFixture("video-to-terminal")
    defer { cleanup() }

    model.selectLocalVideoForPreview(videoURL)
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { model.isRunning }
    #expect(model.isRunning && video.startCallCount == 1)

    selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf", arguments: ["terminal wallpaper"])))
    #expect(model.isPreviewingReplacement)
    #expect(model.mainPrimaryAction == .apply && model.canPerformMainPrimaryAction)
    #expect(model.nowPlaying.detail.contains("Previewing “"))

    model.performMainPrimaryAction()
    #expect(model.isReplacingWallpaper && !model.canPerformMainPrimaryAction, "A second click must not start twice")
    try await settleCrossKind(model, terminal) { controller.startCount == 1 }

    #expect(video.clearCallCount == 1, "The video wallpaper is removed before the terminal one starts")
    #expect(controller.startCount == 1 && terminal.status.running)
    #expect(!controller.currentStatus.config.behavior.lockScreenOnly)
    #expect(!model.isRunning && !model.isPreviewingReplacement)
    #expect(model.mainPrimaryAction == .pause)
}

@Test @MainActor
func applyReplacesAPlayingTerminalAnimationWithAVideoAndKeepsLockScreenOnly() async throws {
    let (model, video, terminal, controller, selection, videoURL, cleanup) = try crossKindFixture("terminal-to-video")
    defer { cleanup() }

    selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf", arguments: ["terminal wallpaper"])))
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { terminal.status.running }
    #expect(terminal.status.running && controller.startCount == 1)
    #expect(model.mainPrimaryAction == .pause)

    model.selectLocalVideoForPreview(videoURL)
    #expect(model.mainPrimaryAction == .apply && model.canPerformMainPrimaryAction)
    // The destination button applies it to the Lock Screen only in one step.
    #expect(model.mainSecondaryDestination == .lockScreenOnly && model.canPerformMainSecondaryAction)
    model.performMainSecondaryAction()
    try await settleCrossKind(model, terminal) { model.isLockScreenOnlyActive }

    // The terminal animation keeps the Desktop; the video takes the Lock Screen.
    #expect(terminal.status.running && controller.startCount == 1)
    #expect(video.lockCallCount == 1 && video.startCallCount == 0 && video.clearCallCount == 0)
    #expect(model.desktopWallpaperKind == .terminal && model.lockScreenOnlyKind == .video)
    #expect(model.nowPlaying.detail.hasPrefix("Terminal · Desktop · Lock Screen: “cross-kind”"))
    #expect(!model.isPreviewingReplacement && model.mainPrimaryAction == .pause)

    // One Pause covers both runtimes.
    #expect(model.canTogglePlayback)
    model.togglePlayback()
    try await settleCrossKind(model, terminal) { terminal.status.paused && model.isPlaybackPaused }
    #expect(terminal.status.paused && video.stopCallCount == 1)
    #expect(model.mainPrimaryAction == .resume && model.nowPlaying.detail.hasSuffix("Paused"))
    model.togglePlayback()
    try await settleCrossKind(model, terminal) { !terminal.status.paused && !model.isPlaybackPaused }
    #expect(video.resumeCallCount == 1)

    // Desktop + Lock Screen puts one wallpaper on both again.
    #expect(model.mainSecondaryDestination == .desktopAndLockScreen && model.canPerformMainSecondaryAction)
    model.performMainSecondaryAction()
    try await settleCrossKind(model, terminal) { video.startCallCount == 1 }
    #expect(!terminal.status.running && video.clearCallCount == 1)
    #expect(model.lockScreenOnlyKind == nil && model.desktopWallpaperKind == .video)
}

@Test @MainActor
func aTerminalAnimationGoesToTheLockScreenBesideADesktopVideo() async throws {
    let (model, video, terminal, controller, selection, videoURL, cleanup) = try crossKindFixture("video-desktop-terminal-lock")
    defer { cleanup() }

    model.selectLocalVideoForPreview(videoURL)
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { model.isRunning }

    selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf", arguments: ["terminal wallpaper"])))
    #expect(model.mainSecondaryDestination == .lockScreenOnly && model.placesPreviewBesideDesktop)
    #expect(model.canPerformMainSecondaryAction)
    model.performMainSecondaryAction()
    try await settleCrossKind(model, terminal) { terminal.status.running }

    // The Desktop video leaves the Lock Screen and keeps playing.
    #expect(video.releaseLockScreenCallCount == 1 && video.clearCallCount == 0)
    #expect(model.isRunning && controller.startCount == 1)
    #expect(controller.currentStatus.config.behavior.lockScreenOnly)
    #expect(model.desktopWallpaperKind == .video && model.lockScreenOnlyKind == .terminal)
    #expect(model.nowPlaying.detail.hasPrefix("Desktop · Lock Screen: “"))

    // Remove removes both.
    model.clearWallpaper()
    try await settleCrossKind(model, terminal) { !terminal.status.running && !model.isRunning }
    #expect(!terminal.status.running && video.clearCallCount == 1)
}

/// A video placed on the Desktop beside a Terminal animation that plays on
/// the Lock Screen alone, or replacing the Desktop video there: the
/// animation keeps playing the whole time, so a lock at any moment of the
/// change shows it instead of a black screen.
@Test(arguments: [false, true]) @MainActor
func aDesktopVideoBesideALockScreenAnimationNeverStopsTheAnimation(replacingAVideo: Bool) async throws {
    let (model, video, terminal, controller, selection, videoURL, cleanup) =
        try crossKindFixture("desktop-beside-lock-terminal-\(replacingAVideo)")
    defer { cleanup() }
    video.statusShowOnLockScreen = true
    model.showOnLockScreenEnabled = true
    selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf", arguments: ["lock animation"])))
    model.place(.lockScreen)
    try await settleCrossKind(model, terminal) { terminal.status.running }
    #expect(model.currentArrangement.desktop == nil && model.lockScreenOnlyKind == .terminal)

    let secondURL = videoURL.deletingLastPathComponent().appendingPathComponent("second.mp4")
    FileManager.default.createFile(atPath: secondURL.path, contents: Data(), attributes: nil)
    if replacingAVideo {
        model.selectLocalVideoForPreview(videoURL)
        model.place(.desktop)
        try await settleCrossKind(model, terminal) { model.currentArrangement.desktop == .video(videoURL) }
    }
    let target = replacingAVideo ? secondURL : videoURL
    let terminalStarts = controller.startCount
    let videoStarts = video.startCallCount
    let releases = video.releaseLockScreenCallCount
    let keeps = video.keepLockScreenWithTerminalCallCount
    var terminalEverStopped = false
    model.selectLocalVideoForPreview(target)
    #expect(model.placementState(.desktop).enabled)
    model.place(.desktop)
    try await terminalEventually(pollNanoseconds: 5_000_000) {
        if !terminal.status.running { terminalEverStopped = true }
        return model.currentArrangement.desktop == .video(target) && !model.isReplacingWallpaper
            && !terminal.isBusy && !model.isLifecycleBusy
            && !model.lifecycleViewModel.hasActiveOrPendingLifecycleOperation
    }
    #expect(model.alertMessage == nil)
    #expect(!terminalEverStopped, "The Lock Screen animation is never stopped")
    #expect(controller.startCount == terminalStarts, "nor started again")
    #expect(video.clearCallCount == 0)
    #expect(video.startCallCount == videoStarts + 1)
    // The animation keeps the Lock Screen before the video starts, and the
    // video's shared route gives the Lock Screen back right after.
    #expect(video.keepLockScreenWithTerminalCallCount == keeps + 1)
    #expect(video.releaseLockScreenCallCount == releases + 1)
    #expect(model.lockScreenOnlyKind == .terminal && terminal.status.running)
    #expect(controller.currentStatus.config.behavior.lockScreenOnly)
}

/// × on the Desktop beside a Terminal animation on the Lock Screen gives the
/// Desktop back and keeps the animation there. A failed video removal shows
/// its own cause at once, instead of a timeout after 45 seconds.
@Test(arguments: [false, true]) @MainActor
func removingADesktopVideoKeepsTheTerminalOnTheLockScreen(videoRemovalFails: Bool) async throws {
    let (model, video, terminal, controller, selection, videoURL, cleanup) =
        try crossKindFixture("clear-desktop-video-\(videoRemovalFails)")
    defer { cleanup() }
    video.statusShowOnLockScreen = true
    model.showOnLockScreenEnabled = true
    model.selectLocalVideoForPreview(videoURL)
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { model.isRunning }
    selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf", arguments: ["lock animation"])))
    model.place(.lockScreen)
    try await settleCrossKind(model, terminal) { terminal.status.running }
    #expect(model.desktopWallpaperKind == .video && model.lockScreenOnlyKind == .terminal)
    #expect(model.canClear(.desktop))

    if videoRemovalFails {
        video.clearError = LockScreenSaverInstallerError.userSelectionUnavailable
    }
    let terminalStarts = controller.startCount
    var terminalEverStopped = false
    let started = Date()
    model.clear(.desktop)
    try await terminalEventually(pollNanoseconds: 5_000_000) {
        if !terminal.status.running { terminalEverStopped = true }
        return !model.isReplacingWallpaper && !terminal.isBusy && !model.isLifecycleBusy
            && !model.lifecycleViewModel.hasActiveOrPendingLifecycleOperation
    }
    // The Lock Screen animation keeps playing the whole time: it is neither
    // stopped nor started again while the Desktop video leaves.
    #expect(!terminalEverStopped)
    #expect(controller.startCount == terminalStarts)
    #expect(Date().timeIntervalSince(started) < 20, "The result comes without waiting for the 45 s limit")

    if videoRemovalFails {
        let alert = try #require(model.alertMessage)
        #expect(alert.contains("screen saver selection"), "The alert names the actual cause: \(alert)")
        #expect(!alert.contains("stopped waiting"))
    } else {
        #expect(model.alertMessage == nil)
        #expect(model.currentArrangement.desktop == nil)
        #expect(model.lockScreenOnlyKind == .terminal && terminal.status.running)
        #expect(controller.currentStatus.config.behavior.lockScreenOnly)
    }
}

@Test @MainActor
func aPausedTerminalAnimationCanBeResumedOrKeptWhileAVideoIsInThePreview() async throws {
    let (model, video, terminal, controller, selection, videoURL, cleanup) = try crossKindFixture("keep-terminal")
    defer { cleanup() }
    let running = TerminalWallpaperConfig(command: .init(executable: "/usr/bin/printf", arguments: ["terminal wallpaper"]))

    selection.selectTerminal(running)
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { terminal.status.running }
    model.togglePlayback()
    try await settleCrossKind(model, terminal) { terminal.status.paused }
    #expect(model.mainPrimaryAction == .resume)
    // Without a preview of another wallpaper there are no extra controls.
    #expect(model.currentPlaybackAction == nil && !model.canKeepCurrentWallpaper)

    model.selectLocalVideoForPreview(videoURL)
    #expect(model.mainPrimaryAction == .apply)
    #expect(model.currentPlaybackAction == .resume && model.canToggleCurrentPlayback)
    #expect(model.canKeepCurrentWallpaper)

    // Resuming the playing animation leaves the preview and Apply alone.
    model.toggleCurrentPlayback()
    try await settleCrossKind(model, terminal) { !terminal.status.paused }
    #expect(terminal.status.running && !terminal.status.paused)
    #expect(model.currentPlaybackAction == .pause && model.mainPrimaryAction == .apply)
    #expect(selection.kind == .video)

    // Keep Current puts the animation back in the preview; nothing restarts.
    model.keepCurrentWallpaper()
    #expect(selection.kind == .terminal && selection.terminalConfiguration?.command == running.command)
    #expect(!model.isPreviewingReplacement && model.currentPlaybackAction == nil)
    #expect(model.mainPrimaryAction == .pause)
    #expect(controller.startCount == 1 && terminal.status.running)
    #expect(video.startCallCount == 0 && video.clearCallCount == 0 && video.lockCallCount == 0)
}

@Test @MainActor
func aPlayingVideoCanBePausedOrKeptWhileATerminalAnimationIsInThePreview() async throws {
    let (model, video, terminal, controller, selection, videoURL, cleanup) = try crossKindFixture("keep-video")
    defer { cleanup() }

    model.selectLocalVideoForPreview(videoURL)
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { model.isRunning }

    selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf", arguments: ["terminal wallpaper"])))
    #expect(model.mainPrimaryAction == .apply)
    #expect(model.currentPlaybackAction == .pause && model.canToggleCurrentPlayback)

    model.toggleCurrentPlayback()
    try await settleCrossKind(model, terminal) { model.isPlaybackPaused }
    #expect(video.stopCallCount == 1 && model.isPlaybackPaused)
    #expect(model.currentPlaybackAction == .resume && model.mainPrimaryAction == .apply)
    #expect(selection.kind == .terminal)

    model.toggleCurrentPlayback()
    try await settleCrossKind(model, terminal) { !model.isPlaybackPaused }
    #expect(video.resumeCallCount == 1 && model.isRunning)

    model.keepCurrentWallpaper()
    #expect(selection.kind == .video && model.pendingPreviewVideoURL == nil)
    #expect(!model.isPreviewingReplacement && model.mainPrimaryAction == .pause)
    #expect(model.nowPlaying.phase == .playing && !model.nowPlaying.detail.contains("Previewing"))
    #expect(video.startCallCount == 1 && video.clearCallCount == 0 && controller.startCount == 0)
}

@Test @MainActor
func applyingATerminalWhileAVideoPlaysOnlyOnTheLockScreenSetsItOnTheDesktop() async throws {
    let (model, video, terminal, controller, selection, videoURL, cleanup) = try crossKindFixture("lock-video-to-terminal")
    defer { cleanup() }
    model.selectLocalVideoForPreview(videoURL)
    model.applyLockScreenOnly()
    try await settleCrossKind(model, terminal) { model.isLockScreenOnlyActive }

    selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf", arguments: ["terminal wallpaper"])))
    #expect(model.mainPrimaryAction == .apply && model.canPerformMainPrimaryAction)
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { terminal.status.running }
    #expect(controller.startCount == 1)
    #expect(!controller.currentStatus.config.behavior.lockScreenOnly, "Apply puts the animation on the Desktop")
    #expect(video.clearCallCount == 1)
}

@Test @MainActor
func theMainWindowReportsTerminalStartsRemovalsAndFailures() async throws {
    let (model, _, terminal, controller, selection, _, cleanup) = try crossKindFixture("terminal-banners")
    defer { cleanup() }
    selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf", arguments: ["terminal wallpaper"])))

    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { terminal.status.running && model.successBannerMessage != nil }
    #expect(model.successBannerMessage == "Terminal Wallpaper started.")

    model.clearWallpaper()
    try await settleCrossKind(model, terminal) { !terminal.status.running }
    #expect(model.successBannerMessage == "Terminal Wallpaper stopped.")

    // A failed start is not silent in the main window.
    controller.rejectStart = true
    model.alertMessage = nil
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { model.alertMessage != nil }
    #expect(model.alertMessage == TerminalWallpaperControllerError.videoWallpaperAlreadyRunning.localizedDescription)
}

@Test @MainActor
func aPlayingTerminalMovesToTheLockScreenOnlyAndBackOnTheDesktop() async throws {
    let (model, _, terminal, controller, selection, _, cleanup) = try crossKindFixture("terminal-lock-and-back")
    defer { cleanup() }
    let pipes = TerminalCommandConfiguration(executable: "/usr/bin/printf", arguments: ["terminal wallpaper"])
    selection.selectTerminal(.init(command: pipes))
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { terminal.status.running }
    #expect(model.desktopWallpaperKind == .terminal && !model.showsReturnToDesktop)

    // Playing on both places and in the preview: Lock Screen Only moves it.
    #expect(model.mainSecondaryDestination == .lockScreenOnly && model.canPerformMainSecondaryAction)
    model.performMainSecondaryAction()
    try await settleCrossKind(model, terminal) { controller.currentStatus.config.behavior.lockScreenOnly }
    #expect(controller.currentStatus.running && controller.startCount == 2)
    #expect(model.desktopWallpaperKind == nil && model.lockScreenOnlyKind == .terminal)
    #expect(model.successBannerMessage == "Terminal Wallpaper plays only on the Lock Screen; your Desktop wallpaper is back.")
    #expect(!model.canPerformMainSecondaryAction, "It already plays only there")
    #expect(model.showsReturnToDesktop && model.canReturnLockScreenWallpaperToDesktop)

    // Another animation in the preview: the button still brings back the
    // one on the Lock Screen, not the preview.
    terminal.executable = "/bin/echo"
    terminal.argumentsText = "other"
    selection.selectTerminal(.init(command: .init(executable: "/bin/echo", arguments: ["other"])))
    model.returnLockScreenWallpaperToDesktop()
    try await settleCrossKind(model, terminal) { !controller.currentStatus.config.behavior.lockScreenOnly }
    #expect(controller.currentStatus.running && controller.currentStatus.config.command.executable == "/usr/bin/printf")
    #expect(model.desktopWallpaperKind == .terminal && !model.showsReturnToDesktop)
    #expect(model.successBannerMessage == "Terminal Wallpaper plays on the Desktop and the Lock Screen again.")
}

/// With an animation on the Desktop and another one in the preview, Lock
/// Screen Only plays the preview on the Lock Screen beside it: the Desktop
/// animation keeps playing and is never restarted or removed. Desktop + Lock
/// Screen with the Desktop's animation in the preview takes it back in place.
@Test @MainActor
func lockScreenOnlyPlaysASecondTerminalAnimationBesideTheDesktopOne() async throws {
    let (model, video, terminal, controller, selection, _, cleanup) = try crossKindFixture("terminal-second-program")
    defer { cleanup() }
    let pipes = TerminalCommandConfiguration(executable: "/usr/bin/printf", arguments: ["terminal wallpaper"])
    selection.selectTerminal(.init(command: pipes))
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { terminal.status.running }

    let other = TerminalCommandConfiguration(executable: "/bin/echo", arguments: ["other"])
    terminal.executable = "/bin/echo"
    terminal.argumentsText = "other"
    selection.selectTerminal(.init(command: other))
    #expect(model.mainSecondaryDestination == .lockScreenOnly && model.placesPreviewBesideDesktop)
    #expect(model.canPerformMainSecondaryAction)
    model.performMainSecondaryAction()
    try await settleCrossKind(model, terminal) { controller.currentStatus.config.lockScreenProgram != nil }

    #expect(controller.lockScreenPrograms.last??.command == other)
    #expect(terminal.status.running && controller.startCount == 1, "The Desktop animation is never restarted")
    #expect(controller.currentStatus.config.command == pipes && !controller.currentStatus.config.behavior.lockScreenOnly)
    #expect(model.desktopWallpaperKind == .terminal && model.lockScreenOnlyKind == .terminal && model.playsTwoRuntimes)
    #expect(model.nowPlaying.detail.hasPrefix("Terminal · Desktop · Lock Screen: “"))
    #expect(model.successBannerMessage?.hasPrefix("Terminal Wallpaper plays on the Lock Screen; the Desktop keeps") == true)
    #expect(!model.showsReturnToDesktop && video.clearCallCount == 0 && video.lockCallCount == 0)
    // The preview plays on the Lock Screen now: nothing to replace there.
    #expect(!model.isPreviewingReplacement && !model.placesPreviewBesideDesktop)
    #expect(model.mainSecondaryDestination == .desktopAndLockScreen)

    // The Desktop's animation in the preview: Desktop + Lock Screen puts it
    // back on the Lock Screen without a restart.
    terminal.executable = "/usr/bin/printf"
    terminal.argumentsText = "terminal wallpaper"
    selection.selectTerminal(.init(command: pipes))
    #expect(model.mainSecondaryDestination == .desktopAndLockScreen && model.canPerformMainSecondaryAction)
    model.performMainSecondaryAction()
    try await settleCrossKind(model, terminal) { controller.currentStatus.config.lockScreenProgram == nil }
    #expect(controller.lockScreenPrograms.count == 2 && controller.lockScreenPrograms.last! == nil)
    #expect(controller.startCount == 1 && terminal.status.running)
    #expect(model.lockScreenOnlyKind == nil && model.desktopWallpaperKind == .terminal)
    #expect(model.successBannerMessage == "Terminal Wallpaper plays on the Desktop and the Lock Screen again.")
}

/// A failed second program leaves the Desktop animation playing and says why.
@Test @MainActor
func aFailedSecondTerminalAnimationIsReportedAndTheDesktopKeepsPlaying() async throws {
    let (model, _, terminal, controller, selection, _, cleanup) = try crossKindFixture("terminal-second-program-fails")
    defer { cleanup() }
    let pipes = TerminalCommandConfiguration(executable: "/usr/bin/printf", arguments: ["terminal wallpaper"])
    selection.selectTerminal(.init(command: pipes))
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { terminal.status.running }
    terminal.executable = "/bin/echo"
    terminal.argumentsText = "other"
    selection.selectTerminal(.init(command: .init(executable: "/bin/echo", arguments: ["other"])))
    controller.rejectStart = true
    model.alertMessage = nil
    model.performMainSecondaryAction()
    try await settleCrossKind(model, terminal) { model.alertMessage != nil }
    #expect(model.alertMessage == TerminalWallpaperControllerError.videoWallpaperAlreadyRunning.localizedDescription)
    #expect(controller.currentStatus.config.lockScreenProgram == nil && controller.currentStatus.config.command == pipes)
    #expect(terminal.status.running && model.desktopWallpaperKind == .terminal && model.lockScreenOnlyKind == nil)
}

@Test @MainActor
func aFailedMoveOfTheTerminalIsReportedInTheMainWindow() async throws {
    let (model, _, terminal, controller, selection, _, cleanup) = try crossKindFixture("terminal-move-fails")
    defer { cleanup() }
    selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf", arguments: ["terminal wallpaper"])))
    model.performMainPrimaryAction()
    try await settleCrossKind(model, terminal) { terminal.status.running }
    controller.rejectStart = true
    model.alertMessage = nil
    model.performMainSecondaryAction()
    try await settleCrossKind(model, terminal) { model.alertMessage != nil }
    #expect(model.alertMessage == TerminalWallpaperControllerError.videoWallpaperAlreadyRunning.localizedDescription)
    #expect(!controller.currentStatus.config.behavior.lockScreenOnly && model.desktopWallpaperKind == .terminal)
}

// MARK: Three places: Both, Desktop, Lock Screen

@MainActor
private func placementFixture(_ name: String) throws -> (AppViewModel, MockNativeWallpaperController,
    TerminalWallpaperViewModel, StubTerminalWallpaperController, WallpaperPreviewSelectionStore, () -> Void) {
    let (model, video, terminal, controller, selection, _, cleanup) = try crossKindFixture(name)
    video.statusShowOnLockScreen = true
    model.showOnLockScreenEnabled = true
    return (model, video, terminal, controller, selection, cleanup)
}

@MainActor
private func preview(_ terminal: TerminalWallpaperViewModel, _ selection: WallpaperPreviewSelectionStore,
                     _ executable: String, _ argument: String) -> TerminalCommandConfiguration {
    terminal.executable = executable
    terminal.argumentsText = argument
    let command = TerminalCommandConfiguration(executable: executable, arguments: [argument])
    selection.selectTerminal(.init(command: command))
    return command
}

@MainActor
private func settlePlacement(_ model: AppViewModel, _ terminal: TerminalWallpaperViewModel,
                             until condition: () -> Bool) async throws {
    if try await terminalEventually(pollNanoseconds: 20_000_000, {
        condition() && !model.isReplacingWallpaper && !terminal.isBusy && !model.isLifecycleBusy
            && !model.lifecycleViewModel.hasActiveOrPendingLifecycleOperation
    }) { return }
    Issue.record("The arrangement did not settle: \(model.currentArrangement)")
}

/// Each button always means one place, and the other place keeps what it
/// shows: two Terminal animations are set, swapped and taken off one place
/// at a time without the other one restarting.
@Test @MainActor
func theThreePlacesPutTheTerminalPreviewWhereTheyName() async throws {
    let (model, video, terminal, controller, selection, cleanup) = try placementFixture("places-terminal")
    defer { cleanup() }
    let pipes = preview(terminal, selection, "/usr/bin/printf", "pipes")
    #expect(model.currentArrangement == .init(desktop: nil, lockScreen: nil))
    #expect(model.placementState(.both).enabled && model.placementState(.desktop).enabled
            && model.placementState(.lockScreen).enabled)

    model.place(.both)
    try await settlePlacement(model, terminal) { terminal.status.running }
    let both = model.currentArrangement
    #expect(both.desktop == .terminal(.init(command: pipes)) && both.lockScreen == both.desktop)
    #expect(model.slotSummary(.lockScreen).title == "Same as Desktop")
    // The preview plays everywhere already.
    for place in WallpaperPlace.allCases { #expect(model.placementState(place).isCurrent) }

    // Another animation on the Lock Screen: the Desktop one keeps playing.
    let matrix = preview(terminal, selection, "/bin/echo", "matrix")
    #expect(model.placementState(.lockScreen).help.contains("the Desktop keeps"))
    model.place(.lockScreen)
    try await settlePlacement(model, terminal) { model.currentArrangement.lockScreen == .terminal(.init(command: matrix)) }
    #expect(controller.startCount == 1, "The Desktop animation is never restarted")
    #expect(model.currentArrangement.desktop == .terminal(.init(command: pipes)))
    #expect(model.placementState(.lockScreen).isCurrent && !model.placementState(.both).isCurrent)

    // A third animation on the Desktop: the Lock Screen keeps its own.
    let fire = preview(terminal, selection, "/bin/echo", "fire")
    model.place(.desktop)
    try await settlePlacement(model, terminal) { model.currentArrangement.desktop == .terminal(.init(command: fire)) }
    #expect(model.currentArrangement.lockScreen == .terminal(.init(command: matrix)))
    #expect(controller.currentStatus.config.lockScreenProgram?.command.arguments == ["matrix"])

    // The user's own Lock Screen; the Desktop animation stays.
    model.clear(.lockScreen)
    try await settlePlacement(model, terminal) { model.currentArrangement.lockScreen == nil }
    #expect(model.currentArrangement.desktop == .terminal(.init(command: fire)))
    #expect(controller.currentStatus.config.lockScreenProgram == nil)
    #expect(video.lockScreenPlaybackRequests.last == false)
    #expect(model.slotSummary(.lockScreen).isUserWallpaper)

    // Set on Both brings the Lock Screen back for it.
    model.place(.both)
    try await settlePlacement(model, terminal) { model.currentArrangement.lockScreen != nil }
    #expect(model.currentArrangement.lockScreen == model.currentArrangement.desktop)
    #expect(video.lockScreenPlaybackRequests.last == true)

    // The user's own Desktop: the animation moves to the Lock Screen alone.
    model.clear(.desktop)
    try await settlePlacement(model, terminal) { model.currentArrangement.desktop == nil }
    #expect(model.currentArrangement.lockScreen == .terminal(.init(command: fire)))
    #expect(controller.currentStatus.config.behavior.lockScreenOnly && terminal.status.running)

    // Nothing left: × removes it.
    model.clear(.lockScreen)
    try await settlePlacement(model, terminal) { !terminal.status.running }
    #expect(model.currentArrangement == .init(desktop: nil, lockScreen: nil))
    #expect(video.clearCallCount == 0 && video.lockCallCount == 0, "The video runtime is never touched")
}

/// Set on Desktop keeps the Lock Screen as it is: the user's own one when
/// nothing played, or the animation that played on both.
@Test @MainActor
func setOnDesktopKeepsWhatTheLockScreenShows() async throws {
    let (model, _, terminal, controller, selection, cleanup) = try placementFixture("places-desktop")
    defer { cleanup() }
    let pipes = preview(terminal, selection, "/usr/bin/printf", "pipes")
    model.place(.desktop)
    try await settlePlacement(model, terminal) { terminal.status.running }
    #expect(model.currentArrangement == .init(desktop: .terminal(.init(command: pipes)), lockScreen: nil))
    #expect(!model.showOnLockScreenEnabled)
    #expect(model.placementState(.desktop).isCurrent && model.placementState(.both).enabled)

    model.place(.both)
    try await settlePlacement(model, terminal) { model.currentArrangement.lockScreen != nil }
    let matrix = preview(terminal, selection, "/bin/echo", "matrix")
    model.place(.desktop)
    try await settlePlacement(model, terminal) { model.currentArrangement.desktop == .terminal(.init(command: matrix)) }
    #expect(model.currentArrangement.lockScreen == .terminal(.init(command: pipes)),
            "The animation that played on both stays on the Lock Screen")
    #expect(controller.currentStatus.config.lockScreenProgram?.command == pipes)
}

/// A slot's name puts what plays there back in the preview.
@Test @MainActor
func aPlacesNameShowsItsWallpaperInThePreview() async throws {
    let (model, _, terminal, _, selection, cleanup) = try placementFixture("places-preview")
    defer { cleanup() }
    _ = preview(terminal, selection, "/usr/bin/printf", "pipes")
    model.place(.both)
    try await settlePlacement(model, terminal) { terminal.status.running }
    let matrix = preview(terminal, selection, "/bin/echo", "matrix")
    model.place(.lockScreen)
    try await settlePlacement(model, terminal) { model.currentArrangement.lockScreen == .terminal(.init(command: matrix)) }
    _ = preview(terminal, selection, "/bin/echo", "elsewhere")
    model.previewSlot(.desktop)
    #expect(selection.terminalConfiguration?.command.arguments == ["pipes"])
    #expect(terminal.draftConfig.command.arguments == ["pipes"])
    model.previewSlot(.lockScreen)
    #expect(selection.terminalConfiguration?.command.arguments == ["matrix"])
    #expect(model.placementState(.lockScreen).isCurrent)
}

/// A video in the preview goes to the Lock Screen beside a Desktop animation.
@Test @MainActor
func aVideoGoesToTheLockScreenBesideADesktopAnimation() async throws {
    let (model, video, terminal, controller, selection, url, cleanup) = try crossKindFixture("places-video")
    defer { cleanup() }
    video.statusShowOnLockScreen = true
    model.showOnLockScreenEnabled = true
    _ = preview(terminal, selection, "/usr/bin/printf", "pipes")
    model.place(.both)
    try await settlePlacement(model, terminal) { terminal.status.running }
    // A second animation plays on the Lock Screen first; only it leaves.
    let matrix = preview(terminal, selection, "/bin/echo", "matrix")
    model.place(.lockScreen)
    try await settlePlacement(model, terminal) { model.currentArrangement.lockScreen == .terminal(.init(command: matrix)) }
    model.selectLocalVideoForPreview(url)
    #expect(model.previewWallpaper == .video(url))
    #expect(model.placementState(.lockScreen).help.contains("the Desktop keeps “"))
    #expect(model.placementState(.lockScreen).enabled)
    model.place(.lockScreen)
    try await settlePlacement(model, terminal) { video.lockCallCount > 0 || model.alertMessage != nil }
    #expect(model.alertMessage == nil)
    #expect(video.lockCallCount == 1 && video.clearCallCount == 0)
    #expect(terminal.status.running && controller.startCount == 1, "The Desktop animation keeps playing")
    #expect(controller.currentStatus.config.lockScreenProgram == nil)
    #expect(controller.lockScreenPrograms.last! == nil)
}

/// A place a wallpaper can't play on turns its button off and says why, and
/// nothing is started.
@Test @MainActor
func aPlaceAWallpaperCantPlayOnSaysWhy() async throws {
    let (model, video, terminal, controller, selection, url, cleanup) = try crossKindFixture("places-unsupported")
    defer { cleanup() }
    let web = WallpaperArrangement(desktop: .video(url), lockScreen: .web("project"))
    #expect(model.unsupportedReason(for: web)?.contains("Use Set on Both") == true)
    #expect(model.unsupportedReason(for: .init(desktop: nil, lockScreen: .web("project"))) != nil)
    #expect(model.unsupportedReason(for: .init(desktop: .web("project"), lockScreen: .web("project"))) == nil)

    // A Mac whose Lock Screen AuraFlow can't use offers Desktop only.
    video.lockScreenCapabilities = .modernMacOS26(isAvailable: false)
    await model.loadStatus()
    _ = preview(terminal, selection, "/usr/bin/printf", "pipes")
    #expect(!model.placementState(.lockScreen).enabled)
    #expect(!model.placementState(.lockScreen).help.isEmpty)
    #expect(!model.placementState(.both).enabled && model.placementState(.desktop).enabled)
    model.place(.lockScreen)
    try await Task.sleep(for: .milliseconds(100))
    #expect(controller.startCount == 0 && !terminal.status.running)
}

enum PlacementOrderKind: String, CaseIterable, CustomTestStringConvertible {
    case video, terminal
    var testDescription: String { rawValue }
}

/// Set on Lock Screen, then another wallpaper Set on Desktop, keeps the first
/// one on the Lock Screen; and the other way round. Every pair of kinds.
@Test(arguments: PlacementOrderKind.allCases, PlacementOrderKind.allCases)
@MainActor
func eachPlaceKeepsItsWallpaperWhenTheOtherOneIsSet(first: PlacementOrderKind, second: PlacementOrderKind) async throws {
    for lockFirst in [true, false] {
        let (model, video, terminal, _, selection, firstVideo, cleanup) =
            try crossKindFixture("order-\(first)-\(second)-\(lockFirst)")
        defer { cleanup() }
        video.statusShowOnLockScreen = true
        model.showOnLockScreenEnabled = true
        let secondVideo = firstVideo.deletingLastPathComponent().appendingPathComponent("second.mp4")
        FileManager.default.createFile(atPath: secondVideo.path, contents: Data(), attributes: nil)

        func choose(_ kind: PlacementOrderKind, _ index: Int) -> PlacedWallpaper {
            switch kind {
            case .video:
                let url = index == 0 ? firstVideo : secondVideo
                model.selectLocalVideoForPreview(url)
                return .video(url)
            case .terminal:
                let command = preview(terminal, selection, "/bin/echo", index == 0 ? "first" : "second")
                return .terminal(.init(command: command))
            }
        }
        let label = "\(first) then \(second), \(lockFirst ? "Lock Screen" : "Desktop") first"
        let a = choose(first, 0)
        model.place(lockFirst ? .lockScreen : .desktop)
        try await settlePlacement(model, terminal) {
            lockFirst ? model.currentArrangement.lockScreen == a : model.currentArrangement.desktop == a
        }
        #expect(model.alertMessage == nil, "\(label): \(model.alertMessage ?? "")")
        let b = choose(second, 1)
        #expect(model.placementState(lockFirst ? .desktop : .lockScreen).enabled,
                "\(label): \(model.placementState(lockFirst ? .desktop : .lockScreen).help)")
        model.place(lockFirst ? .desktop : .lockScreen)
        let wanted = lockFirst ? WallpaperArrangement(desktop: b, lockScreen: a)
            : WallpaperArrangement(desktop: a, lockScreen: b)
        try await settlePlacement(model, terminal) { model.currentArrangement == wanted || model.alertMessage != nil }
        #expect(model.alertMessage == nil, "\(label): \(model.alertMessage ?? "")")
        #expect(model.currentArrangement == wanted, "\(label): \(model.currentArrangement)")
    }
}

/// A new Desktop video while the Lock Screen plays its own video (alone, beside
/// another Desktop video, or the same video on both places): the video
/// runtime starts the new Desktop video with the Lock Screen's video already
/// in place. It used to remove everything, start the new video on both
/// places and then put the Lock Screen's video back, so a lock during those
/// 10 seconds showed the new Desktop video there.
@Test(arguments: ["lockOnly", "besideAnotherVideo", "sameOnBoth", "besideAnimation"]) @MainActor
func aNewDesktopVideoNeverReachesTheLockScreenVideo(setup: String) async throws {
    let (model, video, terminal, _, selection, videoURL, cleanup) =
        try crossKindFixture("desktop-video-keeps-lock-video-\(setup)")
    defer { cleanup() }
    video.statusShowOnLockScreen = true
    model.showOnLockScreenEnabled = true
    let folder = videoURL.deletingLastPathComponent()
    let lockURL = folder.appendingPathComponent("lock.mp4")
    let otherURL = folder.appendingPathComponent("other-desktop.mp4")
    let newURL = folder.appendingPathComponent("new-desktop.mp4")
    for url in [lockURL, otherURL, newURL] {
        FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: nil)
    }
    switch setup {
    case "besideAnotherVideo":
        model.selectLocalVideoForPreview(otherURL)
        model.place(.both)
        try await settleCrossKind(model, terminal) { model.currentArrangement.desktop == .video(otherURL) }
        model.selectLocalVideoForPreview(lockURL)
        model.place(.lockScreen)
    case "sameOnBoth":
        model.selectLocalVideoForPreview(lockURL)
        model.place(.both)
    case "besideAnimation":
        model.selectLocalVideoForPreview(lockURL)
        model.place(.lockScreen)
        try await settleCrossKind(model, terminal) { model.currentArrangement.lockScreen == .video(lockURL) }
        selection.selectTerminal(.init(command: .init(executable: "/usr/bin/printf", arguments: ["desktop animation"])))
        model.place(.desktop)
        try await settleCrossKind(model, terminal) { terminal.status.running }
    default:
        model.selectLocalVideoForPreview(lockURL)
        model.place(.lockScreen)
    }
    try await settleCrossKind(model, terminal) { model.currentArrangement.lockScreen == .video(lockURL) }
    #expect(model.alertMessage == nil)

    let clears = video.clearCallCount
    let locks = video.lockCallCount
    var lockScreens: [PlacedWallpaper?] = []
    model.selectLocalVideoForPreview(newURL)
    #expect(model.placementState(.desktop).enabled)
    model.place(.desktop)
    try await terminalEventually(pollNanoseconds: 2_000_000) {
        lockScreens.append(model.currentArrangement.lockScreen)
        return model.currentArrangement.desktop == .video(newURL) && !model.isReplacingWallpaper
            && !terminal.isBusy && !model.isLifecycleBusy
            && !model.lifecycleViewModel.hasActiveOrPendingLifecycleOperation
    }
    #expect(model.alertMessage == nil)
    #expect(model.currentArrangement == .init(desktop: .video(newURL), lockScreen: .video(lockURL)))
    #expect(!lockScreens.contains(.video(newURL)), "The Lock Screen never shows the new Desktop video")
    #expect(video.clearCallCount == clears, "The Lock Screen video is never removed")
    #expect(video.lockCallCount == locks, "nor installed again")
    #expect(video.startKeptLockScreenVideos.last == lockURL.standardizedFileURL)
    #expect(!terminal.status.running)
}

enum PlayingSetup: String, CaseIterable, CustomTestStringConvertible {
    case videoOnBoth, terminalOnBoth
    case videoBesideVideo, videoBesideTerminal, terminalBesideVideo, terminalBesideTerminal
    case videoOnDesktopOnly, terminalOnDesktopOnly
    case videoOnLockScreenOnly, terminalOnLockScreenOnly
    var testDescription: String { rawValue }
}

/// While wallpapers already play, a newly chosen one set on one place
/// replaces only that place: the other place keeps exactly what it showed,
/// at every moment of the change. Every playing arrangement of videos and
/// animations, every new kind, both places.
@Test(arguments: PlayingSetup.allCases, PlacementOrderKind.allCases)
@MainActor
func aNewWallpaperSetOnOnePlaceNeverChangesTheOtherPlace(setup: PlayingSetup, newKind: PlacementOrderKind) async throws {
    for place in [WallpaperPlace.desktop, .lockScreen] {
        let (model, video, terminal, _, selection, firstVideo, cleanup) =
            try crossKindFixture("keep-other-\(setup)-\(newKind)-\(place)")
        defer { cleanup() }
        video.statusShowOnLockScreen = true
        model.showOnLockScreenEnabled = true
        let folder = firstVideo.deletingLastPathComponent()
        var index = 0
        func choose(_ kind: PlacementOrderKind) -> PlacedWallpaper {
            index += 1
            switch kind {
            case .video:
                let url = folder.appendingPathComponent("video-\(index).mp4")
                FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: nil)
                model.selectLocalVideoForPreview(url)
                return .video(url)
            case .terminal:
                let command = preview(terminal, selection, "/bin/echo", "animation-\(index)")
                return .terminal(.init(command: command))
            }
        }
        func put(_ kind: PlacementOrderKind, on where_: WallpaperPlace) async throws {
            let wallpaper = choose(kind)
            model.place(where_)
            try await settlePlacement(model, terminal) {
                switch where_ {
                case .both: return model.currentArrangement == .init(desktop: wallpaper, lockScreen: wallpaper)
                case .desktop: return model.currentArrangement.desktop == wallpaper
                case .lockScreen: return model.currentArrangement.lockScreen == wallpaper
                }
            }
        }
        switch setup {
        case .videoOnBoth: try await put(.video, on: .both)
        case .terminalOnBoth: try await put(.terminal, on: .both)
        case .videoBesideVideo: try await put(.video, on: .both); try await put(.video, on: .lockScreen)
        case .videoBesideTerminal: try await put(.video, on: .both); try await put(.terminal, on: .lockScreen)
        case .terminalBesideVideo: try await put(.terminal, on: .both); try await put(.video, on: .lockScreen)
        case .terminalBesideTerminal: try await put(.terminal, on: .both); try await put(.terminal, on: .lockScreen)
        case .videoOnDesktopOnly: try await put(.video, on: .desktop)
        case .terminalOnDesktopOnly: try await put(.terminal, on: .desktop)
        case .videoOnLockScreenOnly: try await put(.video, on: .lockScreen)
        case .terminalOnLockScreenOnly: try await put(.terminal, on: .lockScreen)
        }
        let label = "\(setup), new \(newKind) on \(place)"
        #expect(model.alertMessage == nil, "\(label) setup: \(model.alertMessage ?? "")")
        let before = model.currentArrangement
        let new = choose(newKind)
        let wanted = place == .desktop ? WallpaperArrangement(desktop: new, lockScreen: before.lockScreen)
            : WallpaperArrangement(desktop: before.desktop, lockScreen: new)
        let state = model.placementState(place)
        guard model.unsupportedReason(for: wanted) == nil else { continue }
        #expect(state.enabled, "\(label): \(state.help)")
        guard state.enabled else { continue }
        var kept: [PlacedWallpaper?] = []
        model.place(place)
        try await terminalEventually(pollNanoseconds: 2_000_000) {
            kept.append(place == .desktop ? model.currentArrangement.lockScreen : model.currentArrangement.desktop)
            return (model.currentArrangement == wanted || model.alertMessage != nil) && !model.isReplacingWallpaper
                && !terminal.isBusy && !model.isLifecycleBusy
                && !model.lifecycleViewModel.hasActiveOrPendingLifecycleOperation
        }
        #expect(model.alertMessage == nil, "\(label): \(model.alertMessage ?? "")")
        #expect(model.currentArrangement == wanted, "\(label): \(before) -> \(model.currentArrangement)")
        let other = place == .desktop ? before.lockScreen : before.desktop
        #expect(kept.allSatisfy { $0 == other }, "\(label): the other place changed on the way: \(Set(kept.map { "\(String(describing: $0))" }))")
    }
}

/// × on one place while wallpapers play: only that place shows the user's own
/// wallpaper again; the other place keeps exactly what it showed, at every
/// moment of the change. Every playing arrangement of videos and animations.
@Test(arguments: PlayingSetup.allCases)
@MainActor
func clearingOnePlaceNeverChangesTheOtherPlace(setup: PlayingSetup) async throws {
    for slot in [WallpaperSlot.desktop, .lockScreen] {
        let (model, video, terminal, _, selection, firstVideo, cleanup) =
            try crossKindFixture("clear-keeps-other-\(setup)-\(slot)")
        defer { cleanup() }
        video.statusShowOnLockScreen = true
        model.showOnLockScreenEnabled = true
        let folder = firstVideo.deletingLastPathComponent()
        var index = 0
        func put(_ kind: PlacementOrderKind, on where_: WallpaperPlace) async throws {
            index += 1
            let wallpaper: PlacedWallpaper
            switch kind {
            case .video:
                let url = folder.appendingPathComponent("video-\(index).mp4")
                FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: nil)
                model.selectLocalVideoForPreview(url)
                wallpaper = .video(url)
            case .terminal:
                wallpaper = .terminal(.init(command: preview(terminal, selection, "/bin/echo", "animation-\(index)")))
            }
            model.place(where_)
            try await settlePlacement(model, terminal) {
                switch where_ {
                case .both: return model.currentArrangement == .init(desktop: wallpaper, lockScreen: wallpaper)
                case .desktop: return model.currentArrangement.desktop == wallpaper
                case .lockScreen: return model.currentArrangement.lockScreen == wallpaper
                }
            }
        }
        switch setup {
        case .videoOnBoth: try await put(.video, on: .both)
        case .terminalOnBoth: try await put(.terminal, on: .both)
        case .videoBesideVideo: try await put(.video, on: .both); try await put(.video, on: .lockScreen)
        case .videoBesideTerminal: try await put(.video, on: .both); try await put(.terminal, on: .lockScreen)
        case .terminalBesideVideo: try await put(.terminal, on: .both); try await put(.video, on: .lockScreen)
        case .terminalBesideTerminal: try await put(.terminal, on: .both); try await put(.terminal, on: .lockScreen)
        case .videoOnDesktopOnly: try await put(.video, on: .desktop)
        case .terminalOnDesktopOnly: try await put(.terminal, on: .desktop)
        case .videoOnLockScreenOnly: try await put(.video, on: .lockScreen)
        case .terminalOnLockScreenOnly: try await put(.terminal, on: .lockScreen)
        }
        let label = "\(setup), × on \(slot)"
        #expect(model.alertMessage == nil, "\(label) setup: \(model.alertMessage ?? "")")
        let before = model.currentArrangement
        guard (slot == .desktop ? before.desktop : before.lockScreen) != nil else { continue }
        let wanted = slot == .desktop ? WallpaperArrangement(desktop: nil, lockScreen: before.lockScreen)
            : WallpaperArrangement(desktop: before.desktop, lockScreen: nil)
        #expect(model.canClear(slot), "\(label): \(before)")
        guard model.canClear(slot) else { continue }
        var kept: [PlacedWallpaper?] = []
        model.clear(slot)
        try await terminalEventually(pollNanoseconds: 2_000_000) {
            kept.append(slot == .desktop ? model.currentArrangement.lockScreen : model.currentArrangement.desktop)
            return (model.currentArrangement == wanted || model.alertMessage != nil) && !model.isReplacingWallpaper
                && !terminal.isBusy && !model.isLifecycleBusy
                && !model.lifecycleViewModel.hasActiveOrPendingLifecycleOperation
        }
        #expect(model.alertMessage == nil, "\(label): \(model.alertMessage ?? "")")
        #expect(model.currentArrangement == wanted, "\(label): \(before) -> \(model.currentArrangement)")
        let other = slot == .desktop ? before.lockScreen : before.desktop
        #expect(kept.allSatisfy { $0 == other }, "\(label): the other place changed on the way: \(Set(kept.map { "\(String(describing: $0))" }))")
    }
}

/// × on the Desktop moves a video playing on both places to the Lock Screen
/// alone, which plays it from a helper that prepares the lock seconds later.
/// The change is not done, nor reported, before that helper is ready: a lock
/// in between would show the user's own wallpaper, as if the Lock Screen's
/// wallpaper were removed too. The same holds for every other way a video
/// gets to the Lock Screen alone.
@Test(arguments: [PlayingSetup.videoOnBoth, .videoBesideVideo])
@MainActor
func clearingTheDesktopFinishesOnlyOnceTheLockScreenVideoCanShow(setup: PlayingSetup) async throws {
    let (model, video, terminal, _, _, firstVideo, cleanup) =
        try crossKindFixture("clear-desktop-waits-lock-\(setup)")
    defer { cleanup() }
    video.statusShowOnLockScreen = true
    model.showOnLockScreenEnabled = true
    model.selectLocalVideoForPreview(firstVideo)
    model.place(.both)
    try await settlePlacement(model, terminal) {
        model.currentArrangement == .init(desktop: .video(firstVideo), lockScreen: .video(firstVideo))
    }
    var lock = PlacedWallpaper.video(firstVideo)
    if setup == .videoBesideVideo {
        let other = firstVideo.deletingLastPathComponent().appendingPathComponent("lock-own.mp4")
        FileManager.default.createFile(atPath: other.path, contents: Data(), attributes: nil)
        model.selectLocalVideoForPreview(other)
        model.place(.lockScreen)
        lock = .video(other)
        try await settlePlacement(model, terminal) { model.currentArrangement.lockScreen == lock }
    }
    #expect(model.alertMessage == nil, "\(setup): \(model.alertMessage ?? "")")
    model.successBannerMessage = nil
    let waitsBefore = video.lockScreenOnlyReadinessWaits
    video.lockScreenOnlyHelperReady = false

    model.clear(.desktop)
    try await terminalEventually(pollNanoseconds: 2_000_000) {
        video.statusLockScreenOnly && video.lockScreenOnlyReadinessWaits > waitsBefore
    }
    // Installed, not yet ready: the change is still going on.
    try await Task.sleep(nanoseconds: 50_000_000)
    #expect(model.isReplacingWallpaper, "\(setup): finished before the Lock Screen could show its video")
    #expect(model.successBannerMessage == nil, "\(setup): \(model.successBannerMessage ?? "")")
    #expect(model.currentArrangement.lockScreen == lock)

    video.lockScreenOnlyHelperReady = true
    try await settlePlacement(model, terminal) {
        model.currentArrangement == .init(desktop: nil, lockScreen: lock)
    }
    #expect(model.alertMessage == nil, "\(setup): \(model.alertMessage ?? "")")
    #expect(model.successBannerMessage?.contains("plays on the Lock Screen") == true,
            "\(setup): \(model.successBannerMessage ?? "no banner")")
}

/// A helper that never gets ready leaves the Lock Screen's video selected and
/// says why it can't show yet and what to do, instead of reporting success.
@Test @MainActor
func aLockScreenVideoThatCannotShowYetSaysWhyAndWhatToDo() async throws {
    let (model, video, terminal, _, _, firstVideo, cleanup) =
        try crossKindFixture("clear-desktop-lock-not-ready")
    defer { cleanup() }
    video.statusShowOnLockScreen = true
    model.showOnLockScreenEnabled = true
    model.selectLocalVideoForPreview(firstVideo)
    model.place(.both)
    try await settlePlacement(model, terminal) {
        model.currentArrangement == .init(desktop: .video(firstVideo), lockScreen: .video(firstVideo))
    }
    model.successBannerMessage = nil
    model.lockScreenOnlyReadyTimeout = 0.05
    video.lockScreenOnlyHelperReady = false
    video.lockScreenOnlyNotReadyReason = "its helper has not prepared the lock yet"

    model.clear(.desktop)
    try await settlePlacement(model, terminal) { model.alertMessage != nil }
    let message = model.alertMessage ?? ""
    #expect(message.contains("can't show there yet: its helper has not prepared the lock yet"), "\(message)")
    #expect(message.contains("Wait a few seconds before locking the Mac"), "\(message)")
    #expect(model.successBannerMessage == nil)
    #expect(model.currentArrangement == .init(desktop: nil, lockScreen: .video(firstVideo)))
}
