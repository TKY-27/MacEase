import AppKit
import SwiftUI

struct EditorKeyboardShortcuts: NSViewRepresentable {
    let model: MediaEditorModel?
    let audio: AudioTrimModel?
    var save: (() -> Void)?
    var saveFrame: (() -> Void)?

    init(model: MediaEditorModel, save: @escaping () -> Void, saveFrame: @escaping () -> Void) {
        self.model = model
        audio = nil
        self.save = save
        self.saveFrame = saveFrame
    }
    init(audio: AudioTrimModel) { model = nil; self.audio = audio }

    func makeNSView(context: Context) -> ShortcutView {
        let view = ShortcutView()
        view.model = model
        view.audio = audio
        view.save = save
        view.saveFrame = saveFrame
        return view
    }

    func updateNSView(_ view: ShortcutView, context: Context) {
        view.model = model
        view.audio = audio
        view.save = save
        view.saveFrame = saveFrame
    }
    static func dismantleNSView(_ view: ShortcutView, coordinator: ()) { view.stopMonitoring() }

    final class ShortcutView: NSView {
        var model: MediaEditorModel?
        var audio: AudioTrimModel?
        var save: (() -> Void)?
        var saveFrame: (() -> Void)?
        private var monitor: Any?
        private var focusObservers: [any NSObjectProtocol] = []
        /// M showed the original until release.
        private var holdsOriginal = false
        private var nudgeInteraction: EditorInteraction?
        private enum ArrowKey {
            static let left: UInt16 = 123
            static let right: UInt16 = 124
            static let down: UInt16 = 125
            static let up: UInt16 = 126
        }

        private func arrow(_ event: NSEvent) -> (dx: Double, dy: Double)? {
            switch event.keyCode {
            case ArrowKey.left: (-1, 0)
            case ArrowKey.right: (1, 0)
            case ArrowKey.up: (0, -1)
            case ArrowKey.down: (0, 1)
            default: nil
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            focusObservers.forEach(NotificationCenter.default.removeObserver)
            focusObservers = []
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                let consumed = MainActor.assumeIsolated {
                    event.type == .keyUp ? self?.handleKeyUp(event) ?? false : self?.handleKeyDown(event) ?? false
                }
                return consumed ? nil : event
            }
            // Key-up never arrives after switching away.
            let endCompare: @Sendable (Notification) -> Void = { [weak self] _ in
                MainActor.assumeIsolated { self?.endHeldOriginal() }
            }
            let center = NotificationCenter.default
            focusObservers = [
                center.addObserver(
                    forName: NSWindow.didResignKeyNotification, object: window, queue: nil, using: endCompare),
                center.addObserver(
                    forName: NSApplication.didResignActiveNotification, object: nil, queue: nil, using: endCompare),
            ]
        }

        private func endHeldOriginal() {
            guard holdsOriginal else { return }
            holdsOriginal = false
            model?.original = false
        }

        private func handleKeyUp(_ event: NSEvent) -> Bool {
            if let token = nudgeInteraction, event.window === window, arrow(event) != nil {
                nudgeInteraction = nil
                model?.endInteraction(token)
            }
            guard holdsOriginal, event.window === window, event.charactersIgnoringModifiers?.lowercased() == "m"
            else { return false }
            endHeldOriginal()
            return true
        }

        private func handleKeyDown(_ event: NSEvent) -> Bool {
            guard event.window === window,
                !(window?.firstResponder is NSTextView), !(window?.firstResponder is NSTextField)
            else { return false }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .subtracting([.capsLock, .numericPad, .function])
            if let audio, audio.ready { return audioShortcut(event, modifiers: modifiers, audio: audio) }
            guard let model else { return false }
            let character = event.charactersIgnoringModifiers?.lowercased()
            if modifiers.isEmpty, character == "\u{1b}" {
                handleEscape(model: model)
                return true
            }
            // Plain keys stay with a focused control.
            if modifiers.subtracting(.shift).isEmpty,
                model.markupPaletteFocused || window?.firstResponder is NSControl
            {
                return false
            }
            guard model.ready, !model.editingLocked else { return false }
            if model.category == .markup, markupShortcut(event, modifiers: modifiers, model: model) {
                return true
            }
            if modifiers == .command, character == "b", model.isVideo { model.split(); return true }
            if modifiers == .option, character == "f", model.isVideo { model.insertFreezeFrame(); return true }
            if modifiers == [.command, .shift], character == "s", model.canSaveFrame {
                saveFrame?(); return true
            }
            if modifiers.isEmpty, character == "\r" {
                if model.showsSilencePreview {
                    if model.canApplySilence { model.removeSilence(model.silenceRule) }
                    return true
                }
                if model.canSave { save?(); return true }
            }
            if modifiers == .shift, character == "z", model.isVideo {
                model.timelineZoom = 1
                return true
            }
            // Photos shows the original while held.
            if modifiers.isEmpty, character == "m" {
                if !event.isARepeat, !model.original {
                    model.original = true
                    holdsOriginal = true
                }
                return true
            }
            if let command = EditorCommand.matching(character, modifiers: modifiers, in: model),
                command.isEnabled(model)
            {
                command.perform(model)
                return true
            }
            guard modifiers.isEmpty else { return false }
            return plainShortcut(event, character: character, model: model)
        }

