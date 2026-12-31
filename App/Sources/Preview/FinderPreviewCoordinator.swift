import AppKit
import ApplicationServices
import Engine
import MenuCatalog
import SwiftUI
import os

enum FinderPreviewPresence: Equatable {
    case hidden, notice, docked

    enum Window {
        case absent, visible, unavailable
    }

    init(enabled: Bool, trusted: Bool, window: Window) {
        switch (enabled, trusted, window) {
        case (false, _, _), (true, true, .absent): self = .hidden
        case (true, false, _), (true, true, .unavailable): self = .notice
        case (true, true, .visible): self = .docked
        }
    }
}

@MainActor
final class FinderPreviewCoordinator: NSObject, NSWindowDelegate {
    private static let finderIdentifier = "com.apple.finder"
    // Value of kAXTrustedCheckOptionPrompt, which isn't Sendable.
    private static let accessibilityPromptOption = "AXTrustedCheckOptionPrompt"
    private static let selectionInterval: TimeInterval = 0.25
    private static let trustInterval: TimeInterval = 1
    private static let failureBackoff: TimeInterval = 2
    // Growing files rebuild the viewer this rarely.
    private static let reloadInterval: Duration = .seconds(1)
    // Surface transient failures after three polls.
    static let transientFailureThreshold = 3

    private let settings: SettingsStore
    private let staging: StagingArea
    private let isTrusted: @MainActor () -> Bool
    private let finderIsFrontmostCheck: (@MainActor () -> Bool)?
    private let frontWindowMatchesCheck: (@MainActor () -> Bool)?
    let storageBar: FinderStorageBar
    private let reader: FinderSelectionReader
    private struct SizeRequest {
        let selection: FinderSelectionReader.Selection
        let started = ContinuousClock.now
        let id = UUID()

        func matches(_ current: FinderSelectionReader.Selection) -> Bool {
            selection.finderReferences == current.finderReferences && selection.matchesFiles(in: current)
        }
    }
    private var sizeRequest: SizeRequest?
    private var selectionRevision: UInt64 = 0
    private var nextSelectionPoll: ContinuousClock.Instant?
    private let logger = Logger(category: "finder-preview")
    private var tracker: FinderWindowTracker?
    private var trackedWindow: FinderWindowTracker.Target?
    private var panel: FinderPreviewPanel?
    private(set) var state = FinderPreviewState()
    private var pollTimer: Timer?
    private var trustTimer: Timer?
    private var activationObserver: (any NSObjectProtocol)?
    private var kindTask: Task<Void, Never>?
    private var inspectedVersion: FileVersion?
    private var inspectedAt = ContinuousClock.now
    private var versionCheck: Task<Void, Never>?
    private var generation: UInt64 = 0 {
        didSet {
            versionCheck?.cancel()
            versionCheck = nil
            state.generation = generation
        }
    }
    private var targetID: CGWindowID?
    private var placement: FinderPreviewGeometry.Placement?
    private var lastDock: FinderPreviewGeometry.Dock?
    private var expandOnReveal = false
    private var trusted = false
    private var appliedEnabled = false
    private var trackingFailed = false
    // Consent prompts follow only a user action.
    private var mayAskConsent = false
    private var storageBarAutomationDenied = false
    private var consecutiveSelectionFailures = 0
    private var observedDisabledKinds: Set<FinderPreviewFileType>
    private var observedTrustedFolders: [String]
    private(set) var retryAfter = Date.distantPast
    var enabledChanged: (() -> Void)?
    var presentPanel: ((MenuEntry, [URL]) -> Void)?

