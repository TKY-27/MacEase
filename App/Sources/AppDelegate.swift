import AppKit
import Engine
import FoundationModels
import MenuCatalog
import Observation
import SwiftUI
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let updateCheckInterval: TimeInterval = 60 * 60

    private let configuration = HostConfiguration.current
    private let logger = Logger(category: "app")
    private let settings = SettingsStore()
    private let folders = FolderAccessStore()
    private lazy var updates = UpdateChecker(settings: settings)
    private lazy var notifier = BatchNotifier(settings: settings)
    private var jobs: JobCenter?
    private var panels: PanelCoordinator?
    private var finderPreview: FinderPreviewCoordinator?
    private let finderCompanions = FinderCompanionCoordinator()
    private var diagnostics: DiagnosticsWindow?
    private let finderClicks = FinderContextClickMonitor()
    private var organization: OrganizationController?
    private var activity: ActivityWindow?
    private var finderCommands: FinderCommands?
    private var router: RequestRouter?
    private var finderService: FinderService?
    private var statusItem: StatusItemController?
    private var launchFinished = false
    private var terminationPending = false
    private var pendingURLs: [URL] = []
    private var updateTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var settingsWindow: SingleWindowPresenter?
    private var welcomeWindow: SingleWindowPresenter?
    private var updateWindow: SingleWindowPresenter?
    private var launchedAsLoginItem = false
    private var menuWriteScheduled = false
    private var menuInputs: [OperationID]?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let engine: JobEngine
        do {
            engine = try JobEngine(
                supportDirectory: configuration.supportDirectory,
                concurrency: settings.settings.effectiveConcurrency
            )
        } catch {
            let failure = error as NSError
            logger.fault(
                "Support folder unavailable (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
            )
            NSApp.terminate(nil)
            return
        }
        engine.staging.removeStale()
        let jobs = JobCenter(engine: engine, settings: settings, notifier: notifier)
        self.jobs = jobs
        let organization = OrganizationController(
            jobs: jobs, store: settings, supportDirectory: configuration.supportDirectory)
        self.organization = organization
        let panels = PanelCoordinator(jobs: jobs, store: settings, organization: organization)
        self.panels = panels
        let finderPreview = FinderPreviewCoordinator(settings: settings, staging: engine.staging)
        finderPreview.enabledChanged = { [weak self] in self?.refreshMenuFile() }
        finderPreview.presentPanel = { [weak panels] in panels?.present($0, inputs: $1) }
        self.finderPreview = finderPreview
        jobs.presentPanel = { [weak panels] in panels?.present($0, inputs: $1) }
        jobs.presentReport = { [weak panels] in panels?.presentReport($0, operation: $1) }
        jobs.askAgain = { [weak panels] in panels?.askAgain($0, files: $1, reason: $2) ?? false }
        jobs.presentFailure = { [weak panels] in panels?.showFailure($0, message: $1, context: $2) }
        let activity = ActivityWindow(jobs: jobs, notifier: notifier)
        self.activity = activity
        let diagnostics = DiagnosticsWindow(snapshot: { [settings, folders, weak jobs, weak finderClicks] in
            await DiagnosticsSnapshot.capture(
                history: engine.history, folders: folders.locations,
                finder: {
                    .init(
                        previewEnabled: settings.finderPreviewEnabled, previewDocked: finderPreview.isPreviewDocked,
                        storageBarEnabled: settings.finderStorageBarEnabled,
                        storageBarVisible: finderPreview.isStorageBarVisible,
                        gesturesEnabled: settings.doubleRightClick != .off || settings.holdRightClick != .off,
                        gesturesMonitoring: finderClicks?.gestures?.isMonitoring == true)
                },
                organization: { organization.diagnosticsCounts },
                recentDownloadFailure: jobs?.recentDownloadFailure)
        })
        self.diagnostics = diagnostics
        jobs.onReportIssue = { [weak diagnostics] in diagnostics?.reportIssue($0) }
        let finderCommands = FinderCommands(jobs: jobs, settings: settings)
        self.finderCommands = finderCommands
        router = RequestRouter(
            configuration: configuration, jobs: jobs, notifier: notifier,
            menuFile: { [weak self] in self?.settings.currentMenuFile },
            openApp: { [weak self] in self?.openApp() },
            openUpdate: { [weak self] in self?.showUpdate() },
            openPreview: { [weak self] in self?.finderPreview?.toggle() },
            finderCommand: { [weak finderCommands, weak panels] request in
                Task {
                    do { try await finderCommands?.execute(request) } catch is CancellationError {
                    } catch {
                        panels?.showFailure(
                            title: MenuStrings.command(request.action.command),
                            message: FinderCommands.describe(error, paths: request.paths),
                            context: IssueFailureContext(area: .finderMenu, operation: nil, category: .none))
                    }
                }
            })
        notifier.onUndo = { [weak jobs] in jobs?.undo($0) }
        notifier.onShow = { [weak jobs] in jobs?.showOutputs(of: $0) }
        notifier.onDismissBatch = { [weak activity] in activity?.dismissBatch($0) }
        notifier.onOpenUpdate = { [weak self] in self?.showUpdate() }
        makeWindows(jobs: jobs)
        let service = FinderService(settings: settings, jobs: jobs)
        finderService = service
        statusItem = StatusItemController(
            configuration: configuration, jobs: jobs, settings: settings, updates: updates,
            finderService: service, finderPreview: finderPreview,
            showProgress: { [weak activity] in activity?.show() },
            openUpdate: { [weak self] in self?.showUpdate() },
            openDiagnostics: { [weak self] in self?.diagnostics?.show() },
            reportIssue: { [weak self] in self?.diagnostics?.reportIssue() },
            confirmCopy: { [weak self] in self?.notifier.notify(title: $0, body: $1) }
        ) { [weak self] in self?.showSettings() }
        NSApp.mainMenu = MainMenu.make(
            openSettings: { [weak self] in self?.showSettings() },
            openActivity: { [weak activity] in activity?.show() },
            openDiagnostics: { [weak self] in self?.diagnostics?.show() },
            reportIssue: { [weak self] in self?.diagnostics?.reportIssue() })
        settings.onChange = { [weak self] in self?.settingsChanged() }
        folders.onChange = { [weak self] in self?.refreshMenuFile() }
        for name in [
            NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification,
        ] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(folderVolumesChanged(_:)), name: name, object: nil)
        }
        updates.onAvailableRelease = { [notifier] release in
            notifier.notifyUpdate(
                title: String(localized: "MacEase \(release.version) is available", comment: "Update notification"),
                body: String(
                    localized: "View the download link and update instructions.", comment: "Update notification")
            )
        }
        refreshMenuFile()
        observeAvailableUpdate()
        NSApp.servicesProvider = service
        NSUpdateDynamicServices()
        finderPreview.start()
        if configuration.interactive {
            settings.onGestureChange = { [weak self] in self?.configureFinderGestures() }
            configureFinderGestures()
            finderClicks.onSuppressCompanionSurface = finderCompanions.suppressCompanionSurface
            finderClicks.onDirectLeftClickFinderWindow = finderCompanions.directLeftClickFinderWindow
            finderCompanions.start()
            finderClicks.start()
        }
        Task { await finishLaunching(engine: engine, jobs: jobs) }
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? false
        if NSClassFromString("XCTestCase") == nil,
            !settings.onboardingCompleted || (isDefaultLaunch && !launchedAsLoginItem)
        {
            openApp()
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        let launch = NSAppleEventManager.shared().currentAppleEvent
        launchedAsLoginItem =
            launch?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openApp()
        return false
    }

    private func openApp() {
        if settings.onboardingCompleted {
            showSettings()
        } else {
            welcomeWindow?.show()
        }
    }

    private func showSettings() {
        settingsWindow?.show()
        if launchFinished { refreshCapabilities() }
    }

    private func showUpdate() {
        guard updates.availableVersion != nil else { return }
        updateWindow?.show()
    }

    private func makeWindows(jobs: JobCenter) {
        updateWindow = SingleWindowPresenter { [unowned self] in
            UpdateWindow.make(updates: updates) { [weak self] in self?.updateWindow?.close() }
        }
        settingsWindow = SingleWindowPresenter { [unowned self] in
            SettingsWindow.make(
                store: settings, folders: folders, notifier: notifier, jobs: jobs, organization: organization,
                supportDirectory: configuration.supportDirectory,
                showWelcome: { [weak self] in self?.welcomeWindow?.show() },
                rotateToken: { [weak self] in try self?.rotateToken() },
                openDiagnostics: { [weak self] in self?.diagnostics?.show() },
                reportIssue: { [weak self] in self?.diagnostics?.reportIssue() }
            )
        }
        welcomeWindow = SingleWindowPresenter { [unowned self] in
            let view = WelcomeView(notifier: notifier, isFirstRun: !settings.onboardingCompleted) { [weak self] in
                self?.settings.onboardingCompleted = true
                self?.welcomeWindow?.close()
            }
            let content = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: content)
            window.styleMask = [.titled, .closable]
            window.setContentSize(content.view.fittingSize)
            window.title = String(localized: "Welcome to MacEase", comment: "Welcome window title")
            return window
        }
    }

    private func rotateToken() throws {
        try TokenStore.rotate()
        try writeMenuFile()
        refreshCapabilities()
    }

    private func finishLaunching(engine: JobEngine, jobs: JobCenter) async {
        observeModelAvailability()
        refreshCapabilities()
        launchFinished = true
        let queued = pendingURLs
        pendingURLs = []
        queued.forEach { router?.route($0) }
        if let setAside = await engine.history.setAsideFile {
            notifier.notify(
                title: String(localized: "History was reset", comment: "Notification after unreadable history"),
                body: String(localized: "The old history was kept as \(setAside.lastPathComponent).")
            )
        }
        await jobs.refreshRecent()
        await organization?.start()
        await updates.check()
        updateTimer = Timer.scheduledTimer(withTimeInterval: Self.updateCheckInterval, repeats: true) { [updates] _ in
            Task { await updates.check() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshCapabilities()
                await self?.organization?.reconcileAvailableRoots()
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard launchFinished else { return }
        refreshCapabilities()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let jobs else { return .terminateNow }
        guard !terminationPending else { return .terminateLater }
        guard panels?.editorsAllowQuit() ?? true else { return .terminateCancel }
        terminationPending = true
        Task {
            do {
                organization?.stop()
                await panels?.closeFeatureWindows()
                try await jobs.prepareForTermination()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                terminationPending = false
                await organization?.start()
                logger.error("Termination history flush failed: \(error.localizedDescription, privacy: .private)")
                sender.reply(toApplicationShouldTerminate: false)
                let alert = NSAlert()
                alert.messageText = String(
                    localized: "MacEase couldn’t save the undo history.", comment: "Explains why quitting was cancelled"
                )
                alert.informativeText = String(
                    localized:
                        "MacEase didn’t quit. Check free disk space and access to MacEase’s folder in Application Support, then quit again.",
                    comment: "Helps recover from history save failure")
                alert.runModal()
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        if configuration.interactive {
            finderClicks.stop()
            finderCompanions.stop()
        }
        finderPreview?.stop()
        finderCommands?.prepareForTermination()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !terminationPending else { return }
        guard launchFinished else {
            pendingURLs += urls
            return
        }
        urls.forEach { router?.route($0) }
    }

    private func configureFinderGestures() {
        guard settings.doubleRightClick != .off || settings.holdRightClick != .off else {
            finderClicks.gestures = nil
            return
        }
        finderClicks.gestures = FinderMenuGestures(
            doubleClick: settings.doubleRightClick, hold: settings.holdRightClick, settings: settings.finderGestures,
            catalog: { [weak self] in self?.settings.currentMenuFile },
            route: { [weak self] url in
                guard let self, launchFinished, !terminationPending else { return }
                router?.route(url)
            })
    }

    private func settingsChanged() {
        // Parent checkboxes change dozens of entries.
        if !menuWriteScheduled {
            menuWriteScheduled = true
            Task { @MainActor in
                refreshCapabilities()
            }
        }
        let width = settings.settings.effectiveConcurrency
        if let engine = jobs?.engine { Task { await engine.setConcurrency(width) } }
        Task { await organization?.reconcileAvailableRoots() }
    }

    private func refreshCapabilities() {
        if menuWriteScheduled || currentMenuInputs != menuInputs {
            menuWriteScheduled = false
            refreshMenuFile()
        }
    }

    private func observeModelAvailability() {
        withObservationTracking {
            _ = SystemLanguageModel.default.availability
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observeModelAvailability()
                self?.refreshCapabilities()
            }
        }
    }

    private func observeAvailableUpdate() {
        withObservationTracking {
            _ = updates.availableVersion
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observeAvailableUpdate()
                self.refreshMenuFile()
                if self.updates.availableVersion == nil { self.updateWindow?.close() }
            }
        }
    }

    private func refreshMenuFile() {
        do {
            try writeMenuFile()
        } catch {
            let failure = error as NSError
            logger.error(
                "Menu file write failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
            )
        }
    }

    private func writeMenuFile() throws {
        let inputs = currentMenuInputs
        let snapshot = settings.planning
        settings.currentMenuFile = try MenuFileWriter(configuration: configuration).write(
            visibleOperations: inputs, hiddenEntries: settings.hiddenEntries, settings: snapshot,
            monitoredPaths: folders.monitoredPaths, arrangement: settings.menuArrangement,
            availableVersion: updates.availableVersion, previewOpen: settings.finderPreviewEnabled,
            newFileTemplates: settings.enabledNewFileTemplates
        )
        settings.menuPresets = snapshot.platformPresets
        menuInputs = inputs
    }

    @objc private func folderVolumesChanged(_ notification: Notification) {
        folders.refreshLocations()
        Task { await organization?.reconcileAvailableRoots() }
    }

    private var currentMenuInputs: [OperationID] {
        let aiAvailable =
            settings.settings.intelligence.aiEnabled
            && SystemLanguageModel.default.availability == .available
        return OperationID.allCases.filter { operation in
            switch operation.requirement {
            case .appleIntelligence: return aiAvailable
            case nil: return true
            }
        }
    }
}
