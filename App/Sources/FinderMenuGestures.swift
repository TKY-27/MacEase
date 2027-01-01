import AppKit
import ApplicationServices
import MenuCatalog
import os

@MainActor
final class FinderMenuGestures {
    nonisolated static let replayTag: Int64 = 0x4D45_4745_5354

    struct Target {
        let hit: FinderWindowTracker.FileHit
        let selection: FinderSelectionReader.Selection
        var desktop = false

        func matches(
            _ hit: FinderWindowTracker.FileHit?, _ current: FinderSelectionReader.Selection, desktop: Bool = false
        ) -> Bool {
            self.desktop == desktop && self.hit == hit && selection.matchesFiles(in: current)
        }
    }

    final class Press {
        enum Phase { case firstDown, waitingForSecond, secondDown, doubleClicked }

        let click: FinderContextClickMonitor.Click
        let trigger: FinderMenuTrigger
        private(set) var events: [CGEvent]
        private(set) var phase = Phase.firstDown
        var menu: FinderQuickMenu?
        var wheel: FinderRadialMenu?
        var holdElapsed = false

        func expirationDelay(doubleInterval: TimeInterval) -> TimeInterval {
            phase == .waitingForSecond ? doubleInterval : 2
        }

        init(_ down: CGEvent, trigger: FinderMenuTrigger) {
            click = .init(down)
            self.trigger = trigger
            events = [down]
        }

        private func nearOrigin(_ point: CGPoint) -> Bool {
            hypot(point.x - click.point.x, point.y - click.point.y) <= 6
        }

        func matchesInput(_ event: CGEvent) -> Bool {
            let target = event.getIntegerValueField(.eventTargetUnixProcessID)
            return event.getIntegerValueField(.eventSourceUserData) == 0
                && event.getIntegerValueField(.eventSourceUnixProcessID)
                    == events[0].getIntegerValueField(.eventSourceUnixProcessID)
                && (target == 0 || click.targetPID == 0 || target == click.targetPID)
                && FinderMenuTrigger(flags: event.flags) == trigger
        }

        func replayEvents(before next: CGEventType?, rightButtonHeld: Bool) -> ArraySlice<CGEvent> {
            // A previous tap may swallow mouse-up.
            if next == .rightMouseUp || (rightButtonHeld && next != .rightMouseDown) {
                return events[...]
            }
            guard let end = events.lastIndex(where: { $0.type == .rightMouseUp }) else { return [] }
            return events[...end]
        }

        func accept(_ event: CGEvent, interval: TimeInterval) -> Bool {
            guard matchesInput(event), let last = events.last, event.timestamp >= last.timestamp,
                nearOrigin(event.location), let copy = event.copy()
            else { return false }
            switch (phase, event.type) {
            case (.firstDown, .rightMouseUp): phase = .waitingForSecond
            case (.waitingForSecond, .rightMouseDown):
                let second = FinderContextClickMonitor.Click(event)
                guard second.windowNumber == click.windowNumber,
                    Double(event.timestamp - last.timestamp) / 1e9 <= interval
                else { return false }
                phase = .secondDown
            case (.secondDown, .rightMouseUp): phase = .doubleClicked
            case (.firstDown, .rightMouseDragged), (.secondDown, .rightMouseDragged): break
            default: return false
            }
            events.append(copy)
            return true
        }
    }

    private let doubleClick: FinderMenuTrigger
    private let hold: FinderMenuTrigger
    private let settings: FinderGestureSettings
    private let catalog: () -> MenuFile?
    private let route: (URL) -> Void
    private let reader = FinderSelectionReader()
    private var tap: CFMachPort?
    private var finder: NSRunningApplication?
    private var press: Press?
    private var radialMenu: FinderRadialMenu?
    private var showingMenu = false
    private var revision = 0

    var isMonitoring: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    init(
        doubleClick: FinderMenuTrigger, hold: FinderMenuTrigger, settings: FinderGestureSettings,
        catalog: @escaping () -> MenuFile?,
        route: @escaping (URL) -> Void
    ) {
        self.doubleClick = doubleClick
        self.hold = hold
        self.settings = settings
        self.catalog = catalog
        self.route = route
    }

    isolated deinit { stop() }

