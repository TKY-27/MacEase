import Engine
import SwiftUI

struct WorkflowSettingsView: View {
    @Bindable var store: SettingsStore
    @State private var editing: SavedWorkflow?
    @State private var deleting: SavedWorkflow?

    var body: some View {
        Form {
            Section {
                ForEach(store.workflows) { workflow in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(verbatim: workflow.name)
                            Text(verbatim: workflow.summary).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Edit…") { editing = workflow }
                            .accessibilityLabel(Text("Edit “\(workflow.name)”"))
                        Button(role: .destructive) {
                            deleting = workflow
                        } label: {
                            Label("Delete “\(workflow.name)”", systemImage: "trash")
                                .labelStyle(.iconOnly)
                        }
                    }
                }
                Button("New Workflow…") { editing = SavedWorkflow(name: "") }
            } footer: {
                Text("Run a saved workflow on your Finder selection from the MacEase menu.")
            }
        }
        .sheet(item: $editing) { workflow in
            WorkflowEditor(store: store, draft: workflow)
        }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")”?",
            isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { workflow in
            Button("Delete", role: .destructive) { store.workflows.removeAll { $0.id == workflow.id } }
        }
    }
}

private extension SavedWorkflow {
    var summary: String {
        guard output != .organize else { return output.title }
        let bounds = output.isVideo ? "\(pixels * 16 / 9) × \(pixels)" : "\(pixels)"
        return "\(output.title) · \(bounds) px · \(megabytes) MB"
    }
}

private struct WorkflowEditor: View {
    let store: SettingsStore
    @State var draft: SavedWorkflow
    @Environment(\.dismiss) private var dismiss

    private var updated: [SavedWorkflow] {
        var workflows = store.workflows
        var edited = draft
        edited.name = edited.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = workflows.firstIndex(where: { $0.id == edited.id }) {
            workflows[index] = edited
        } else {
            workflows.append(edited)
        }
        return workflows
    }

    private var output: Binding<SavedWorkflow.Output> {
        Binding {
            draft.output
        } set: { output in
            if output != .organize { draft.prefix = "" }
            if draft.output.isVideo != output.isVideo {
                draft.pixels = output.isVideo ? 1080 : 1920
                draft.megabytes = output.isVideo ? 25 : 5
            }
            draft.output = output
        }
    }

    var body: some View {
        PanelForm(
            actionTitle: String(localized: "Save"), canRun: SavedWorkflow.isValid(updated),
            cancel: { dismiss() },
            run: {
                store.workflows = updated
                dismiss()
            }
        ) {
            TextField("Name", text: $draft.name)
            Picker("Output", selection: output) {
                Section("Images") {
                    ForEach([SavedWorkflow.Output.jpeg, .heic, .webp], id: \.self) { format in
                        Text(verbatim: format.title).tag(format)
                    }
                }
                Section("Videos") {
                    ForEach([SavedWorkflow.Output.mp4, .mov], id: \.self) { format in
                        Text(verbatim: format.title).tag(format)
                    }
                }
                Divider()
                Text(verbatim: SavedWorkflow.Output.organize.title).tag(SavedWorkflow.Output.organize)
            }
            if draft.output == .organize {
                Section {
                    TextField("Filename prefix", text: $draft.prefix)
                } footer: {
                    Text("Review moves before applying. Files are numbered from 001 in each kind, in name order.")
                }
            } else {
                Section {
                    if draft.output.isVideo {
                        Picker("Fit within", selection: $draft.pixels) {
                            ForEach(SavedWorkflow.videoHeights, id: \.self) { height in
                                Text(verbatim: "\(height * 16 / 9) × \(height) px").tag(height)
                            }
                        }
                    } else {
                        NumberField(
                            title: Text("Maximum long edge (px)"), value: $draft.pixels,
                            range: MenuValues.pixelRange)
                    }
                    NumberField(
                        title: Text("Maximum size (MB)"), value: $draft.megabytes, range: MenuValues.megabyteRange)
                } footer: {
                    Text("Each result is saved as a new file. Originals are kept.")
                }
            }
            if !draft.name.isEmpty, !SavedWorkflow.isValid(updated) {
                ProblemLabel(
                    text: String(
                        localized: "Use a unique name of up to 80 characters without slashes and a valid prefix."))
            }
        }
    }
}

struct WorkflowMovePreview: View {
    let plans: [OrganizationMovePlan]
    let cancel: () -> Void
    let run: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            List(plans, id: \.source) { plan in
                LabeledContent {
                    Text(verbatim: plan.category + "/" + plan.proposedName)
                } label: {
                    Text(verbatim: plan.source.lastPathComponent)
                }
                .textSelection(.enabled)
            }
            .frame(height: PanelLayout.listHeight)
            PanelBar(actionTitle: String(localized: "Move and Rename"), cancel: cancel, run: run) {
                Text("If a name is taken, MacEase adds a number.")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: PanelLayout.wideWidth)
    }
}
