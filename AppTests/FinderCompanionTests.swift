import AppKit
import Engine
import Testing

@testable import MacEase

@MainActor
struct FinderCompanionTests {
    private struct Order: Equatable {
        let window: NSWindow
        let mode: NSWindow.OrderingMode
        let anchor: CGWindowID?

        init(_ window: NSWindow, _ mode: NSWindow.OrderingMode, _ anchor: CGWindowID?) {
            self.window = window
            self.mode = mode
            self.anchor = anchor
        }
    }

    private final class Window: NSWindow {
        var minimized = false
        weak var sheetOwner: NSWindow?
        var fullScreen = false
        override var isMiniaturized: Bool { minimized || super.isMiniaturized }
        override var sheetParent: NSWindow? { sheetOwner ?? super.sheetParent }
        override var styleMask: NSWindow.StyleMask {
            get { fullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
            set { super.styleMask = newValue }
        }
    }

    @MainActor
    private final class Fixture {
        let a = Window(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let b = NSPanel(
            contentRect: .zero, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        let c = Window(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        var extra: [NSWindow] = []
        var finderIDs: [CGWindowID] = [42, 17]
        var finderQueries = 0
        var screenIDs: [CGWindowID] = []
        var finderFrontmost = true
        var hidden = false
        var offSpace = Set<NSWindow>()
        var orders: [Order] = []
        var focused: [NSWindow] = []
        var finderHandoffs = 0
        var movingAtOrder = Set<NSWindow>()
        var now: TimeInterval = 10
        var pending: [(when: TimeInterval, action: @MainActor () -> Void)] = []
        var windows: [NSWindow] { [a, b, c] + extra }

        init() {
            b.hidesOnDeactivate = false
            b.collectionBehavior = [.fullScreenAuxiliary]
            for window in windows {
                window.isReleasedWhenClosed = false
                window.setFrame(NSRect(x: -8000, y: -8000, width: 100, height: 80), display: false)
                HostConfiguration.current.present(window, activating: window !== b)
            }
        }

        func close() {
            for window in windows { window.close() }
        }

        func coordinator() -> FinderCompanionCoordinator {
            var environment = FinderCompanionCoordinator.Environment()
            environment.windows = {
                let registered = HostConfiguration.registeredCompanionWindows()
                return self.windows.reversed().filter { registered.contains($0) }
            }
            environment.windowNumbers = { self.windows.map(\.windowNumber) }
            environment.finderWindowIDs = {
                self.finderQueries += 1
                return self.finderIDs
            }
            environment.onScreenWindowIDs = { self.screenIDs }
            environment.isFinderFrontmost = { self.finderFrontmost }
            environment.focus = { self.focused.append($0) }
            environment.yieldToFinder = { self.finderHandoffs += 1 }
            environment.isHidden = { self.hidden }
            environment.isOnActiveSpace = { !self.offSpace.contains($0) }
            environment.order = { window, mode, anchor in
                self.orders.append(Order(window, mode, anchor))
                if window.collectionBehavior.contains(.moveToActiveSpace) {
                    self.movingAtOrder.insert(window)
                }
            }
            environment.uptime = { self.now }
            environment.schedule = { self.pending.append((self.now + $0, $1)) }
            return FinderCompanionCoordinator(environment: environment)
        }

        func advance(_ interval: TimeInterval = 0.02) {
            now += interval
            let ready = pending.filter { $0.when <= now }
            pending.removeAll { $0.when <= now }
            for scheduled in ready { scheduled.action() }
        }
    }

    @Test func activationAndDesktopPreserveWindowAndPanelOrder() {
        let active = NSApp.isActive
        let key = NSApp.keyWindow
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        let (a, b, c) = (fixture.a, fixture.b, fixture.c)
        #expect(fixture.windows.allSatisfy { $0.isVisible && $0.level == .belowDesktop })
        coordinator.applicationActivated(.other)
        coordinator.directLeftClickFinderWindow(17, fixture.now)
        coordinator.applicationActivated(.finder)
        fixture.advance()
        #expect(fixture.orders == [Order(a, .above, 42), Order(b, .above, 42), Order(c, .above, 42)])
        fixture.orders.removeAll()
        fixture.finderIDs = []
        coordinator.finderRevealed()
        #expect(fixture.orders == [Order(c, .above, nil), Order(b, .above, nil), Order(a, .above, nil)])
        #expect(NSApp.isActive == active)
        #expect(NSApp.keyWindow === key)
    }

    @Test func returningViaAnotherAppResumesOnlyThePreviousKeyCompanionOnce() {
        for spaceFirst in [false, true] {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            coordinator.applicationActivated(.macEase)
            if !spaceFirst { coordinator.leavingMacEase(keyWindow: fixture.c) }
            coordinator.applicationActivated(.other)
            if spaceFirst { coordinator.leavingMacEase(keyWindow: fixture.c) }
            coordinator.applicationActivated(.other)
            coordinator.directLeftClickFinderWindow(42, fixture.now)
            if spaceFirst { coordinator.revealIfFinderFrontmost() }
            coordinator.applicationActivated(.finder)
            fixture.advance()
            #expect(fixture.focused == [fixture.c])
            coordinator.revealIfFinderFrontmost()
            coordinator.applicationActivated(.other)
            coordinator.applicationActivated(.finder)
            fixture.advance()
            #expect(fixture.focused == [fixture.c])
        }
    }

    @Test func newIntentOrAnUnavailableWindowCancelsFocusRestoration() {
        enum Interruption: CaseIterable {
            case direct, context, anotherClick, request, switched, closed, minimized, hidden, activity
        }
        for interruption in Interruption.allCases {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            coordinator.applicationActivated(.macEase)
            if interruption == .activity {
                HostConfiguration.current.present(fixture.a, activating: false, followsFinder: false)
            }
            coordinator.leavingMacEase(keyWindow: fixture.a)
            if interruption != .direct { coordinator.applicationActivated(.other) }
            coordinator.applicationActivated(.finder)
            fixture.advance(0.01)
            switch interruption {
            case .direct, .activity: break
            case .context: coordinator.suppressCompanionSurface(fixture.now)
            case .anotherClick: coordinator.directLeftClickFinderWindow(17, fixture.now)
            case .request: coordinator.windowRequested(Notification(name: HostConfiguration.willPresentWindow))
            case .switched: fixture.finderFrontmost = false
            case .closed: fixture.a.close()
            case .minimized: fixture.a.minimized = true
            case .hidden: fixture.hidden = true
            }
            fixture.advance()
            #expect(fixture.focused.isEmpty, "\(interruption)")
            if interruption == .switched { #expect(fixture.orders.isEmpty) }
        }
    }

    @Test func delayedContextClickReversesRestorationWithoutResumingAgain() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        coordinator.applicationActivated(.macEase)
        coordinator.applicationActivated(.other)
        coordinator.leavingMacEase(keyWindow: fixture.c)
        let timestamp = fixture.now
        coordinator.applicationActivated(.finder)
        fixture.advance(0.05)
        #expect(fixture.focused == [fixture.c])
        fixture.orders.removeAll()
        coordinator.suppressCompanionSurface(timestamp)
        #expect(fixture.orders == fixture.windows.reversed().map { Order($0, .below, 42) })
        #expect(fixture.finderHandoffs == 0)
        coordinator.applicationActivated(.other, awaitingActivation: true)
        coordinator.applicationActivated(.macEase)
        coordinator.becameActive(Notification(name: NSApplication.didBecomeActiveNotification))
        #expect(fixture.finderHandoffs == 1)
        fixture.orders.removeAll()
        coordinator.applicationActivated(.finder)
        coordinator.leavingMacEase(keyWindow: fixture.c)
        fixture.advance()
        #expect(fixture.orders.isEmpty)
        coordinator.applicationActivated(.other)
        coordinator.applicationActivated(.finder)
        fixture.advance()
        #expect(fixture.focused == [fixture.c])
    }

    @Test func focusHandoffNeverOverridesANewerRequest() {
        enum Intent: CaseIterable { case explicit, switched, expired, ordinary }
        for intent in Intent.allCases {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            coordinator.applicationActivated(.macEase)
            coordinator.leavingMacEase(keyWindow: fixture.c)
            coordinator.applicationActivated(.other)
            coordinator.applicationActivated(.finder)
            let timestamp = fixture.now
            fixture.advance()
            #expect(fixture.focused == [fixture.c])
            if intent != .ordinary { coordinator.suppressCompanionSurface(timestamp) }
            switch intent {
            case .explicit: coordinator.windowRequested(Notification(name: HostConfiguration.willPresentWindow))
            case .switched: coordinator.applicationActivated(.other)
            case .expired: fixture.advance(1)
            case .ordinary: break
            }
            coordinator.becameActive(Notification(name: NSApplication.didBecomeActiveNotification))
            #expect(fixture.finderHandoffs == 0, "\(intent)")
        }
    }

    @Test func clickedFinderWindowCanAppearAfterTheFirstSpaceSnapshot() {
        for lateClick in [false, true] {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            coordinator.applicationActivated(.macEase)
            fixture.finderIDs = [42]
            let clickedAt = fixture.now
            if !lateClick { coordinator.directLeftClickFinderWindow(17, clickedAt) }
            coordinator.applicationActivated(.finder)
            fixture.advance()
            if lateClick { coordinator.directLeftClickFinderWindow(17, clickedAt) }
            fixture.orders.removeAll()
            fixture.finderIDs = [17, 42]
            if lateClick { coordinator.pollActiveFinderWindows() } else { coordinator.revealIfFinderFrontmost() }
            fixture.advance(0.25)
            coordinator.pollActiveFinderWindows()
            #expect(fixture.orders == fixture.windows.reversed().map { Order($0, .below, 17) })
        }
    }

    @Test func migrationWaitsForArrivalAndPreservesExistingFlags() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        let (a, b, c) = (fixture.a, fixture.b, fixture.c)
        fixture.offSpace = [a, b, c]
        a.collectionBehavior = [.fullScreenAuxiliary]
        b.collectionBehavior = [.moveToActiveSpace]
        c.collectionBehavior = [.canJoinAllSpaces]
        coordinator.finderRevealed()
        #expect(fixture.movingAtOrder == Set<NSWindow>([a, b]))
        #expect(a.collectionBehavior.contains(.moveToActiveSpace))
        fixture.advance()
        #expect(a.collectionBehavior.contains(.moveToActiveSpace))
        a.collectionBehavior.insert(.ignoresCycle)
        fixture.orders.removeAll()
        fixture.offSpace.subtract([a, b])
        fixture.advance(0.04)
        #expect(fixture.orders == [Order(a, .above, 42), Order(b, .above, 42)])
        #expect(a.collectionBehavior == [.fullScreenAuxiliary, .ignoresCycle])
        #expect(b.collectionBehavior == [.moveToActiveSpace])
        #expect(c.collectionBehavior == [.canJoinAllSpaces])
        #expect(fixture.pending.isEmpty)
    }

    @Test func explicitWindowRequestCancelsPendingActivationAndSpaceRetry() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        coordinator.applicationActivated(.finder)
        coordinator.windowRequested(Notification(name: HostConfiguration.willPresentWindow))
        fixture.advance()
        #expect(fixture.orders.isEmpty)
        fixture.offSpace = [fixture.a]
        coordinator.finderRevealed()
        #expect(fixture.a.collectionBehavior.contains(.moveToActiveSpace))
        coordinator.windowRequested(Notification(name: HostConfiguration.willPresentWindow))
        fixture.offSpace.removeAll()
        fixture.orders.removeAll()
        fixture.advance(0.04)
        #expect(!fixture.a.collectionBehavior.contains(.moveToActiveSpace))
        #expect(fixture.orders.isEmpty)
    }