        /// Innermost first; never closes the window.
        private func handleEscape(model: MediaEditorModel) {
            if model.showsSilencePreview {
                model.cancelSilenceAnalysis()
                model.showsSilencePreview = false
            } else if model.cancelPointerDrag() {
                return
            } else if !model.editingLocked, model.category == .markup, model.values.selectedOverlayID != nil {
                model.selectOverlay(nil)
            } else if !model.editingLocked, model.category == .markup, model.ruler != nil {
                model.ruler = nil
            } else if !model.editingLocked, model.category == .markup, model.markupTool != .select {
                model.markupTool = .select
            }
        }

        private func plainShortcut(_ event: NSEvent, character: String?, model: MediaEditorModel) -> Bool {
            switch character {
            case "i" where model.isVideo: model.setTrimBoundaryAtPlayhead(start: true)
            case "o" where model.isVideo: model.setTrimBoundaryAtPlayhead(start: false)
            case "c" where model.isVideo: model.selectSegmentAtPlayhead()
            case " " where model.isVideo: model.play()
            case "j" where model.isVideo: model.shuttle(-1)
            case "k" where model.isVideo: model.shuttle(0)
            case "l" where model.isVideo: model.shuttle(1)
            case "\u{7f}" where model.isVideo, "\u{f728}" where model.isVideo: model.deleteSelection()
            default:
                guard model.isVideo, model.category != .crop else { return false }
                switch event.keyCode {
                case ArrowKey.left: model.stepFrame(-1)
                case ArrowKey.right: model.stepFrame(1)
                case ArrowKey.up: model.jumpToSegmentBoundary(forward: false)
                case ArrowKey.down: model.jumpToSegmentBoundary(forward: true)
                default: return false
                }
            }
            return true
        }

        /// Unhandled keys reach the editor shortcuts.
        private func markupShortcut(
            _ event: NSEvent, modifiers: NSEvent.ModifierFlags, model: MediaEditorModel
        ) -> Bool {
            let selected = model.values.selectedOverlayID
            if modifiers.isEmpty || modifiers == .shift, let selected, let direction = arrow(event) {
                let step = modifiers == .shift ? MediaEditorModel.largeNudgeImagePoints : 1
                // A held key is one Undo step.
                let token =
                    event.isARepeat && model.isActiveInteraction(nudgeInteraction)
                    ? nudgeInteraction : model.beginInteraction()
                nudgeInteraction = token
                model.nudgeOverlay(
                    selected, imagePointsX: direction.dx * step, imagePointsY: direction.dy * step, in: token)
                return true
            }
            let character = event.charactersIgnoringModifiers?.lowercased()
            if modifiers == [.option, .command], character == "p" {
                model.markupPaletteCollapsed.toggle()
                return true
            }
            if modifiers.isEmpty || modifiers == .shift, model.ruler != nil {
                let step = modifiers == .shift ? EditorRuler.largeKeyStep : EditorRuler.keyStep
                switch character {
                case "[", "{": model.rotateRuler(by: step); return true
                case "]", "}": model.rotateRuler(by: -step); return true
                default: break
                }
            }
            guard modifiers.isEmpty else { return false }
            if character == "r" {
                model.toggleRuler()
                return true
            }
            if let tool = MarkupTool.allCases.first(where: { character == String($0.key) }) {
                model.markupTool = tool
                return true
            }
            switch character {
            case "\u{7f}", "\u{f728}":
                if let selected { model.deleteOverlay(selected) }
                return true
            case "t" where model.canAddOverlay:
                model.insert(.text)
            case "\r" where model.selectedOverlay.map({ if case .text = $0.mark { true } else { false } }) == true:
                model.editingTextID = selected
            case "i" where model.isVideo && selected != nil:
                model.setOverlayBoundaryAtPlayhead(start: true)
            case "o" where model.isVideo && selected != nil:
                model.setOverlayBoundaryAtPlayhead(start: false)
            default: return false
            }
            return true
        }

        private func audioShortcut(_ event: NSEvent, modifiers: NSEvent.ModifierFlags, audio: AudioTrimModel) -> Bool {
            if modifiers == [.command, .shift], event.charactersIgnoringModifiers == "+" {
                audio.zoom = min(audio.maximumZoom, audio.zoom * 2); return true
            }
            if modifiers == .command {
                switch event.charactersIgnoringModifiers {
                case "=", "+": audio.zoom = min(audio.maximumZoom, audio.zoom * 2)
                case "-": audio.zoom = max(1, audio.zoom / 2)
                case "z": audio.undo()
                default: return false
                }
                return true
            }
            if modifiers == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
                audio.redo(); return true
            }
            if modifiers == .shift, event.charactersIgnoringModifiers?.lowercased() == "z" {
                audio.zoom = 1; return true
            }
            guard modifiers.isEmpty else { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case " ": audio.play()
            case "j": audio.shuttle(-1)
            case "k": audio.shuttle(0)
            case "l": audio.shuttle(1)
            case "i": audio.setBoundary(start: true)
            case "o": audio.setBoundary(start: false)
            default:
                switch event.keyCode {
                case ArrowKey.left: audio.seek(audio.position - 1 / audio.sampleRate)
                case ArrowKey.right: audio.seek(audio.position + 1 / audio.sampleRate)
                default: return false
                }
            }
            return true
        }
    }
}
