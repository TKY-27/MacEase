import AppKit
import Engine
import FinderSync
import MenuCatalog
import SwiftUI

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    let statusItem: NSStatusItem?
    /// Whether the menu bar should show MacEase.
    private(set) var showsItem = false
    private let jobs: JobCenter
    private let settings: SettingsStore
    private let updates: UpdateChecker
    private let finderService: FinderService?
    private let finderPreview: FinderPreviewCoordinator
    private let showProgress: () -> Void
    private let openDiagnostics: (@MainActor () -> Void)?
    private let reportIssue: (@MainActor () -> Void)?
    private let openSettings: () -> Void
    private let openUpdate: @MainActor () -> Void
    private var animationTimer: Timer?
    private var animationFrame = 0
    private var needsAttention = false
    private let colorSampling: ColorSampling
    private static let animationInterval: TimeInterval = 0.4
    private static let idleImage = "StatusIdle"
    private static let busyImages = ["StatusBusy1", "StatusBusy2", "StatusBusy3"]
    private static let reducedMotionBusyImage = "StatusBusyStatic"
    private static let attentionImage = "StatusAttention"
    private static let idleLabel = "MacEase"
    private static var busyLabel: String {
        String(localized: "MacEase, processing", comment: "Menu bar icon VoiceOver label while busy")
    }
    private static var attentionLabel: String {
        String(localized: "MacEase, needs attention", comment: "Menu bar icon VoiceOver label after a problem")
    }
    private static var updateLabel: String {
        String(localized: "MacEase, update available", comment: "Menu bar icon VoiceOver label for an update")
    }

    init(
        configuration: HostConfiguration, jobs: JobCenter, settings: SettingsStore, updates: UpdateChecker,
        finderService: FinderService? = nil, finderPreview: FinderPreviewCoordinator,
        showProgress: @escaping () -> Void,
        openUpdate: @escaping @MainActor () -> Void,
        openDiagnostics: (@MainActor () -> Void)? = nil, reportIssue: (@MainActor () -> Void)? = nil,
        confirmCopy: @escaping (String, String) -> Void, openSettings: @escaping () -> Void
    ) {
        // Test hosts never touch the menu bar.
        statusItem =
            configuration.interactive ? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) : nil
        colorSampling = ColorSampling(confirm: confirmCopy)
        self.jobs = jobs
        self.settings = settings
        self.updates = updates
        self.finderService = finderService
        self.finderPreview = finderPreview
        self.showProgress = showProgress
        self.openDiagnostics = openDiagnostics
        self.reportIssue = reportIssue
        self.openSettings = openSettings
        self.openUpdate = openUpdate
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        statusItem?.menu = menu
        show(settings.showsStatusItem)
        checkFinderExtension()
        track({ [jobs] in _ = jobs.isBusy }) { [weak self] in self?.updateImage() }
        track({ [jobs] in _ = jobs.completed }) { [weak self] in self?.batchCompleted() }
        track({ [updates] in _ = updates.availableVersion }) { [weak self] in self?.updateImage() }
        track({ [settings] in _ = settings.onboardingCompleted }) { [weak self] in self?.checkFinderExtension() }
        track({ [settings] in _ = settings.showsStatusItem }) { [weak self, settings] in
            self?.show(settings.showsStatusItem)
        }
    }

    private func show(_ visible: Bool) {
        showsItem = visible
        statusItem?.isVisible = visible
    }

    private func track(_ read: @escaping @MainActor () -> Void, onChange: @escaping @MainActor () -> Void) {
        withObservationTracking(read) { [weak self] in
            Task { @MainActor in
                onChange()
                self?.track(read, onChange: onChange)
            }
        }
    }

    private func batchCompleted() {
        needsAttention = jobs.completed.first?.hasFailures ?? false
        updateImage()
    }

    private func checkFinderExtension() {
        if settings.onboardingCompleted, !FIFinderSyncController.isExtensionEnabled { needsAttention = true }
        updateImage()
    }

    private func turnOnFinderExtension() {
        Task {
            do {
                try await FIFinderSyncController.turnOnExtension()
            } catch {
                FIFinderSyncController.showExtensionManagementInterface()
            }
            checkFinderExtension()
        }
    }

    private func updateImage() {
        if jobs.isBusy, NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            stopAnimation(showing: Self.reducedMotionBusyImage, label: Self.busyLabel)
        } else if jobs.isBusy, animationTimer == nil {
            animationFrame = 0
            setImage(Self.busyImages[animationFrame], label: Self.busyLabel)
            animationTimer = Timer.scheduledTimer(withTimeInterval: Self.animationInterval, repeats: true) {
                [weak self] _ in
                Task { @MainActor in self?.advanceAnimation() }
            }
        } else if !jobs.isBusy, updates.availableRelease != nil {
            stopAnimation(showing: Self.attentionImage, label: Self.updateLabel)
        } else if !jobs.isBusy, needsAttention {
            stopAnimation(showing: Self.attentionImage, label: Self.attentionLabel)
        } else if !jobs.isBusy {
            stopAnimation(showing: Self.idleImage, label: Self.idleLabel)
        }
    }

    private func stopAnimation(showing name: String, label: String) {
        animationTimer?.invalidate()
        animationTimer = nil
        setImage(name, label: label)
    }

    private func advanceAnimation() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            return stopAnimation(showing: Self.reducedMotionBusyImage, label: Self.busyLabel)
        }
        animationFrame = (animationFrame + 1) % Self.busyImages.count
        setImage(Self.busyImages[animationFrame], label: Self.busyLabel)
    }

    // The catalog marks these as template images.
    private func setImage(_ name: String, label: String) {
        let image = NSImage(named: name)
        image?.accessibilityDescription = label
        statusItem?.button?.image = image
    }

    func menuWillOpen(_ menu: NSMenu) {
        needsAttention = false
        updateImage()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let release = updates.availableRelease {
            let title = String(localized: "MacEase \(release.version) Is Available…", comment: "Menu bar update item")
            menu.addItem(ClosureMenuItem(title: title, handler: openUpdate))
            menu.addItem(.separator())
        }
        if settings.onboardingCompleted, !FIFinderSyncController.isExtensionEnabled {
            menu.addItem(
                ClosureMenuItem(title: String(localized: "Turn On Finder Extension", comment: "Menu bar item")) {
                    [weak self] in self?.turnOnFinderExtension()
                })
            menu.addItem(.separator())
        }
        if let finderService {
            menu.addItem(
                ClosureMenuItem(title: String(localized: "Quick Search…")) {
                    finderService.searchFinder()
                })
        }
        if jobs.hasActivity {
            menu.addItem(
                ClosureMenuItem(title: String(localized: "Show Activity", comment: "Menu bar item")) {
                    [showProgress] in showProgress()
                })
            menu.addItem(.separator())
        }
        if !jobs.active.isEmpty || !jobs.pausedExtractions.isEmpty {
            menu.addItem(
                NSMenuItem.sectionHeader(title: String(localized: "In Progress", comment: "Menu bar section title")))
            for batch in jobs.active {
                let menuItem = NSMenuItem()
                let row = ActiveBatchRow(jobs: jobs, batchID: batch.id)
                let host = NSHostingView(rootView: row)
                host.frame.size = host.fittingSize
                menuItem.view = host
                menu.addItem(menuItem)
            }
            menu.addItem(.separator())
        }
        if !jobs.completed.isEmpty {
            menu.addItem(
                NSMenuItem.sectionHeader(title: String(localized: "Results", comment: "Menu bar section title")))
            for batch in jobs.completed {
                let time = batch.date.formatted(date: .omitted, time: .shortened)
                let title = String(
                    localized: "\(batch.summary.title) · \(time)…", comment: "Completed batch result menu item")
                menu.addItem(
                    ClosureMenuItem(title: title) { [jobs] in jobs.showResult(batch) })
            }
            menu.addItem(.separator())
        }
        if settings.showsRecentOperations, !jobs.recent.isEmpty {
            menu.addItem(
                NSMenuItem.sectionHeader(title: String(localized: "Recent", comment: "Menu bar section title")))
            for record in jobs.recent {
                menu.addItem(recentItem(record))
            }
            menu.addItem(.separator())
        }
        for colorItem in colorSampling.menuItems() { menu.addItem(colorItem) }
        let preview = ClosureMenuItem(title: String(localized: "Finder Preview")) { [finderPreview] in
            finderPreview.requestFromMenuBar()
        }
        preview.state = settings.finderPreviewEnabled ? .on : .off
        menu.addItem(preview)
        menu.addItem(.separator())
        menu.addItem(
            ClosureMenuItem(title: String(localized: "Settings…", comment: "Menu bar item"), keyEquivalent: ",") {
                [openSettings] in
                openSettings()
            })
        if let openDiagnostics {
            menu.addItem(ClosureMenuItem(title: String(localized: "Diagnostics & Logs…"), handler: openDiagnostics))
        }
        if let reportIssue {
            menu.addItem(ClosureMenuItem(title: String(localized: "Report Issue…"), handler: reportIssue))
        }
        menu.addItem(
            ClosureMenuItem(title: String(localized: "Check for Updates", comment: "Menu bar item")) { [updates] in
                Task { await updates.check(force: true) }
            })
        menu.addItem(.separator())
        menu.addItem(
            ClosureMenuItem(title: String(localized: "Quit MacEase", comment: "Menu bar item"), keyEquivalent: "q") {
                NSApp.terminate(nil)
            })
    }

    private func recentItem(_ record: BatchRecord) -> NSMenuItem {
        let time = record.date.formatted(date: .omitted, time: .shortened)
        let title = "\(MenuStrings.operationName(record)) · \(time)"
        let recentMenuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        if record.undone {
            let undone = NSMenuItem(
                title: String(localized: "Undone", comment: "Recent batch state"), action: nil, keyEquivalent: "")
            undone.isEnabled = false
            submenu.addItem(undone)
        } else if jobs.canUndo(record.id) {
            submenu.addItem(
                ClosureMenuItem(title: String(localized: "Undo", comment: "Menu bar recent batch action")) { [jobs] in
                    jobs.undo(record.id)
                })
        }
        if let finderService, jobs.repeatAction(for: record.id) != nil {
            submenu.addItem(
                ClosureMenuItem(title: String(localized: "Repeat on Finder Selection…")) {
                    finderService.searchFinder(repeating: record.id)
                })
        }
        submenu.addItem(
            ClosureMenuItem(title: String(localized: "Show in Finder", comment: "Menu bar recent batch action")) {
                [jobs] in
                jobs.showOutputs(of: record.id)
            })
        recentMenuItem.submenu = submenu
        return recentMenuItem
    }

}

/// A menu item that runs a closure.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, keyEquivalent: String = "", handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func fire() {
        handler()
    }
}

private struct ActiveBatchRow: View {
    let jobs: JobCenter
    let batchID: UUID

    var body: some View {
        if let batch = jobs.active.first(where: { $0.id == batchID }) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "\(MenuStrings.operationName(batch.operation)) (\(batch.itemCount))")
                        .font(.system(size: 13))
                    if let fraction = batch.isScan ? batch.scanFraction : batch.currentFileFraction {
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                            .frame(width: 180)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .frame(width: 180)
                    }
                    Text(
                        String(
                            localized: "\(batch.completedItems) of \(batch.itemCount) completed",
                            comment: "Menu bar batch completed count")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Button(
                    batch.canPauseArchiveExtraction
                        ? String(localized: "Pause") : String(localized: "Cancel", comment: "Cancel a running batch")
                ) { jobs.cancel(batchID) }
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }
}