    @Test func earlierSpaceSwitchCannotExpireLaterMigration() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        fixture.offSpace = [fixture.a]
        coordinator.finderRevealed()
        fixture.advance(1.9)
        coordinator.finderRevealed()
        fixture.advance(0.15)
        #expect(fixture.a.collectionBehavior.contains(.moveToActiveSpace))
        coordinator.stop()
        #expect(!fixture.a.collectionBehavior.contains(.moveToActiveSpace))
        fixture.advance(0.16)
        #expect(fixture.pending.isEmpty)
    }

    @Test func slowSpaceMigrationReordersOnArrivalAndExpiresAtTwoSeconds() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        fixture.offSpace = [fixture.a, fixture.b]
        coordinator.finderRevealed()
        fixture.orders.removeAll()
        fixture.advance(0.3)
        #expect(fixture.a.collectionBehavior.contains(.moveToActiveSpace))
        #expect(fixture.orders.isEmpty)
        fixture.offSpace.remove(fixture.a)
        fixture.advance(0.15)
        #expect(!fixture.a.collectionBehavior.contains(.moveToActiveSpace))
        #expect(fixture.orders == [Order(fixture.a, .above, 42)])
        #expect(fixture.b.collectionBehavior.contains(.moveToActiveSpace))
        fixture.advance(1.6)
        #expect(!fixture.b.collectionBehavior.contains(.moveToActiveSpace))
        #expect(fixture.orders == [Order(fixture.a, .above, 42)])
        #expect(fixture.pending.isEmpty)
    }

