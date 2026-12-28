import Engine
import SwiftUI

struct DownloadTrimSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let source: MediaSource
    private let duration: Double
    private let apply: ([Range<Double>]) -> Void
    @State private var ranges: [Range<Double>]
    @State private var selected = 0
    @State private var start: String?
    @State private var end: String?
    @State private var dragOrigin: Double?

    init(source: MediaSource, ranges: [Range<Double>], apply: @escaping ([Range<Double>]) -> Void) {
        self.source = source
        self.apply = apply
        let length = source.duration ?? 0
        duration = (0.1...Double(Int32.max)).contains(length) ? length : 0
        _ranges = State(initialValue: ranges.isEmpty ? [0..<duration] : ranges)
    }

    private var validRanges: [Range<Double>]? {
        let current = ranges[selected]
        guard let lower = seconds(start, original: current.lowerBound),
            let upper = seconds(end, original: current.upperBound), lower < upper
        else { return nil }
        var result = ranges
        result[selected] = lower..<upper
        return MediaDownloadSelection.validVideoRanges(result, duration: duration) ? result : nil
    }

    private func seconds(_ draft: String?, original: Double) -> Double? {
        guard let draft else { return original }
        return TimecodeField.parse(draft)
    }

    private func select(_ index: Int, in updated: [Range<Double>]) {
        ranges = updated
        selected = index
        start = nil
        end = nil
    }

    var body: some View {
        let valid = validRanges
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Trim").font(.headline)
                Text(verbatim: source.title).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                if let valid {
                    let total = MediaDownloadSelection.duration(of: valid)
                    Text("Total: \(Timecode.string(total, fractionDigits: 3))").monospacedDigit().fixedSize()
                }
            }
            if let valid {
                timeline(valid)
            } else {
                Label(
                    "Keep each segment within the video, at least 0.1 seconds long and free of overlaps.",
                    systemImage: "exclamationmark.triangle"
                )
                .foregroundStyle(.red)
                .frame(height: 54)
            }
            let current = ranges[selected]
            HStack(spacing: 16) {
                field("Start", draft: $start, value: current.lowerBound)
                field("End", draft: $end, value: current.upperBound)
            }
            segmentControls(valid ?? ranges).disabled(valid == nil)
            Text("Split a segment, then drag the new edges apart to cut out the middle.")
                .font(.callout)
            Text(
                "MacEase temporarily downloads the original video and re-encodes the selected segments into one MP4. Subtitles aren’t supported."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button("Reset") { select(0, in: [0..<duration]) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard let valid else { return }
                    let full =
                        valid.first?.lowerBound == 0 && valid.last?.upperBound == duration
                        && zip(valid, valid.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound }
                    apply(full ? [] : valid)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(valid == nil)
            }
        }
        .padding(20)
        .frame(width: 540)
    }

    private func field(_ title: LocalizedStringKey, draft: Binding<String?>, value: Double) -> some View {
        let time = (0...duration).contains(value) ? Timecode.string(value, fractionDigits: 3) : ""
        return HStack {
            Text(title)
            TextField(title, text: Binding(get: { draft.wrappedValue ?? time }, set: { draft.wrappedValue = $0 }))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
    }

    private func segmentControls(_ segments: [Range<Double>]) -> some View {
        let current = segments[selected]
        let middle = (current.lowerBound + current.upperBound) / 2
        return HStack {
            if segments.count > 1 {
                Picker("Selected Segment", selection: Binding(get: { selected }, set: { select($0, in: segments) })) {
                    ForEach(segments.indices, id: \.self) { index in
                        Text(verbatim: String(index + 1)).accessibilityLabel(Text("Segment \(index + 1)")).tag(index)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Spacer()
            Button {
                var updated = segments
                updated[selected] = current.lowerBound..<middle
                updated.insert(middle..<current.upperBound, at: selected + 1)
                select(selected + 1, in: updated)
            } label: {
                Label("Split", systemImage: "scissors")
            }
            .disabled(
                segments.count >= MediaDownloadSelection.maximumVideoRanges
                    || (current.lowerBound + 0.1).nextDown > middle || (middle + 0.1).nextDown > current.upperBound)
            Button {
                var updated = segments
                updated.remove(at: selected)
                select(min(selected, updated.count - 1), in: updated)
            } label: {
                Label("Delete Segment", systemImage: "trash")
            }
            .labelStyle(.iconOnly)
            .disabled(segments.count == 1)
        }
    }

    private func timeline(_ segments: [Range<Double>]) -> some View {
        let current = segments[selected]
        return VStack(spacing: 4) {
            GeometryReader { bounds in
                let scale = Double(bounds.size.width) / duration
                ZStack(alignment: .leading) {
                    Rectangle().fill(.quaternary)
                    ForEach(segments.indices, id: \.self) { index in
                        let range = segments[index]
                        Rectangle()
                            .fill(Color.accentColor.opacity(index == selected ? 1 : 0.45))
                            .frame(width: max(1, (range.upperBound - range.lowerBound) * scale))
                            .offset(x: range.lowerBound * scale)
                            .onTapGesture { select(index, in: segments) }
                    }
                    grip(starting: true, time: current.lowerBound, scale: scale)
                    grip(starting: false, time: current.upperBound, scale: scale)
                }
            }
            .padding(.horizontal, 16)
            HStack {
                Text(verbatim: Timecode.string(0, fractionDigits: 3))
                Spacer()
                Text(verbatim: Timecode.string(duration, fractionDigits: 3))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .frame(height: 54)
    }

    private func grip(starting: Bool, time: Double, scale: Double) -> some View {
        Image(systemName: starting ? "chevron.right" : "chevron.left")
            .font(.caption.bold())
            .foregroundStyle(.black)
            .frame(width: 16, height: 34)
            .background(.yellow, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { drag in
                        if dragOrigin == nil { dragOrigin = time }
                        adjust(starting: starting, to: (dragOrigin ?? time) + Double(drag.translation.width) / scale)
                    }
                    .onEnded { _ in dragOrigin = nil }
            )
            .accessibilityLabel(starting ? Text("Start") : Text("End"))
            .accessibilityValue(Text(verbatim: Timecode.string(time, fractionDigits: 3)))
            .accessibilityAdjustableAction { direction in
                adjust(starting: starting, to: time + (direction == .increment ? 0.1 : -0.1))
            }
            .offset(x: time * scale - (starting ? 16 : 0))
    }

    private func adjust(starting: Bool, to time: Double) {
        guard var updated = validRanges, time.isFinite else { return }
        let current = updated[selected]
        if starting {
            let lower = selected == 0 ? 0 : updated[selected - 1].upperBound
            updated[selected] = max(lower, min(time, current.upperBound - 0.1))..<current.upperBound
        } else {
            let upper = selected == updated.count - 1 ? duration : updated[selected + 1].lowerBound
            updated[selected] = current.lowerBound..<min(upper, max(time, current.lowerBound + 0.1))
        }
        select(selected, in: updated)
    }
}