    func start(_ finder: NSRunningApplication) {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { return stop() }
        if let tap {
            if !isMonitoring { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        let mask = [
            CGEventType.rightMouseDown, .rightMouseDragged, .rightMouseUp, .leftMouseDown, .otherMouseDown,
            .scrollWheel,
        ].reduce(CGEventMask(0)) {
            $0 | (1 << $1.rawValue)
        }
        guard
            let port = CGEvent.tapCreateForPid(
                pid: finder.processIdentifier, place: .tailAppendEventTap, options: .defaultTap,
                eventsOfInterest: mask,
                callback: { proxy, type, event, context in
                    guard let context else { return Unmanaged.passUnretained(event) }
                    let gestures = Unmanaged<FinderMenuGestures>.fromOpaque(context).takeUnretainedValue()
                    let consumed = MainActor.assumeIsolated { gestures.receive(event, type: type, proxy: proxy) }
                    return consumed ? nil : Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        else {
            Logger(category: "finder-gestures").error("Could not monitor Finder right-clicks")
            return
        }
        self.finder = finder
        tap = port
        if hold != .off, radialMenu == nil { radialMenu = FinderRadialMenu() }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func stop() {
        revision &+= 1
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        finish()
        radialMenu?.close()
        radialMenu = nil
        finder = nil
    }

    func cancel() {
        revision &+= 1
        finish(replay: false)
    }

    private func receive(_ event: CGEvent, type: CGEventType, proxy: CGEventTapProxy) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            finish()
            if type == .tapDisabledByTimeout, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard !showingMenu, event.getIntegerValueField(.eventSourceUserData) != Self.replayTag else { return false }
        if type == .rightMouseDown, event.getIntegerValueField(.eventSourceUserData) != 0 {
            finish(proxy: proxy, before: type)
            return false
        }
        guard let finder, finder.isActive, !finder.isTerminated else {
            cancel()
            return false
        }
        if let press {
            if let wheel = press.wheel, wheel.isOpen, type == .rightMouseDragged || type == .rightMouseUp {
                guard press.matchesInput(event) else {
                    cancel()
                    return false
                }
                let previous = wheel.highlighted
                wheel.move(to: event.location)
                if type == .rightMouseUp {
                    let chosen = previous == wheel.highlighted ? wheel.selection : nil
                    finish(replay: false)
                    if let chosen, let menu = press.menu { present(menu, node: chosen) }
                }
                return true
            }
            guard press.accept(event, interval: settings.doubleSpeed.doubleInterval) else {
                finish(proxy: proxy, before: type)
                return false
            }
            if type == .rightMouseDragged { return true }
            press.wheel?.close()
            press.wheel = nil
            if press.trigger != doubleClick {
                finish(proxy: proxy)
            } else {
                if press.phase == .doubleClicked { showIfReady(press) }
                expire(press)
            }
            return true
        }
        revision &+= 1
        guard type == .rightMouseDown, let trigger = FinderMenuTrigger(flags: event.flags),
            trigger == hold || trigger == doubleClick, let down = event.copy()
        else { return false }
        let candidate = Press(down, trigger: trigger)
        guard candidate.click.windowNumber > 0,
            candidate.click.targetPID == 0 || candidate.click.targetPID == finder.processIdentifier,
            candidate.click.canFocus(at: ProcessInfo.processInfo.systemUptime)
        else { return false }
        press = candidate
        prepare(candidate, pid: finder.processIdentifier)
        return true
    }

    private func expire(_ candidate: Press) {
        let phase = candidate.phase
        if phase == .firstDown || phase == .secondDown { watchRelease(candidate) }
        let delay = candidate.expirationDelay(doubleInterval: settings.doubleSpeed.doubleInterval)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak candidate] in
            guard let self, let candidate, press === candidate, candidate.phase == phase,
                candidate.wheel?.isOpen != true
            else { return }
            finish()
        }
    }

    private func prepare(_ candidate: Press, pid: pid_t) {
        let point = candidate.click.point
        let revision = revision
        Task { [weak self, weak candidate] in
            let hit = await Task.detached(priority: .userInitiated) {
                FinderWindowTracker.fileHit(at: point, pid: pid)
            }.value
            guard let self, let candidate, press === candidate else { return }
            guard let hit, finder?.isActive == true, let windowID = UInt32(exactly: candidate.click.windowNumber)
            else { return finish() }
            if candidate.trigger == hold, candidate.phase == .firstDown {
                let wheel = radialMenu ?? FinderRadialMenu()
                radialMenu = wheel
                candidate.wheel = wheel
                wheel.begin(at: point, start: candidate.click.timestamp, duration: settings.holdSpeed.holdInterval)
            }
            readSelection(
                hit,
                isCurrent: { [weak self, weak candidate] in
                    candidate != nil && self?.press === candidate
                }
            ) { [weak self, weak candidate] result in
                guard let self, let candidate, press === candidate else { return }
                guard case .success(let selection) = result, selection.windowID == windowID,
                    let file = catalog(), file.hostAvailable
                else { return finish() }
                let target = Target(hit: hit.item, selection: selection, desktop: hit.desktopSelection != nil)
                candidate.menu = FinderQuickMenu(file: file, hit: hit.item, selection: selection, settings: settings) {
                    [weak self, weak candidate] url in
                    guard let self, self.revision == revision else { return }
                    let second = candidate?.events.last(where: { $0.type == .rightMouseDown })?.location ?? point
                    validate(target, point: second, pid: pid, revision: revision, url: url)
                }
                guard candidate.menu != nil else { return finish() }
                showIfReady(candidate)
            }
        }
        guard candidate.trigger == hold else { return expire(candidate) }
        DispatchQueue.main.asyncAfter(deadline: .now() + settings.holdSpeed.holdInterval) {
            [weak self, weak candidate] in
            guard let self, let candidate, press === candidate, candidate.phase == .firstDown else { return }
            candidate.holdElapsed = true
            showIfReady(candidate)
            expire(candidate)
        }
    }

    private func showIfReady(_ candidate: Press) {
        guard let menu = candidate.menu else { return }
        if candidate.phase == .doubleClicked {
            finish(replay: false)
            present(menu, keeping: candidate)
        } else if candidate.phase == .firstDown, candidate.holdElapsed {
            guard let wheel = candidate.wheel, finder?.isActive == true, NSEvent.pressedMouseButtons & 2 != 0,
                menu.radialNodes.contains(where: { $0 != nil })
            else { return finish() }
            wheel.open(menu.radialNodes, size: settings.size)
        }
    }

    private func readSelection(
        _ hit: FinderWindowTracker.GestureHit, isCurrent: @escaping @MainActor () -> Bool,
        completion:
            @escaping @MainActor (Result<FinderSelectionReader.Selection, FinderSelectionReader.Failure>) -> Void
    ) {
        if let selection = hit.desktopSelection {
            guard isCurrent() else { return }
            completion(.success(selection))
        } else {
            reader.read(asking: false, isCurrent: isCurrent, completion: completion)
        }
    }

    private func validate(_ target: Target, point: CGPoint, pid: pid_t, revision: Int, url: URL) {
        Task { [weak self] in
            let hit = await Task.detached(priority: .userInitiated) {
                FinderWindowTracker.fileHit(at: point, pid: pid)
            }.value
            guard let self, self.revision == revision, finder?.isActive == true else { return }
            guard let hit else { return NSSound.beep() }
            readSelection(hit, isCurrent: { [weak self] in self?.revision == revision }) { [weak self] result in
                guard let self, finder?.isActive == true, finder?.processIdentifier == pid,
                    case .success(let selection) = result,
                    target.matches(hit.item, selection, desktop: hit.desktopSelection != nil)
                else { return NSSound.beep() }
                route(url)
            }
        }
    }

    // Another utility may consume the release.
    private func watchRelease(_ candidate: Press) {
        let phase = candidate.phase
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak candidate] in
            guard let self, let candidate, press === candidate, candidate.phase == phase else { return }
            guard finder?.isActive == true else { return cancel() }
            guard NSEvent.pressedMouseButtons & 2 != 0 else { return finish() }
            watchRelease(candidate)
        }
    }

    private func present(_ menu: FinderQuickMenu, node: MenuNode? = nil, keeping candidate: Press? = nil) {
        // Never track a menu inside the tap.
        let revision = revision
        DispatchQueue.main.async { [weak self] in
            guard let self, self.revision == revision, finder?.isActive == true else { return }
            showingMenu = true
            defer { showingMenu = false }
            withExtendedLifetime(candidate) { menu.show(node) }
        }
    }

    private func finish(replay: Bool = true, proxy: CGEventTapProxy? = nil, before next: CGEventType? = nil) {
        guard let press else { return }
        self.press = nil
        let opened = press.wheel?.isOpen == true
        press.wheel?.close()
        guard replay, !opened, let finder, !finder.isTerminated, finder.isActive else { return }
        for event in press.replayEvents(before: next, rightButtonHeld: NSEvent.pressedMouseButtons & 2 != 0) {
            event.setIntegerValueField(.eventSourceUserData, value: Self.replayTag)
            if let proxy {
                event.tapPostEvent(proxy)
            } else {
                event.postToPid(finder.processIdentifier)
            }
        }
    }
}