    @Test func returningToFinderSurvivesLateFocusAndExcludesActivity() {
        let fixture = Fixture()
        defer { fixture.close() }
        HostConfiguration.current.present(fixture.b, activating: false, followsFinder: false)
        let coordinator = fixture.coordinator()
        coordinator.applicationActivated(.other)
        coordinator.applicationActivated(.finder)
        fixture.advance()
        let companions = [fixture.a, fixture.c]
        #expect(fixture.orders == companions.map { Order($0, .above, 42) })
        fixture.orders.removeAll()
        fixture.finderIDs = [17, 42]
        coordinator.finderWindowFocused(17)
        #expect(fixture.orders == companions.map { Order($0, .above, 17) })
        fixture.orders.removeAll()
        coordinator.finderWindowFocused(42)
        #expect(fixture.orders.isEmpty)
    }

    @Test func directClickOnExistingWindowWinsBeforeOrAfterActivationRepairs() {
        for delay in [0.0, 0.05, 0.25] {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            coordinator.applicationActivated(.other)
            coordinator.applicationActivated(.finder)
            fixture.advance()
            let clicked = fixture.now
            fixture.finderIDs = [17, 42]
            fixture.screenIDs = [17] + fixture.windows.map { CGWindowID($0.windowNumber) }
            coordinator.finderWindowFocused(17)
            fixture.advance(delay)
            coordinator.pollActiveFinderWindows()
            fixture.orders.removeAll()
            coordinator.directLeftClickFinderWindow(17, clicked)
            fixture.advance(0.05)
            fixture.advance(0.2)
            coordinator.pollActiveFinderWindows()
            #expect(fixture.orders == fixture.windows.reversed().map { Order($0, .below, 17) })
        }
    }