    init(
        settings: SettingsStore, staging: StagingArea, storageBar: FinderStorageBar = FinderStorageBar(),
        reader: FinderSelectionReader = FinderSelectionReader(),
        isTrusted: @escaping @MainActor () -> Bool = { AXIsProcessTrusted() },
        finderIsFrontmost: (@MainActor () -> Bool)? = nil,
        frontWindowMatches: (@MainActor () -> Bool)? = nil
    ) {
        self.settings = settings
        self.staging = staging
        self.storageBar = storageBar
        self.reader = reader
        self.isTrusted = isTrusted
        finderIsFrontmostCheck = finderIsFrontmost
        frontWindowMatchesCheck = frontWindowMatches
        observedDisabledKinds = settings.finderPreview.disabledKinds
        observedTrustedFolders = settings.finderPreview.trustedFolders
        super.init()
        observePreviewSettings()
    }

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(applicationLaunched(_:)),
            name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applicationDidBecomeActive() }
        }
        appliedEnabled = settings.finderPreviewEnabled
        observeEnabled()
        observeStorageBarEnabled()
        attach(prompting: false)
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        activationObserver.map(NotificationCenter.default.removeObserver)
        activationObserver = nil
        detach()
    }

    func followTrackedWindow(_ window: FinderWindowTracker.Target?, trusted: Bool = true) {
        self.trusted = trusted
        let released = trackedWindow?.dragging == true && window?.dragging == false
        trackedWindow = window
        followWindow(forceSelectionRead: released && finderFrontmost)
    }

    func toggle() {
        settings.finderPreviewEnabled.toggle()
    }

    func requestFromMenuBar() {
        if settings.finderPreviewEnabled, let panel, panel.isVisible, !state.showsTab,
            panel.occlusionState.contains(.visible), panel.isDocked ? finderFrontmost : panel.isKeyWindow
        {
            return toggle()
        }
        expandOnReveal = true
        if !settings.finderPreviewEnabled {
            settings.finderPreviewEnabled = true
        } else if trackingFailed {
            retry()
        } else {
            if let tracker {
                tracker.refreshFocus()
            } else {
                followWindow(forceSelectionRead: true)
            }
            if panel?.isDocked == false { panel?.makeKeyAndOrderFront(nil) }
        }
        guard HostConfiguration.current.interactive, isTrusted() else { return }
        if trackedWindow?.visible == true,
            let finder = NSRunningApplication.runningApplications(withBundleIdentifier: Self.finderIdentifier).first
        {
            if !finder.isActive {
                if NSApp.isActive { NSApp.yieldActivation(to: finder) }
                finder.activate()
            }
            raiseFinderPanels()
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.finderIdentifier) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    func windowWillClose(_ notification: Notification) {
        panel?.delegate = nil
        panel = nil
        settings.finderPreviewEnabled = false
    }

    private func observeEnabled() {
        withObservationTracking {
            _ = settings.finderPreviewEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeEnabled()
                self?.enabledDidChange()
            }
        }
    }

    private func observeStorageBarEnabled() {
        withObservationTracking {
            _ = settings.finderStorageBarEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeStorageBarEnabled()
                self?.storageBarEnabledDidChange()
            }
        }
    }

    private var tracksFinder: Bool { settings.finderPreviewEnabled || settings.finderStorageBarEnabled }

    private var isTracking: Bool { tracker != nil || trackedWindow != nil }

    var isStorageBarVisible: Bool { storageBar.isVisible }
    var isPreviewDocked: Bool { panel?.isDocked == true && panel?.isVisible == true }

    private func observePreviewSettings() {
        withObservationTracking {
            _ = settings.finderPreview
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observePreviewSettings()
                self?.previewSettingsDidChange()
            }
        }
    }

    private func previewSettingsDidChange() {
        let preview = settings.finderPreview
        let changed =
            preview.disabledKinds != observedDisabledKinds || preview.trustedFolders != observedTrustedFolders
        observedDisabledKinds = preview.disabledKinds
        observedTrustedFolders = preview.trustedFolders
        guard changed, state.selectedURL != nil else { return }
        select(state.selectedIndex)
    }

    private func enabledDidChange() {
        enabledChanged?()
        // Same-turn off and on cancel out.
        guard settings.finderPreviewEnabled != appliedEnabled else { return }
        appliedEnabled = settings.finderPreviewEnabled
        guard settings.finderPreviewEnabled else {
            expandOnReveal = false
            reader.cancelConsentRequests()
            guard tracksFinder else { return detach() }
            mayAskConsent = false
            consecutiveSelectionFailures = 0
            clearSelection()
            state.notice = nil
            dismissPanel()
            return updateStorageBar()
        }
        mayAskConsent = true
        storageBarAutomationDenied = false
        consecutiveSelectionFailures = 0
        state.notice = nil
        retryAfter = .distantPast
        generation &+= 1
        guard isTracking else { return attach(prompting: true) }
        followWindow(forceSelectionRead: true)
    }

    private func storageBarEnabledDidChange() {
        guard settings.finderStorageBarEnabled else {
            sizeRequest = nil
            storageBarAutomationDenied = false
            storageBar.stop()
            if !tracksFinder { detach() }
            return
        }
        guard isTracking else { return attach(prompting: false) }
        storageBar.start()
        retryAfter = .distantPast
        followWindow(forceSelectionRead: true)
    }

    private func attach(prompting: Bool) {
        guard tracksFinder, !isTracking else { return }
        trusted =
            prompting
            ? AXIsProcessTrustedWithOptions([Self.accessibilityPromptOption: true] as CFDictionary)
            : isTrusted()
        trackingFailed = false
        guard trusted else {
            logger.notice("Finder Preview requires Accessibility permission")
            startTrustPolling()
            return updatePresence()
        }
        stopTrustPolling()
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.finderIdentifier).isEmpty else {
            return updatePresence()
        }
        let tracker = FinderWindowTracker()
        self.tracker = tracker
        tracker.changed = { [weak self] in
            guard let self else { return }
            self.followTrackedWindow(self.tracker?.target, trusted: self.trusted)
        }
        tracker.focused = { [weak self] in
            guard let self else { return }
            if self.expandOnReveal || self.panel?.isVisible == false { self.updatePresence() }
            if self.finderFrontmost { self.raiseFinderPanels() }
            self.readSelection(immediate: true)
        }
        tracker.mouseDownOnFinder = { [weak self] in self?.finderClicked() }
        tracker.selectionChanged = { [weak self] in self?.finderSelectionChanged() }
        tracker.ended = { [weak self] in self?.finderEnded() }
        tracker.failed = { [weak self] in self?.trackingStopped() }
        if settings.finderStorageBarEnabled { storageBar.start() }
        do {
            try tracker.start()
        } catch {
            logger.error("Finder preview could not dock: \(error.localizedDescription, privacy: .private)")
            return trackingStopped()
        }
        // Starting can fail and stop tracking synchronously.
        guard self.tracker === tracker else { return }
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: Self.selectionInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    private func detach() {
        stopTrustPolling()
        stopTracking()
        state.notice = nil
        mayAskConsent = false
        dismissPanel()
    }

    private func dismissPanel() {
        placement = nil
        lastDock = nil
        state.mode = .automatic
        guard let panel else { return }
        self.panel = nil
        panel.delegate = nil
        panel.contentView = nil
        panel.close()
    }

    private func stopTracking() {
        sizeRequest = nil
        pollTimer?.invalidate()
        pollTimer = nil
        tracker?.stop()
        tracker = nil
        trackedWindow = nil
        targetID = nil
        placement = nil
        lastDock = nil
        consecutiveSelectionFailures = 0
        storageBarAutomationDenied = false
        clearSelection()
        storageBar.stop()
    }

    private func applicationDidBecomeActive() {
        guard storageBarAutomationDenied, !settings.finderPreviewEnabled,
            settings.finderStorageBarEnabled, storageBar.wantsSelection
        else { return }
        storageBarAutomationDenied = false
        retryAfter = .distantPast
        readSelection(immediate: true)
    }

    private func startTrustPolling() {
        guard trustTimer == nil else { return }
        trustTimer = Timer.scheduledTimer(withTimeInterval: Self.trustInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isTrusted() else { return }
                self.attach(prompting: false)
            }
        }
    }

    private func stopTrustPolling() {
        trustTimer?.invalidate()
        trustTimer = nil
    }

    @objc private func applicationLaunched(_ notification: Notification) {
        guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            application.bundleIdentifier == Self.finderIdentifier
        else { return }
        attach(prompting: false)
    }

    private func finderEnded() {
        stopTracking()
        if NSRunningApplication.runningApplications(withBundleIdentifier: Self.finderIdentifier)
            .contains(where: { !$0.isTerminated })
        {
            attach(prompting: false)
            return
        }
        updatePresence()
    }

    private func finderClicked() {
        guard let id = trackedWindow?.id else { return }
        Task { @MainActor [weak self] in
            guard let self, self.finderFrontmost, self.trackedWindow?.id == id else { return }
            self.raiseFinderPanels()
        }
    }

    private func raiseFinderPanels() {
        guard let target = trackedWindow, target.visible, !target.dragging else { return }
        let panels = [panel as NSPanel?, storageBar.panel].compactMap { $0 }.filter(\.isVisible)
        guard !panels.isEmpty, let stack = NSWindow.windowNumbers(options: .allApplications) else { return }
        for panel in panels where NSWindow.isBehind(panel.windowNumber, target.id, frontToBack: stack) {
            panel.order(.above, relativeTo: Int(target.id))
        }
    }

    private func trackingStopped() {
        stopTracking()
        trusted = isTrusted()
        trackingFailed = trusted
        if !trusted { startTrustPolling() }
        updatePresence()
    }

    private func retry() {
        mayAskConsent = true
        storageBarAutomationDenied = false
        guard state.docked else {
            stopTracking()
            return attach(prompting: false)
        }
        state.notice = nil
        consecutiveSelectionFailures = 0
        retryAfter = .distantPast
        readSelection(immediate: true)
    }

    private func updatePresence() {
        let window: FinderPreviewPresence.Window =
            trackingFailed ? .unavailable : trackedWindow?.visible == true ? .visible : .absent
        switch FinderPreviewPresence(enabled: settings.finderPreviewEnabled, trusted: trusted, window: window) {
        case .hidden: hide()
        case .notice: showNotice(trusted ? .unavailable : .accessibility)
        case .docked: dock()
        }
        updateStorageBar()
    }

    private func updateStorageBar() {
        guard settings.finderStorageBarEnabled, let target = trackedWindow, target.visible else {
            sizeRequest = nil
            return storageBar.follow(nil)
        }
        storageBar.follow(
            .init(id: target.id, frame: target.frame, preview: isPreviewDocked && !state.showsTab ? placement : nil))
    }

    private func hide() {
        guard panel != nil || !state.urls.isEmpty else { return }
        consecutiveSelectionFailures = 0
        clearSelection()
        placement = nil
        guard let panel else { return }
        if panel.isDocked {
            panel.orderOut(nil)
        } else {
            self.panel = nil
            panel.delegate = nil
            panel.close()
        }
    }

    private func showNotice(_ notice: FinderPreviewState.Notice) {
        consecutiveSelectionFailures = 0
        clearSelection()
        placement = nil
        state.notice = notice
        state.showsTab = false
        state.docked = false
        let panel = preparedPanel(docked: false)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func dock() {
        if !state.docked {
            state.notice = nil
            state.docked = true
        }
        let panel = preparedPanel(docked: true)
        guard let target = trackedWindow, target.visible else { return }
        let current = state.mode == .expanded && lastDock == .inset ? nil : lastDock
        guard
            let pane = FinderPreviewGeometry.fittedPlacement(
                window: target.frame, screen: target.screen, width: panel.previewWidth, preferring: current)
        else {
            placement = nil
            return panel.orderOut(nil)
        }
        lastDock = pane.dock
        if expandOnReveal {
            state.mode = .expanded
            expandOnReveal = false
        }
        if state.mode == .expanded, pane.dock != .inset { state.mode = .automatic }
        let tab = state.mode == .collapsed || (state.mode == .automatic && pane.dock == .inset)
        let shown =
            tab
            ? FinderPreviewGeometry.tab(
                for: pane, window: target.frame, screen: target.screen, preferring: placement?.dock)
            : pane
        placement = shown
        if state.dock != shown.dock { state.dock = shown.dock }
        if state.showsTab != tab {
            state.showsTab = tab
            if tab { clearSelection() }
        }
        panel.dock(shown, above: target.id, joining: tab ? nil : target.frame)
    }

    private func preparedPanel(docked: Bool) -> FinderPreviewPanel {
        if let panel, panel.isDocked == docked { return panel }
        if let panel {
            panel.delegate = nil
            panel.close()
        }
        let content = NSHostingView(
            rootView: makeView().environment(
                \.presentPanel, PreviewPanelAction { [weak self] in self?.presentPanel?($0, $1) }))
        content.sizingOptions = []
        let panel = FinderPreviewPanel(content: content, docked: docked)
        panel.delegate = self
        panel.closeRequested = { [weak self] in self?.settings.finderPreviewEnabled = false }
        self.panel = panel
        return panel
    }

    private func makeView() -> FinderPreviewView {
        FinderPreviewView(
            state: state, settings: settings, staging: staging,
            close: { [weak self] in self?.settings.finderPreviewEnabled = false },
            retry: { [weak self] in self?.retry() },
            select: { [weak self] in self?.select($0) },
            resize: { [weak self] in self?.resize(by: $0) },
            tuck: { [weak self] in self?.tuck($0) })
    }

    func tuck(_ collapse: Bool) {
        guard isPreviewDocked else { return }
        state.mode = collapse ? .collapsed : .expanded
        followWindow()
    }

    private func resize(by pointerDelta: CGFloat) {
        guard let panel, let placement, !state.showsTab, let target = trackedWindow else { return }
        panel.setPreviewWidth(
            FinderPreviewGeometry.resize(placement, window: target.frame, screen: target.screen, delta: pointerDelta))
        followWindow()
    }

    private func followWindow(forceSelectionRead: Bool = false) {
        let windowID = trackedWindow?.id
        let changedWindow = windowID != nil && windowID != targetID
        if changedWindow {
            sizeRequest = nil
            consecutiveSelectionFailures = 0
            clearSelection()
            targetID = windowID
            state.mode = .automatic
            placement = nil
            lastDock = nil
            if state.notice != .automation { state.notice = nil }
        }
        let wasVisible = panel?.isVisible == true || storageBar.wantsSelection
        let wasTab = state.showsTab
        updatePresence()
        let needsRead = changedWindow || !wasVisible || forceSelectionRead || (wasTab && !state.showsTab)
        let automationBlocked =
            (isPreviewDocked && state.notice == .automation) || (!isPreviewDocked && storageBarAutomationDenied)
        if needsRead, automationBlocked,
            settings.finderStorageBarEnabled, storageBar.wantsSelection
        {
            storageBar.setView(.unknown)
            storageBar.model.update(selectionCount: nil, folder: nil)
        }
        if needsRead { readSelection(immediate: true) }
    }

    func pollSelectionForTesting(immediate: Bool = false) {
        poll(immediate: immediate)
    }

    private var finderFrontmost: Bool { finderIsFrontmostCheck?() ?? (tracker?.finderIsFrontmost == true) }

    func finderSelectionChanged() {
        guard finderFrontmost else { return }
        selectionRevision &+= 1
        sizeRequest = nil
        readSelection(immediate: true)
    }

    private func poll(immediate: Bool = false) {
        if let panel, panel.isDocked, finderFrontmost, let target = trackedWindow, target.visible, !target.dragging {
            if !panel.isVisible { updatePresence() }
            if placement?.dock.overFinder == true || !panel.occlusionState.contains(.visible) {
                raiseFinderPanels()
            }
        }
        readSelection(immediate: immediate)
    }

    private func readSelection(immediate: Bool = false) {
        guard let target = trackedWindow, target.visible, !target.dragging else { return }
        let previewActive = settings.finderPreviewEnabled && isPreviewDocked && (!state.showsTab || mayAskConsent)
        let storageBarActive = settings.finderStorageBarEnabled && storageBar.wantsSelection
        guard previewActive || storageBarActive else { return }
        guard immediate || (finderFrontmost && !reader.inFlight) else { return }
        if !immediate, let nextSelectionPoll, ContinuousClock.now < nextSelectionPoll { return }
        if previewActive {
            guard state.notice != .automation, Date() >= retryAfter else { return }
        } else {
            guard !storageBarAutomationDenied, Date() >= retryAfter else { return }
        }
        let asking = previewActive && mayAskConsent
        let requestedGeneration = generation
        let revision = selectionRevision
        let requestedWindowID = targetID
        reader.read(
            asking: asking,
            isCurrent: { [weak self] in
                // Stale requests never reach the tracker.
                guard let self, generation == requestedGeneration, selectionRevision == revision,
                    targetID == requestedWindowID,
                    trackedWindow?.dragging == false,
                    self.frontWindowMatchesCheck?() ?? (self.tracker?.frontWindowMatchesTarget() == true)
                else { return false }
                if previewActive {
                    return settings.finderPreviewEnabled && isPreviewDocked
                }
                return (!settings.finderPreviewEnabled || state.showsTab)
                    && settings.finderStorageBarEnabled && storageBar.wantsSelection
            }
        ) { [weak self] result in
            guard let self else { return }
            if asking { mayAskConsent = false }
            applySelectionResult(
                result, trackedWindowID: requestedWindowID,
                forPreview: previewActive && settings.finderPreviewEnabled)
        }
    }

    func applySelectionResult(
        _ result: Result<FinderSelectionReader.Selection, FinderSelectionReader.Failure>,
        trackedWindowID: CGWindowID?,
        forPreview: Bool = true
    ) {
        switch result {
        case .success(let selection):
            guard selection.windowID == trackedWindowID else {
                logger.error("Finder selection did not match the tracked window")
                selectionFailed(.unavailable, forPreview: forPreview)
                return
            }
            consecutiveSelectionFailures = 0
            storageBarAutomationDenied = false
            nextSelectionPoll = selection.count >= 64 ? ContinuousClock.now.advanced(by: .seconds(1)) : nil
            if settings.finderStorageBarEnabled {
                storageBar.setView(selection.view)
                updateStorageSelection(selection)
            }
            guard forPreview, !state.showsTab else { return }
            state.notice = nil
            guard selection.urls != state.urls else { return recheckSelectedFile() }
            let previous = state.selectedURL
            state.urls = selection.urls
            select(previous.flatMap { selection.urls.firstIndex(of: $0) } ?? 0)
        case .failure(let failure):
            selectionFailed(failure, forPreview: forPreview)
        }
    }

    private func updateStorageSelection(_ selection: FinderSelectionReader.Selection) {
        let folder = selection.folder ?? selection.urls.first
        let unchanged = sizeRequest?.matches(selection) == true
        let cached = unchanged ? storageBar.model.selectionBytes : nil
        storageBar.model.update(
            selectionCount: selection.count, folder: folder, selectionBytes: selection.totalBytes ?? cached)
        guard let sizes = reader.sizeReader, selection.totalBytes == nil, selection.skipped == 0,
            !selection.urls.isEmpty, storageBar.wantsSelection
        else {
            sizeRequest = nil
            return
        }
        if unchanged, let sizeRequest, sizeRequest.started.duration(to: .now) < .seconds(5) { return }
        let request = SizeRequest(selection: selection)
        sizeRequest = request
        sizes.read(
            asking: false, measuring: selection,
            isCurrent: { [weak self] in
                guard let self, sizeRequest?.id == request.id else { return false }
                guard settings.finderStorageBarEnabled,
                    storageBar.wantsSelection, trackedWindow?.id == selection.windowID, trackedWindow?.visible == true,
                    trackedWindow?.dragging == false,
                    frontWindowMatchesCheck?() ?? (tracker?.frontWindowMatchesTarget() == true)
                else {
                    sizeRequest = nil
                    return false
                }
                return true
            }
        ) { [weak self] result in
            guard let self else { return }
            if case .failure(.automationDenied) = result {
                return selectionFailed(.automationDenied, forPreview: false)
            }
            guard case .success(let measured) = result, request.matches(measured) else {
                sizeRequest = nil
                storageBar.model.update(selectionCount: selection.count, folder: folder)
                return
            }
            storageBar.model.update(
                selectionCount: selection.count, folder: folder, selectionBytes: measured.totalBytes)
        }
    }

    private func selectionFailed(_ failure: FinderSelectionReader.Failure, forPreview: Bool) {
        sizeRequest = nil
        nextSelectionPoll = nil
        if failure == .automationDenied {
            consecutiveSelectionFailures = 0
            if forPreview {
                clearSelection()
                state.notice = .automation
                retryAfter = Date().addingTimeInterval(Self.failureBackoff)
            } else {
                storageBarAutomationDenied = true
            }
            if settings.finderStorageBarEnabled {
                storageBar.setView(.unknown)
                storageBar.model.update(selectionCount: nil, folder: nil)
            }
            return
        }
        guard trackedWindow?.dragging != true else { return }
        consecutiveSelectionFailures += 1
        guard consecutiveSelectionFailures >= Self.transientFailureThreshold else { return }
        if forPreview {
            clearSelection()
            switch failure {
            case .automationDenied: state.notice = .automation
            case .timedOut: state.notice = .timedOut
            case .unavailable: state.notice = .unavailable
            }
        }
        retryAfter = Date().addingTimeInterval(Self.failureBackoff)
        if settings.finderStorageBarEnabled {
            storageBar.setView(.unknown)
            storageBar.model.update(selectionCount: nil, folder: nil)
        }
    }

    private func clearSelection() {
        generation &+= 1
        kindTask?.cancel()
        kindTask = nil
        inspectedVersion = nil
        state.urls = []
        state.selectedIndex = 0
        state.kind = nil
        state.trust = nil
        state.detected = nil
        state.fileFailure = nil
    }

    // Finder reports the same URL after edits.
    private func recheckSelectedFile() {
        guard versionCheck == nil, !state.isLoading, let url = state.selectedURL, let inspected = inspectedVersion
        else { return }
        let requestedGeneration = generation
        let due = inspectedAt.advanced(by: Self.reloadInterval)
        versionCheck = Task { [weak self] in
            do {
                try await Task.sleep(until: due)
            } catch { return }
            let version = await Task.detached { FileVersion(url) }.value
            guard let self, generation == requestedGeneration else { return }
            versionCheck = nil
            inspectedAt = .now
            guard version != inspected else { return }
            select(state.selectedIndex)
        }
    }

    private func select(_ index: Int) {
        generation &+= 1
        kindTask?.cancel()
        inspectedVersion = nil
        state.selectedIndex = index
        state.kind = nil
        state.trust = nil
        state.detected = nil
        state.fileFailure = nil
        guard let url = state.selectedURL else { return }
        let requestedGeneration = generation
        let disabledKinds = settings.finderPreview.disabledKinds
        let trustedFolders = settings.finderPreview.trustedFolders
        kindTask = Task { [weak self] in
            do {
                let (version, inspection) = try await offMain {
                    // Before reading, so later edits differ.
                    let version = FileVersion(url)
                    try Task.checkCancellation()
                    return (
                        version,
                        Result {
                            let (kind, detected) = try PreviewKind.inspectContent(url, disabled: disabledKinds)
                            try Task.checkCancellation()
                            return (kind, PreviewTrust.evaluate(url, trustedFolders: trustedFolders), detected)
                        }
                    )
                }
                guard !Task.isCancelled, let self, generation == requestedGeneration else { return }
                inspectedVersion = version
                inspectedAt = .now
                let (kind, trust, detected) = try inspection.get()
                state.trust = trust
                state.detected = detected
                state.kind = kind
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, let self, generation == requestedGeneration else { return }
                logger.error("Preview file inspection failed: \(error.localizedDescription, privacy: .private)")
                state.fileFailure = String(localized: "This file could not be read.")
            }
        }
    }
}

// Edits, replacement and access changes alter it.
private enum FileVersion: Equatable, Sendable {
    case present(file: UInt64?, size: Int?, modified: Date?, readable: Bool?, download: String?)
    case unavailable(Int)

    init(_ url: URL) {
        var url = url
        url.removeAllCachedResourceValues()
        do {
            let values = try url.resourceValues(forKeys: [
                .fileIdentifierKey, .fileSizeKey, .contentModificationDateKey, .isReadableKey,
                .ubiquitousItemDownloadingStatusKey,
            ])
            self = .present(
                file: values.fileIdentifier, size: values.fileSize, modified: values.contentModificationDate,
                readable: values.isReadable, download: values.ubiquitousItemDownloadingStatus?.rawValue)
        } catch {
            self = .unavailable((error as NSError).code)
        }
    }
}
