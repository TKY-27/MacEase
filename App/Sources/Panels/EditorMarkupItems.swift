import AppKit
import Engine

/// Keynote's Arrange menu.
enum MarkupArrangement: CaseIterable {
    case front, forward, backward, back

    var title: String {
        switch self {
        case .front: String(localized: "Bring to Front", comment: "Arrange menu item")
        case .forward: String(localized: "Bring Forward", comment: "Arrange menu item")
        case .backward: String(localized: "Send Backward", comment: "Arrange menu item")
        case .back: String(localized: "Send to Back", comment: "Arrange menu item")
        }
    }

    /// Masks always render under drawings.
    func arranged<Item>(_ items: [Item], mark: (Item) -> EditMark, selected: (Item) -> Bool) -> [Item] {
        var result = items
        for annotations in [false, true] {
            let slots = items.indices.filter { mark(items[$0]).isAnnotation == annotations }
            for (slot, item) in zip(slots, arranged(slots.map { items[$0] }, selected: selected)) {
                result[slot] = item
            }
        }
        return result
    }

    private func arranged<Item>(_ items: [Item], selected: (Item) -> Bool) -> [Item] {
        var result = items
        switch self {
        case .front: return items.filter { !selected($0) } + items.filter(selected)
        case .back: return items.filter(selected) + items.filter { !selected($0) }
        case .forward:
            for index in result.indices.dropLast().reversed() where selected(result[index]) {
                if !selected(result[index + 1]) { result.swapAt(index, index + 1) }
            }
        case .backward:
            for index in result.indices.dropFirst() where selected(result[index]) {
                if !selected(result[index - 1]) { result.swapAt(index, index - 1) }
            }
        }
        return result
    }
}

extension EditMark {
    /// Where a translation is measured.
    fileprivate var anchor: EditPoint {
        switch self {
        case .redaction(let rect, _), .shape(_, let rect, _, _): EditPoint(x: rect.x, y: rect.y)
        case .line(let from, _, _, _, _): from
        case .text(_, let at, _, _): at
        case .stroke(let stroke): EditPoint(x: stroke.bounds.x, y: stroke.bounds.y)
        }
    }
}

extension [EditMark] {
    /// The image edge stops the whole group.
    func translated(dx: Double, dy: Double) -> [EditMark] {
        var (x, y) = (dx, dy)
        for mark in self {
            let moved = mark.translated(dx: x, dy: y)
            (x, y) = (moved.anchor.x - mark.anchor.x, moved.anchor.y - mark.anchor.y)
        }
        return map { $0.translated(dx: x, dy: y) }
    }
}

extension MediaEditorModel {
    /// Fixed so every build exchanges items.
    static let markupPasteboardType = NSPasteboard.PasteboardType("io.github.tky27.MacEase.markup-items")
    /// Of the viewed image, down and right.
    static let markupCopyOffset = 0.02
    private static let maximumCopySteps = 50

    var canEditMarkupItems: Bool { ready && !editingLocked && category == .markup && !original }
    var canCopyMarkup: Bool { canEditMarkupItems && !editableSelection.isEmpty }
    var canSelectAllMarkup: Bool { canEditMarkupItems && !visibleOverlayIDs.isSubset(of: values.selectedOverlayIDs) }

    func canPasteMarkup(from pasteboard: NSPasteboard = .general) -> Bool {
        canEditMarkupItems && pasteboard.availableType(from: [Self.markupPasteboardType]) != nil
    }

    /// Geometry, style and text only.
    @discardableResult
    func copyMarkup(to pasteboard: NSPasteboard = .general) -> Bool {
        guard canCopyMarkup else { return false }
        do {
            let encoded = try JSONEncoder().encode(editableSelection.map(\.mark))
            pasteboard.clearContents()
            guard pasteboard.setData(encoded, forType: Self.markupPasteboardType) else {
                failure = FinderCommands.Failure.pasteboardWrite.localizedDescription
                return false
            }
            return true
        } catch {
            report(error)
            return false
        }
    }

    func cutMarkup(to pasteboard: NSPasteboard = .general) {
        guard copyMarkup(to: pasteboard) else { return }
        deleteOverlays(Set(editableSelection.map(\.id)))
    }

    func pasteMarkup(from pasteboard: NSPasteboard = .general) {
        guard canEditMarkupItems, let encoded = pasteboard.data(forType: Self.markupPasteboardType) else { return }
        let marks: [EditMark]
        do {
            marks = try JSONDecoder().decode([EditMark].self, from: encoded)
            for mark in marks { try mark.validate() }
        } catch {
            report(error)
            return
        }
        addOverlays(placedCopies(of: marks))
    }

    /// Command-D; video copies keep their range.
    func duplicateMarkup() {
        let originals = editableSelection
        guard canEditMarkupItems, !originals.isEmpty else { return }
        addOverlays(placedCopies(of: originals.map(\.mark)), timedLike: originals.map(\.id))
    }

