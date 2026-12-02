import SwiftUI

struct PDFWatermarkPanel: View {
    let close: () -> Void
    let run: (String) -> Void
    @State private var text = ""

    private var stamp: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        PanelForm(
            actionTitle: String(localized: "Add Watermark"),
            canRun: !stamp.isEmpty && !stamp.contains(where: \.isNewline),
            cancel: close
        ) {
            let current = stamp
            guard !current.isEmpty, !current.contains(where: \.isNewline) else { return }
            run(current)
        } content: {
            Section {
                TextField("Watermark Text", text: $text)
            }
        }
    }
}
