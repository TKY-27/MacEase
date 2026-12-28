import AppKit
import SwiftUI

struct IssueReportView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: IssueReportDraft
    @State private var copied = false
    @State private var failure: String?
    private let pasteboard: NSPasteboard
    private let opener: @MainActor (URL) -> Bool

    init(
        draft: IssueReportDraft, pasteboard: NSPasteboard = .general,
        opener: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        _draft = State(initialValue: draft)
        self.pasteboard = pasteboard
        self.opener = opener
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Report Issue").font(.title2.bold())
            Label {
                Text(
                    "MacEase makes no network requests for this report. It excludes file names, paths, URLs and personal information. Only “Open GitHub Issue Page” opens your browser and passes the fields below to GitHub."
                )
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "lock.shield").foregroundStyle(.secondary)
            }
            Form {
                Picker("Area", selection: $draft.area) {
                    ForEach(IssueArea.allCases) { area in Text(LocalizedStringKey(area.rawValue)).tag(area) }
                }
                .onChange(of: draft.area) {
                    if draft.area != IssueArea(operation: draft.operation) { draft.operation = nil }
                }
                Picker("Failure Category", selection: $draft.category) {
                    ForEach(IssueFailureCategory.allCases) { category in
                        Text(LocalizedStringKey(category.rawValue)).tag(category)
                    }
                }
                Toggle("Include Environment Information", isOn: $draft.includesEnvironment)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Report Preview").font(.headline)
                    Text(verbatim: draft.formattedReport()).font(.system(.callout, design: .monospaced))
                    Divider()
                    Text("GitHub URL").font(.headline)
                    if let url = draft.gitHubIssueURL() {
                        Text(verbatim: url.absoluteString)
                            .font(.system(.callout, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            Text("Add steps to reproduce and the expected behavior on GitHub.").foregroundStyle(.secondary)
            HStack {
                Button("Copy Report") {
                    copied = draft.copy(to: pasteboard)
                    if !copied { failure = String(localized: "The clipboard could not be updated. Try again.") }
                }
                if copied { Text("Copied").foregroundStyle(.secondary) }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open GitHub Issue Page") {
                    guard let url = draft.gitHubIssueURL(), opener(url) else {
                        failure = String(localized: "The GitHub issue page couldn’t be opened.")
                        return
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.gitHubIssueURL() == nil)
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
        .onChange(of: draft) { copied = false }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
        .alert("The action couldn’t be completed.", isPresented: isPresent($failure), presenting: failure) { _ in
            Button("OK") {}
        } message: { text in
            Text(text)
        }
    }
}