    @Test func clickingTheFrontWindowWinsDuringActivationAndSpaceArrival() {
        for (delay, migrating) in [(0.01, false), (0.03, false), (0.75, true)] {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            if migrating { fixture.offSpace = [fixture.a] }
            coordinator.applicationActivated(.other)
            coordinator.applicationActivated(.finder)
            if delay > 0.02 {
                fixture.advance()
                fixture.advance(delay - 0.02)
            } else {
                fixture.advance(delay)
            }
            fixture.orders.removeAll()
            fixture.screenIDs = [42] + fixture.windows.map { CGWindowID($0.windowNumber) }
            coordinator.directLeftClickFinderWindow(42, fixture.now)
            fixture.advance(0.02)
            #expect(fixture.orders == fixture.windows.reversed().map { Order($0, .below, 42) })
            fixture.orders.removeAll()
            fixture.offSpace.removeAll()
            fixture.advance(0.25)
            coordinator.pollActiveFinderWindows()
            #expect(fixture.orders == (migrating ? [Order(fixture.a, .below, 42)] : []))
            #expect(fixture.pending.isEmpty)
            #expect(!fixture.a.collectionBehavior.contains(.moveToActiveSpace))
        }
    }

    @Test func activationRepairsLateReorderingOnlyOnce() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        coordinator.applicationActivated(.finder)
        fixture.advance()
        fixture.advance(0.04)
        fixture.orders.removeAll()
        fixture.screenIDs = [42] + fixture.windows.map { CGWindowID($0.windowNumber) }
        fixture.advance(0.2)
        coordinator.pollActiveFinderWindows()
        #expect(fixture.orders == fixture.windows.map { Order($0, .above, 42) })
        fixture.orders.removeAll()
        coordinator.pollActiveFinderWindows()
        #expect(fixture.orders.isEmpty)
    }

    @Test func lateFocusRetainsTheOriginalActivationRepairDeadline() {
        for elapsed in [0.25, 0.55] {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            coordinator.applicationActivated(.finder)
            fixture.advance()
            fixture.advance(0.15)
            fixture.finderIDs = [17, 42]
            coordinator.finderWindowFocused(17)
            fixture.advance(0.05)
            fixture.orders.removeAll()
            fixture.screenIDs = [17] + fixture.windows.map { CGWindowID($0.windowNumber) }
            fixture.advance(elapsed - 0.2)
            coordinator.pollActiveFinderWindows()
            #expect(fixture.orders == (elapsed < 0.5 ? fixture.windows.map { Order($0, .above, 17) } : []))
        }
    }

    @Test func retriesOnlyWindowsBehindNewFinderWindowOnce() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        coordinator.applicationActivated(.finder)
        fixture.advance()
        fixture.orders.removeAll()
        fixture.finderIDs = [80, 42, 17]
        coordinator.pollActiveFinderWindows()
        let (a, b, c) = (fixture.a, fixture.b, fixture.c)
        fixture.screenIDs = [CGWindowID(a.windowNumber), CGWindowID(b.windowNumber), 80, CGWindowID(c.windowNumber)]
        fixture.advance(0.04)
        fixture.advance(0.04)
        #expect(
            fixture.orders == [Order(a, .above, 80), Order(b, .above, 80), Order(c, .above, 80), Order(c, .above, 80)])
        #expect(fixture.pending.isEmpty)
    }

    @Test func migrationFinishesBelowAfterLateClickSupersedesReveal() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        fixture.offSpace = [fixture.a]
        coordinator.applicationActivated(.macEase)
        let timestamp = fixture.now
        coordinator.applicationActivated(.finder)
        fixture.advance()
        coordinator.directLeftClickFinderWindow(42, timestamp)
        fixture.orders.removeAll()
        fixture.screenIDs = [42, CGWindowID(fixture.a.windowNumber)]
        fixture.offSpace.remove(fixture.a)
        fixture.advance(0.45)
        #expect(fixture.orders == [Order(fixture.a, .below, 42)])
        #expect(!fixture.a.collectionBehavior.contains(.moveToActiveSpace))
        #expect(fixture.pending.isEmpty)
    }

    @Test func lateMigrationUsesTheNearestSettledCompanionWithoutMovingOtherWindows() {
        for clicked in [false, true] {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            let (a, b, c) = (fixture.a, fixture.b, fixture.c)
            c.orderOut(nil)
            let delayed = clicked ? b : a
            let settled = CGWindowID(clicked ? a.windowNumber : b.windowNumber)
            fixture.offSpace = [delayed]
            coordinator.applicationActivated(.macEase)
            if clicked { coordinator.directLeftClickFinderWindow(42, fixture.now) }
            coordinator.applicationActivated(.finder)
            fixture.advance()
            fixture.orders.removeAll()
            fixture.advance(0.04)
            HostConfiguration.current.present(c)
            fixture.offSpace.remove(delayed)
            let unrelated = CGWindowID(c.windowNumber)
            fixture.screenIDs = clicked ? [42, unrelated, settled] : [settled, unrelated, 42]
            fixture.advance(0.04)
            #expect(fixture.orders == [Order(delayed, clicked ? .below : .above, settled)])
            #expect(!delayed.collectionBehavior.contains(.moveToActiveSpace))
            #expect(fixture.pending.isEmpty)
        }
    }

    @Test func lateClickFromAnotherAppDoesNotOverrideActivationOrBlockANewTarget() {
        for target: CGWindowID in [42, 17] {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            let (a, b, c) = (fixture.a, fixture.b, fixture.c)
            coordinator.applicationActivated(.other)
            let timestamp = fixture.now
            coordinator.applicationActivated(.finder)
            fixture.advance(0.03)
            coordinator.directLeftClickFinderWindow(target, timestamp)
            #expect(fixture.orders == [Order(a, .above, 42), Order(b, .above, 42), Order(c, .above, 42)])
            fixture.orders.removeAll()
            fixture.finderIDs = [17, 42]
            coordinator.directLeftClickFinderWindow(17, fixture.now)
            #expect(fixture.orders == [Order(c, .below, 17), Order(b, .below, 17), Order(a, .below, 17)])
            fixture.orders.removeAll()
            coordinator.finderWindowFocused(17)
            coordinator.revealIfFinderFrontmost()
            #expect(fixture.orders.isEmpty)
        }
    }

    @Test func spaceAndActivationNotificationsPreserveTheDirectClickInEitherOrder() {
        for spaceFirst in [false, true] {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            coordinator.applicationActivated(.macEase)
            coordinator.directLeftClickFinderWindow(17, fixture.now)
            if spaceFirst { coordinator.revealIfFinderFrontmost() }
            coordinator.applicationActivated(.finder)
            if !spaceFirst { coordinator.revealIfFinderFrontmost() }
            fixture.advance()
            #expect(
                fixture.orders == [
                    Order(fixture.c, .below, 17), Order(fixture.b, .below, 17), Order(fixture.a, .below, 17),
                ])
        }
    }

    @Test func lateSpaceNotificationCannotUndoADirectClickOrExtendItsDeadline() {
        for lateClick in [false, true] {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            coordinator.applicationActivated(.macEase)
            let clicked = fixture.now
            if !lateClick { coordinator.directLeftClickFinderWindow(17, clicked) }
            coordinator.applicationActivated(.finder)
            fixture.advance()
            if lateClick {
                fixture.orders.removeAll()
                coordinator.directLeftClickFinderWindow(17, clicked)
            }
            #expect(fixture.orders == fixture.windows.reversed().map { Order($0, .below, 17) })
            fixture.orders.removeAll()
            fixture.advance(0.3)
            coordinator.pollActiveFinderWindows()
            coordinator.revealIfFinderFrontmost()
            fixture.finderIDs = [17, 42]
            coordinator.revealIfFinderFrontmost()
            coordinator.pollActiveFinderWindows()
            #expect(fixture.orders.isEmpty)
            fixture.advance(0.3)
            coordinator.revealIfFinderFrontmost()
            #expect(fixture.orders == fixture.windows.map { Order($0, .above, 17) })
        }
    }

    @Test func clickBeforeWindowOrderChangesSurvivesStaleFocusNotifications() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        coordinator.applicationActivated(.other)
        coordinator.applicationActivated(.finder)
        fixture.advance()
        fixture.orders.removeAll()
        coordinator.directLeftClickFinderWindow(17, fixture.now)
        coordinator.finderWindowFocused(42)
        coordinator.pollActiveFinderWindows()
        fixture.finderIDs = [17, 42]
        coordinator.revealIfFinderFrontmost()
        #expect(fixture.orders == fixture.windows.reversed().map { Order($0, .below, 17) })
    }

    @Test func switchingToANewFinderWindowAfterADirectClickStillSurfacesCompanions() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        coordinator.applicationActivated(.macEase)
        coordinator.directLeftClickFinderWindow(42, fixture.now)
        coordinator.applicationActivated(.finder)
        fixture.advance()
        fixture.orders.removeAll()
        fixture.finderIDs = [80, 42, 17]
        coordinator.revealIfFinderFrontmost()
        #expect(fixture.orders == fixture.windows.map { Order($0, .above, 80) })
    }

    @Test func lateDirectAndContextClicksReverseActivationOrder() {
        for contextClick in [false, true] {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            let (a, b, c) = (fixture.a, fixture.b, fixture.c)
            coordinator.applicationActivated(contextClick ? .other : .macEase)
            let timestamp = fixture.now
            coordinator.applicationActivated(.finder)
            fixture.advance()
            fixture.advance(0.04)
            #expect(fixture.orders == [Order(a, .above, 42), Order(b, .above, 42), Order(c, .above, 42)])
            fixture.orders.removeAll()
            if contextClick {
                coordinator.suppressCompanionSurface(timestamp)
                coordinator.suppressCompanionSurface(timestamp)
            } else {
                coordinator.directLeftClickFinderWindow(42, timestamp)
            }
            fixture.advance(0.1)
            #expect(fixture.orders == [Order(c, .below, 42), Order(b, .below, 42), Order(a, .below, 42)])
        }
    }

    @Test func leavingFinderEndsContextClickSuppression() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        coordinator.suppressCompanionSurface(fixture.now)
        coordinator.applicationActivated(.finder)
        fixture.advance()
        #expect(fixture.orders.isEmpty)
        coordinator.applicationActivated(.other)
        coordinator.applicationActivated(.finder)
        fixture.advance()
        #expect(fixture.orders == fixture.windows.map { Order($0, .above, 42) })
    }

    @Test func lateContextClickCancelsPendingFocusRetry() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        coordinator.applicationActivated(.finder)
        fixture.advance()
        fixture.finderIDs = [80, 42, 17]
        coordinator.finderWindowFocused(80)
        fixture.orders.removeAll()
        fixture.screenIDs = [80, CGWindowID(fixture.a.windowNumber)]
        coordinator.suppressCompanionSurface(fixture.now)
        fixture.advance(0.05)
        #expect(
            fixture.orders == [
                Order(fixture.c, .below, 80), Order(fixture.b, .below, 80), Order(fixture.a, .below, 80),
            ])
    }

    @Test func idlePollingSkipsWindowServerUntilACompanionIsVisible() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        coordinator.applicationActivated(.finder)
        fixture.advance()
        fixture.orders.removeAll()
        for window in fixture.windows { window.orderOut(nil) }
        let previous = fixture.finderQueries
        coordinator.pollActiveFinderWindows()
        HostConfiguration.current.present(fixture.a)
        fixture.hidden = true
        coordinator.pollActiveFinderWindows()
        #expect(fixture.finderQueries == previous)
        fixture.hidden = false
        fixture.finderIDs = [80, 42, 17]
        coordinator.pollActiveFinderWindows()
        #expect(fixture.orders == [Order(fixture.a, .above, 80)])
    }

    @Test func pollingWithoutPreviewDistinguishesNewAndExistingWindows() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        let (a, b, c) = (fixture.a, fixture.b, fixture.c)
        coordinator.applicationActivated(.finder)
        fixture.advance()
        fixture.orders.removeAll()
        fixture.finderIDs = [80, 42, 17]
        coordinator.pollActiveFinderWindows()
        coordinator.pollActiveFinderWindows()
        coordinator.finderWindowFocused(80)
        #expect(fixture.orders == [Order(a, .above, 80), Order(b, .above, 80), Order(c, .above, 80)])
        fixture.orders.removeAll()
        fixture.finderIDs = [17, 80, 42]
        coordinator.pollActiveFinderWindows()
        #expect(fixture.orders == [Order(c, .below, 17), Order(b, .below, 17), Order(a, .below, 17)])
        fixture.screenIDs = [17] + fixture.windows.map { CGWindowID($0.windowNumber) }
        fixture.advance(0.25)
        coordinator.pollActiveFinderWindows()
        #expect(fixture.orders.count == 3)
        coordinator.applicationActivated(.other)
        fixture.finderIDs = [99]
        coordinator.pollActiveFinderWindows()
        #expect(fixture.orders.count == 3)
    }

    @Test func closingLastFinderWindowForgetsEvenReusedWindowNumbers() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        fixture.finderIDs = [42]
        coordinator.applicationActivated(.finder)
        fixture.advance()
        for next: CGWindowID in [80, 80] {
            fixture.orders.removeAll()
            fixture.finderIDs = []
            coordinator.pollActiveFinderWindows()
            #expect(fixture.orders.isEmpty)
            fixture.finderIDs = [next]
            coordinator.pollActiveFinderWindows()
            #expect(
                fixture.orders == [
                    Order(fixture.a, .above, next), Order(fixture.b, .above, next), Order(fixture.c, .above, next),
                ])
        }
    }

    @Test func showAllWhileSafariFrontmostLeavesFinderInBackground() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        coordinator.applicationActivated(.other)
        fixture.finderFrontmost = false
        coordinator.revealIfFinderFrontmost()
        coordinator.pollActiveFinderWindows()
        #expect(fixture.orders.isEmpty)
        fixture.finderFrontmost = true
        coordinator.revealIfFinderFrontmost()
        #expect(fixture.orders.count == 3)
    }

    @Test func rightAndControlClicksSuppressBeforeActivatingFinder() throws {
        for control in [false, true] {
            let fixture = Fixture()
            defer { fixture.close() }
            let coordinator = fixture.coordinator()
            let monitor = FinderContextClickMonitor()
            let event = try #require(
                CGEvent(
                    mouseEventSource: nil, mouseType: control ? .leftMouseDown : .rightMouseDown,
                    mouseCursorPosition: .zero, mouseButton: control ? .left : .right))
            event.timestamp = 10_000_000_000
            event.flags = control ? .maskControl : []
            var activated = false
            var suppressions: [TimeInterval] = []
            monitor.onSuppressCompanionSurface = { timestamp in
                suppressions.append(timestamp)
                coordinator.suppressCompanionSurface(timestamp)
            }
            monitor.onDirectLeftClickFinderWindow = { _, _ in Issue.record("Unexpected direct click") }
            coordinator.applicationActivated(.macEase)
            monitor.receivedTap(.init(event))
            #expect(suppressions == [10])
            monitor.focusFinder(
                .init(event), windowID: 42, record: [kCGWindowOwnerPID as String: 7, kCGWindowLayer as String: 0],
                finderPID: 7, panelIsKey: false, uptime: fixture.now
            ) {
                #expect(suppressions == [10, 10])
                activated = true
                coordinator.applicationActivated(.finder)
                fixture.advance()
                return true
            }
            #expect(activated)
            coordinator.finderWindowFocused(17)
            fixture.now = 10.6
            coordinator.finderRevealed()
            #expect(fixture.orders.isEmpty)
            fixture.advance()
            coordinator.finderRevealed()
            #expect(fixture.orders.count == 3)
        }
    }

    @Test func onlyDirectFinderClicksFromMacEaseKeepTheClickedWindowAbove() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        let (a, b, c) = (fixture.a, fixture.b, fixture.c)
        let monitor = FinderContextClickMonitor()
        monitor.onDirectLeftClickFinderWindow = coordinator.directLeftClickFinderWindow
        let event = try #require(
            CGEvent(
                mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
        event.timestamp = 10_000_000_000
        event.flags = []
        coordinator.applicationActivated(.macEase)
        coordinator.applicationActivated(.finder)
        monitor.focusFinder(
            .init(event), windowID: 17, record: [kCGWindowOwnerPID as String: 7, kCGWindowLayer as String: 0],
            finderPID: 7, panelIsKey: false, uptime: fixture.now
        ) {
            Issue.record("Ordinary clicks need no focus handoff")
            return false
        }
        fixture.advance()
        #expect(fixture.orders == [Order(c, .below, 17), Order(b, .below, 17), Order(a, .below, 17)])
        let indirect: [(CGWindowID, TimeInterval)?] = [nil, (17, 9), (99, 10)]
        for click in indirect {
            fixture.orders.removeAll()
            coordinator.applicationActivated(.macEase)
            if let click { coordinator.directLeftClickFinderWindow(click.0, click.1) }
            coordinator.applicationActivated(.finder)
            fixture.advance()
            #expect(fixture.orders == [Order(a, .above, 42), Order(b, .above, 42), Order(c, .above, 42)])
        }
    }

    @Test func focusDistinguishesNewAndExistingWindowsAndIgnoresEchoes() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        let (a, b, c) = (fixture.a, fixture.b, fixture.c)
        coordinator.applicationActivated(.finder)
        coordinator.finderWindowFocused(42)
        fixture.advance()
        fixture.orders.removeAll()
        coordinator.finderWindowFocused(42)
        fixture.finderIDs = [80, 42, 17]
        coordinator.finderWindowFocused(80)
        coordinator.finderWindowFocused(80)
        #expect(fixture.orders == [Order(a, .above, 80), Order(b, .above, 80), Order(c, .above, 80)])
        fixture.orders.removeAll()
        fixture.finderIDs = [17, 80, 42]
        coordinator.directLeftClickFinderWindow(17, fixture.now)
        #expect(fixture.orders == [Order(c, .below, 17), Order(b, .below, 17), Order(a, .below, 17)])
        coordinator.finderWindowFocused(17)
        #expect(fixture.orders == [Order(c, .below, 17), Order(b, .below, 17), Order(a, .below, 17)])
        fixture.orders.removeAll()
        coordinator.applicationActivated(.finder)
        coordinator.applicationActivated(.other)
        fixture.advance()
        coordinator.finderWindowFocused(80)
        #expect(fixture.orders.isEmpty)
    }

    @Test func excludesHiddenMinimizedClosedChildSheetFullScreenAndFinderAccessories() {
        let fixture = Fixture()
        defer { fixture.close() }
        let coordinator = fixture.coordinator()
        let preview = FinderPreviewPanel(content: NSView(), docked: false)
        let storage = FinderStorageBarPanel(content: NSView())
        storage.collectionBehavior = []
        storage.setFrame(NSRect(x: -8000, y: -8000, width: 100, height: 30), display: false)
        fixture.extra = [preview, storage]
        for panel in fixture.extra { HostConfiguration.current.present(panel, activating: false) }
        fixture.hidden = true
        coordinator.finderRevealed()
        #expect(fixture.orders.isEmpty)
        fixture.hidden = false
        fixture.a.minimized = true
        fixture.b.orderOut(nil)
        fixture.c.sheetOwner = fixture.a
        #expect(preview.isVisible && storage.isVisible && fixture.a.isVisible && fixture.c.isVisible)
        coordinator.finderRevealed()
        #expect(fixture.orders.isEmpty)
        fixture.a.minimized = false
        fixture.c.sheetOwner = nil
        fixture.a.addChildWindow(fixture.c, ordered: .above)
        defer { fixture.a.removeChildWindow(fixture.c) }
        coordinator.finderRevealed()
        #expect(fixture.orders == [Order(fixture.a, .above, 42)])
        fixture.a.fullScreen = true
        defer { fixture.a.fullScreen = false }
        coordinator.finderRevealed()
        #expect(fixture.orders.count == 1)
        #expect(!fixture.b.isVisible)
    }

    @Test func organizeFilesUsesTheNoninteractiveHostRegistry() async throws {
        try #require(!HostConfiguration.current.interactive)
        let support = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let domain = support.appending(path: "defaults").path
        defer {
            UserDefaults.standard.removePersistentDomain(forName: domain)
            do { try FileManager.default.removeItem(at: support) } catch { Issue.record(error) }
        }
        let settings = SettingsStore(defaults: try #require(UserDefaults(suiteName: domain)))
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        let controller = OrganizationController(jobs: jobs, store: settings, supportDirectory: support)
        await controller.start()
        defer { controller.stop() }
        let before = Set(HostConfiguration.registeredCompanionWindows())
        let active = NSApp.isActive
        let key = NSApp.keyWindow
        controller.open()
        let panel = try #require(HostConfiguration.registeredCompanionWindows().first { !before.contains($0) })
        defer {
            panel.contentViewController = nil
            panel.close()
        }
        #expect(panel.isVisible && panel.level == .belowDesktop)
        #expect(NSApp.isActive == active)
        #expect(NSApp.keyWindow === key)
    }

    @Test func idlePollsOnlyReportTargetTransitionsAfterStartup() {
        let tracker = FinderWindowTracker()
        var reports: [CGWindowID?] = []
        tracker.changed = { [weak tracker] in reports.append(tracker?.target?.id) }
        tracker.updateTarget(nil, initial: true)
        tracker.updateTarget(nil)
        tracker.updateTarget(nil)
        #expect(reports == [nil])
        let target = FinderWindowTracker.Target(id: 7, frame: .zero, screen: .zero, visible: true)
        tracker.updateTarget(target)
        tracker.updateTarget(target)
        tracker.updateTarget(.init(id: 7, frame: .zero, screen: .zero, visible: false))
        tracker.updateTarget(nil)
        tracker.updateTarget(nil)
        #expect(reports == [nil, 7, 7, nil])
    }
}
