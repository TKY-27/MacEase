import Engine
import SwiftUI

/// Video markup: items hidden at the playhead.
struct EditorMarkupInspector: View {
    @Bindable var model: MediaEditorModel

    var body: some View {
        Group {
            if let timed = model.selectedTimedOverlay { visibleRange(timed) }
            overlayList
        }
    }

    private func visibleRange(_ timed: TimedOverlay) -> some View {
        let duration =
            model.values.sources.indices.contains(timed.sourceIndex)
            ? model.values.sources[timed.sourceIndex].duration : model.duration
        let ranges = model.timeline?.outputRanges(of: timed) ?? []
        return InspectorSection(String(localized: "Visible Range")) {
            if model.values.sources.count > 1, model.values.sources.indices.contains(timed.sourceIndex) {
                Text(model.values.sources[timed.sourceIndex].url.lastPathComponent)
                    .font(.callout).lineLimit(1).truncationMode(.middle)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Start").foregroundStyle(.secondary)
                    EditorNumberField(
                        model: model, title: String(localized: "Start"), id: "overlay-start",
                        value: timed.start,
                        range: 0...max(0, timed.end - model.frameDuration(ofSource: timed.sourceIndex)),
                        precision: Self.timecodeDigits,
                        timecode: true
                    ) { start, interaction in
                        model.setOverlayRange(timed.id, start: start, end: timed.end, in: interaction)
                    }
                }
                GridRow {
                    Text("End").foregroundStyle(.secondary)
                    EditorNumberField(
                        model: model, title: String(localized: "End"), id: "overlay-end",
                        value: timed.end,
                        range: min(duration, timed.start + model.frameDuration(ofSource: timed.sourceIndex))...duration,
                        precision: Self.timecodeDigits, timecode: true
                    ) { end, interaction in
                        model.setOverlayRange(timed.id, start: timed.start, end: end, in: interaction)
                    }
                }
            }
            HStack(spacing: 8) {
                Button("Start at Playhead") { model.setOverlayBoundaryAtPlayhead(start: true) }
                    .help(model.overlayBoundaryUnavailableReason ?? String(localized: "Show from the playhead (I)"))
                Button("End at Playhead") { model.setOverlayBoundaryAtPlayhead(start: false) }
                    .help(
                        model.overlayBoundaryUnavailableReason ?? String(localized: "Show through the playhead (O)"))
            }
            .disabled(!model.canSetOverlayBoundary)
            .frame(maxWidth: .infinity)
            Button("Show for Whole Video") { model.setOverlayRange(timed.id, start: 0, end: duration) }
                .frame(maxWidth: .infinity)
                .disabled(timed.start == 0 && timed.end == duration)
            if ranges.isEmpty {
                ProblemLabel(
                    text: String(localized: "Not shown in the edited video. Its range is outside every segment."))
            } else if !model.canSetOverlayBoundary {
                Text("Move the playhead into this video to set the range from it.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var overlayList: some View {
        InspectorSection(String(localized: "Markup")) {
            if model.markupOverlays.isEmpty {
                Text("No markup yet.").font(.callout).foregroundStyle(.secondary)
            }
            VStack(spacing: 2) {
                ForEach(model.markupOverlays, id: \.id) { overlay in
                    overlayRow(overlay)
                }
            }
            if !model.canAddOverlay, model.markupOverlays.count >= EditOverlay.maximumCount {
                Text("Up to \(EditOverlay.maximumCount) items.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func overlayRow(_ overlay: EditOverlay) -> some View {
        let active = model.values.selectedOverlayIDs.contains(overlay.id)
        let name = model.overlayName(overlay)
        return HStack(spacing: 8) {
            Button {
                model.selectOverlay(overlay.id)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: overlay.mark.symbol).frame(width: 18).foregroundStyle(.secondary)
                    Text(name).lineLimit(1)
                    Spacer(minLength: 4)
                    if case .text(let text, _, _, _) = overlay.mark {
                        Text(text).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                            .frame(maxWidth: 90, alignment: .trailing)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(name))
            .accessibilityValue(Text(model.overlayDescription(overlay)))
            .accessibilityAddTraits(active ? .isSelected : [])
            Button {
                model.deleteOverlay(overlay.id)
            } label: {
                Label("Delete \(name)", systemImage: "trash")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(!model.toolReaches(overlay))
            .help("Delete (⌫)")
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(active ? Color.accentColor.opacity(0.28) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }

    private static let timecodeDigits = 3
}
