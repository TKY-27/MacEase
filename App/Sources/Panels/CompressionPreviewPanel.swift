import Engine
import SwiftUI

struct CompressionPreviewPanel: View {
    let inputs: [URL]
    let options: OperationOptions
    let settings: Engine.Settings
    let staging: StagingArea
    @Binding var imagePreviews: [URL: CompressionPreview.ImageHint]
    @Environment(\.dismiss) private var dismiss
    @State private var selection = 0

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Compression Preview").font(.headline)
                Spacer()
                if inputs.count > 1 {
                    Picker("File", selection: $selection) {
                        ForEach(inputs.indices, id: \.self) { index in
                            Text(verbatim: inputs[index].lastPathComponent).tag(index)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 360)
                } else if let file = inputs.first {
                    Text(verbatim: file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                }
            }
            if inputs.indices.contains(selection) {
                CompressionComparison(
                    url: inputs[selection], options: options, settings: settings, staging: staging,
                    imagePreviews: $imagePreviews
                )
                .id(selection)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Spacer()
                Button("Close Preview") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .frame(width: PanelLayout.wideWidth, height: 500)
    }
}

private struct CompressionComparison: View {
    let url: URL
    let options: OperationOptions
    let settings: Engine.Settings
    let staging: StagingArea
    @Binding var imagePreviews: [URL: CompressionPreview.ImageHint]

    private enum Phase {
        case rendering
        case ready(CompressionPreview)
        case unchanged
        case failed(String)
    }

    @State private var phase = Phase.rendering
    @State private var split = 0.5
    @State private var position = 0.0

    var body: some View {
        ZStack {
            switch phase {
            case .rendering:
                ProgressView("Preparing comparison…")
            case .unchanged:
                Text("This file already meets the target size.")
            case .failed(let message):
                ContentUnavailableView(
                    "Comparison Unavailable", systemImage: "exclamationmark.triangle", description: Text(message))
            case .ready(let preview):
                comparison(preview)
            }
        }
        .task {
            do {
                let hint = imagePreviews[url]
                let preview = try await offMain { [url, options, settings, staging] in
                    try await CompressionPreview.render(
                        url, options: options, settings: settings, staging: staging, imageHint: hint)
                }
                try Task.checkCancellation()
                imagePreviews[url] = preview?.imageHint
                phase = preview.map(Phase.ready) ?? .unchanged
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(
                    UserMessages.describe(EngineError.wrapping(error, path: url.path), file: url.lastPathComponent))
            }
        }
    }

    private func comparison(_ preview: CompressionPreview) -> some View {
        let frame = preview.frames[Int(position.rounded())]
        return VStack(spacing: PanelLayout.rowSpacing) {
            HStack {
                Text("Original")
                Text(verbatim: preview.originalBytes.fileSize)
                Spacer()
                Text("Estimated Output")
                Text(verbatim: preview.outputBytes.fileSize)
            }
            .monospacedDigit()
            GeometryReader { bounds in
                let cut = bounds.size.width * split
                ZStack {
                    Image(decorative: frame.original, scale: 1)
                        .resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .mask(alignment: .leading) { Rectangle().frame(width: cut) }
                    Image(decorative: frame.output, scale: 1)
                        .resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .mask(alignment: .trailing) { Rectangle().frame(width: bounds.size.width - cut) }
                }
                .background(Color(nsColor: .underPageBackgroundColor))
                .overlay(alignment: .leading) {
                    Rectangle().fill(.white).frame(width: 2).shadow(radius: 1).offset(x: cut - 1)
                }
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { value in
                        split = min(1, max(0, value.location.x / max(1, bounds.size.width)))
                    }
                )
                .accessibilityHidden(true)
            }
            Slider(value: $split) { Text("Original image share") }
                .labelsHidden()
                .accessibilityValue(Text(split, format: .percent.precision(.fractionLength(0))))
            if preview.frames.count > 1 {
                HStack {
                    Slider(value: $position, in: 0...Double(preview.frames.count - 1), step: 1) { Text("Position") }
                        .accessibilityValue(Text(verbatim: Timecode.string(frame.second)))
                    Text(verbatim: Timecode.string(frame.second)).monospacedDigit()
                }
            }
            HStack {
                Text(UserMessages.sizeChange(original: preview.originalBytes, output: preview.outputBytes))
                Spacer()
                if let duration = preview.sampleDuration {
                    Text("Estimated from the first \(Timecode.string(duration)) of video.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
        }
    }
}