    /// Option-drag: copies in place, selected.
    func duplicateInPlace(_ ids: [UUID], in interaction: EditorInteraction) -> [UUID] {
        let originals = markupOverlays.filter { ids.contains($0.id) }
        return addOverlays(originals.map(\.mark), timedLike: originals.map(\.id), in: interaction)
    }

    /// Steps off items they would cover.
    private func placedCopies(of marks: [EditMark]) -> [EditMark] {
        let existing = Set(markupOverlays.map(\.mark))
        let origin = canvasPoint(CGPoint(x: 0.5, y: 0.5), clamped: false)
        let offset = canvasPoint(
            CGPoint(x: 0.5 + Self.markupCopyOffset, y: 0.5 + Self.markupCopyOffset), clamped: false)
        let (dx, dy) = (offset.x - origin.x, offset.y - origin.y)
        var placed = marks
        for _ in 0..<Self.maximumCopySteps where placed.contains(where: existing.contains) {
            let shifted = placed.translated(dx: dx, dy: dy)
            placed = shifted == placed ? placed.translated(dx: -dx, dy: -dy) : shifted
        }
        return placed
    }

    /// All or nothing, selected; one Undo step.
    @discardableResult
    func addOverlays(
        _ marks: [EditMark], timedLike originals: [UUID] = [], in interaction: EditorInteraction? = nil
    ) -> [UUID] {
        guard !marks.isEmpty, !editingLocked, !isVideo || timeline != nil else { return [] }
        let points = marks.reduce(0) { total, mark in
            if case .stroke(let stroke) = mark { total + stroke.points.count } else { total }
        }
        if markupOverlays.count + marks.count > EditOverlay.maximumCount {
            markupLimitNotice = String(localized: "Up to \(EditOverlay.maximumCount) items.")
            return []
        }
        if points > remainingStrokePoints {
            markupLimitNotice = String(localized: "Drawing limit reached. Erase or delete a drawing to draw more.")
            return []
        }
        let overlays = marks.map { EditOverlay(mark: $0) }
        let ids = overlays.map(\.id)
        if isVideo {
            guard let timeline else { return [] }
            let sourceIndex = timeline.segment(at: position).sourceIndex
            guard values.sources.indices.contains(sourceIndex) else { return [] }
            let duration = values.sources[sourceIndex].duration
            let timings = originals.map { id in values.overlays.first { $0.id == id } }
            change(in: interaction) { values in
                for (index, overlay) in overlays.enumerated() {
                    let original = timings.indices.contains(index) ? timings[index] : nil
                    values.overlays.append(
                        TimedOverlay(
                            overlay: overlay, sourceIndex: original?.sourceIndex ?? sourceIndex,
                            start: original?.start ?? 0, end: original?.end ?? duration))
                }
                values.selectedOverlayIDs = Set(ids)
            }
        } else {
            change(in: interaction) { values in
                values.photo.overlays += overlays
                values.selectedOverlayIDs = Set(ids)
            }
        }
        markupLimitNotice = nil
        return ids
    }

    func selectAllMarkup() {
        guard canSelectAllMarkup else { return }
        closeInteraction()
        values.selectedOverlayIDs = visibleOverlayIDs
    }

    /// Shift- or Command-click.
    func toggleOverlaySelection(_ id: UUID) {
        guard !editingLocked, markupOverlays.contains(where: { $0.id == id }) else { return }
        closeInteraction()
        if values.selectedOverlayIDs.contains(id) {
            values.selectedOverlayIDs.remove(id)
        } else {
            values.selectedOverlayIDs.insert(id)
        }
    }

    func canArrange(_ arrangement: MarkupArrangement) -> Bool {
        guard canCopyMarkup else { return false }
        let selected = Set(editableSelection.map(\.id))
        let current = markupOverlays
        return arrangement.arranged(current, mark: \.mark, selected: { selected.contains($0.id) }).map(\.id)
            != current.map(\.id)
    }

    func arrange(_ arrangement: MarkupArrangement) {
        guard canArrange(arrangement) else { return }
        let selected = Set(editableSelection.map(\.id))
        change { values in
            values.overlays = arrangement.arranged(
                values.overlays, mark: \.overlay.mark, selected: { selected.contains($0.id) })
            values.photo.overlays = arrangement.arranged(
                values.photo.overlays, mark: \.mark, selected: { selected.contains($0.id) })
        }
    }

    /// Arrow keys move whole output pixels.
    func nudgeOverlays(
        _ ids: Set<UUID>, imagePointsX: Double, imagePointsY: Double, in interaction: EditorInteraction? = nil
    ) {
        let size = outputSize
        guard size.width > 0, size.height > 0 else { return }
        let origin = canvasPoint(CGPoint(x: 0.5, y: 0.5), clamped: false)
        let moved = canvasPoint(
            CGPoint(x: 0.5 + imagePointsX / size.width, y: 0.5 + imagePointsY / size.height), clamped: false)
        let overlays = markupOverlays.filter { ids.contains($0.id) && toolReaches($0) }
        let marks = overlays.map(\.mark).translated(dx: moved.x - origin.x, dy: moved.y - origin.y)
        updateOverlays(Array(zip(overlays.map(\.id), marks)), in: interaction)
    }
}
