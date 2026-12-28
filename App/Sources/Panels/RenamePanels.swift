import Engine
import MenuCatalog
import SwiftUI

struct RenameChoice: Codable, Equatable, Sendable {
    var prefix: String
    var suffix: String
    var find = ""
    var replacement = ""
    var numbers = false
    var start: Int
    var step: Int
    var digits: Int
    var addsDate = false
    var date = RenameRules.DateSource.creation

    init(settings: FolderSettings) {
        prefix = settings.renamePrefix
        suffix = settings.renameSuffix
        start = settings.renameStart
        step = settings.renameStep
        digits = settings.renameDigits
    }

    var rules: RenameRules {
        RenameRules(
            prefix: prefix, suffix: suffix, find: find, replacement: replacement,
            numbering: numbers ? RenameRules.Numbering(start: start, step: step, digits: digits) : nil,
            date: addsDate ? date : nil)
    }
}

@MainActor @Observable
final class RenamePanelModel {
    struct Options: Equatable, Sendable {
        var choice: RenameChoice
        var mode: RenameRules.Sequence.Style?
        var sequence = RenameRules.Sequence()
        var includeFolders = false
        var filter = RenameInventory.Filter.all
        var order = RenameInventory.Order.name
        var descending = false
        var revision = 0

        func preview(in inventory: RenameInventory) throws -> RenamePreview {
            var numbering = sequence
            if let mode { numbering.style = mode }
            return try inventory.preview(
                rules: choice.rules, sequence: mode == nil ? nil : numbering, order: order,
                descending: descending, includeFolders: includeFolders, filter: filter)
        }
    }

    let scope: RenameScope
    private let settings: FolderSettings
    var options: Options
    private(set) var inventory: RenameInventory?
    private(set) var preview: RenamePreview?
    private(set) var failure: String?
    private var displayed: Options?
    var canRun: Bool { displayed == options && failure == nil && preview?.canRun == true }
    var usesSequentialCommit: Bool {
        if case .downloadedItems = scope { return true }
        return options.mode != nil
    }

    init(scope: RenameScope, settings: FolderSettings, choice: RenameChoice? = nil) {
        self.scope = scope
        self.settings = settings
        options = Options(choice: choice ?? RenameChoice(settings: settings))
        if case .downloadedItems = scope {
            options.mode = .numeric
            options.order = .downloadOrder
        }
    }

    func refresh() {
        inventory = nil
        preview = nil
        failure = nil
        options.revision += 1
    }

    func update() async {
        var requested = options
        let scope = scope
        let settings = settings
        do {
            if inventory == nil {
                let scanned = try await offMain { try RenameInventory(scope: scope, settings: settings) }
                try Task.checkCancellation()
                guard requested == options else { return }
                switch options.filter {
                case .kind(let kind) where !scanned.kinds.contains(kind): options.filter = .all
                case .fileExtension(let suffix) where !scanned.extensions.contains(suffix): options.filter = .all
                default: break
                }
                requested = options
                inventory = scanned
            }
            guard let current = inventory else { return }
            let (prepared, listing) = try await offMain { [requested] in
                var listing = current
                if requested.mode == nil, requested.choice.rules.date == .exif { try listing.loadPhotoDates() }
                return (try requested.preview(in: listing), listing)
            }
            try Task.checkCancellation()
            guard requested == options else { return }
            inventory = listing
            preview = prepared
            displayed = requested
            failure = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, requested == options else { return }
            preview = nil
            if case EngineError.invalidInput(.malformed) = error {
                failure = String(localized: "Check the new names for invalid characters or excessive length.")
            } else {
                let url: URL?
                switch scope {
                case .contents(let folder): url = folder
                case .folders(let folders): url = folders.first
                case .downloadedItems(let targets): url = targets.first?.primary
                }
                failure = UserMessages.describe(
                    EngineError.wrapping(error, path: url?.path ?? ""), file: url?.lastPathComponent ?? "")
            }
        }
    }
}

struct RenamePanel: View {
    @Bindable var model: RenamePanelModel
    let cancel: () -> Void
    let run: (RenamePreview) -> Void

    private static let startRange = 0...999_999
    private static let stepRange = 1...1_000

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: PanelLayout.rowSpacing) {
                HStack {
                    scopeLabel.font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise", action: model.refresh)
                        .keyboardShortcut("r")
                }
                Picker("Mode", selection: $model.options.mode) {
                    Text("Edit Name").tag(nil as RenameRules.Sequence.Style?)
                    Text(verbatim: "1, 2, 3").tag(RenameRules.Sequence.Style.numeric)
                    Text(verbatim: "a, b, c").tag(RenameRules.Sequence.Style.lowercase)
                    Text(verbatim: "A, B, C").tag(RenameRules.Sequence.Style.uppercase)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Grid(alignment: .leading, verticalSpacing: PanelLayout.rowSpacing) {
                    if case .contents = model.scope { filters }
                    GridRow {
                        Picker("Sort by", selection: $model.options.order) {
                            if case .downloadedItems = model.scope {
                                Text("Download Order").tag(RenameInventory.Order.downloadOrder)
                            }
                            Text("Name").tag(RenameInventory.Order.name)
                            Text("Date Modified").tag(RenameInventory.Order.modified)
                            Text("Date Created").tag(RenameInventory.Order.created)
                            Text("File Size").tag(RenameInventory.Order.size)
                        }
                        Picker("Order", selection: $model.options.descending) {
                            Text("Ascending").tag(false)
                            Text("Descending").tag(true)
                        }
                    }
                }
                Divider()
                if model.options.mode == nil { editControls } else { sequenceControls }
            }
            .padding()
            .disabled(model.inventory == nil && model.failure == nil)
            previewTable.frame(height: PanelLayout.listHeight - PanelLayout.thumbnailEdge)
            if let preview = model.preview {
                summary(preview)
            }
            PanelBar(
                actionTitle: String(localized: "Rename", comment: "Rename panel action"),
                canRun: model.canRun, cancel: cancel
            ) {
                if model.canRun, let preview = model.preview { run(preview) }
            }
        }
        .frame(width: PanelLayout.wideWidth)
        .task(id: model.options) { await model.update() }
    }

    private var scopeLabel: Text {
        let count = model.preview?.plans.count ?? 0
        switch model.scope {
        case .contents(let folder): return Text("Contents of “\(folder.lastPathComponent)” (\(count))")
        case .folders: return Text("Selected folders (\(count))")
        case .downloadedItems(let targets): return Text("Downloaded files (\(targets.count))")
        }
    }

    private var filters: some View {
        GridRow {
            Picker("Items", selection: $model.options.includeFolders) {
                Text("Files Only").tag(false)
                Text("Files & Subfolders").tag(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Picker("Type", selection: $model.options.filter) {
                Text("All Types").tag(RenameInventory.Filter.all)
                if case .kind(let kind) = model.options.filter, model.inventory?.kinds.contains(kind) != true {
                    Text(MenuStrings.kind(kind)).tag(model.options.filter)
                }
                if case .fileExtension(let suffix) = model.options.filter,
                    model.inventory?.extensions.contains(suffix) != true
                {
                    Text(verbatim: "." + suffix).tag(model.options.filter)
                }
                if let inventory = model.inventory {
                    if !inventory.kinds.isEmpty { Divider() }
                    ForEach(inventory.kinds, id: \.self) { kind in
                        Text(MenuStrings.kind(kind)).tag(RenameInventory.Filter.kind(kind))
                    }
                    if !inventory.extensions.isEmpty { Divider() }
                    ForEach(inventory.extensions, id: \.self) { suffix in
                        Text(verbatim: "." + suffix).tag(RenameInventory.Filter.fileExtension(suffix))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var sequenceControls: some View {
        if model.options.mode == .numeric {
            HStack {
                NumberField(title: Text("Start at"), value: $model.options.sequence.start, range: Self.startRange)
                NumberField(title: Text("Step"), value: $model.options.sequence.step, range: Self.stepRange)
                Picker("Digits", selection: $model.options.sequence.padding) {
                    Text("None").tag(RenameRules.Sequence.Padding.none)
                    Text("Auto").tag(RenameRules.Sequence.Padding.automatic)
                    ForEach(2...10, id: \.self) { width in
                        Text(verbatim: String(width)).tag(RenameRules.Sequence.Padding.fixed(width))
                    }
                }
            }
        }
        HStack {
            TextField("Prefix", text: $model.options.sequence.prefix)
            TextField("Separator", text: $model.options.sequence.separator)
                .disabled(model.options.sequence.prefix.isEmpty)
        }
    }

    @ViewBuilder private var editControls: some View {
        HStack {
            TextField("Prefix", text: $model.options.choice.prefix)
            TextField("Suffix", text: $model.options.choice.suffix)
        }
        HStack {
            TextField("Find", text: $model.options.choice.find)
            TextField("Replace with", text: $model.options.choice.replacement)
                .disabled(model.options.choice.find.isEmpty)
        }
        HStack {
            Toggle("Add numbers", isOn: $model.options.choice.numbers)
            Toggle("Add date", isOn: $model.options.choice.addsDate)
            if model.options.choice.addsDate {
                Picker("Date", selection: $model.options.choice.date) {
                    Text("Created").tag(RenameRules.DateSource.creation)
                    Text("Photo taken (EXIF)").tag(RenameRules.DateSource.exif)
                }
            }
        }
        if model.options.choice.numbers {
            HStack {
                NumberField(title: Text("Start at"), value: $model.options.choice.start, range: Self.startRange)
                NumberField(title: Text("Step"), value: $model.options.choice.step, range: Self.stepRange)
                NumberField(title: Text("Digits"), value: $model.options.choice.digits, range: 1...9)
            }
        }
    }

    @ViewBuilder private var previewTable: some View {
        if let failure = model.failure {
            Label(failure, systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor).padding()
        } else if let preview = model.preview {
            Table(preview.plans) {
                TableColumn("Current Name") { Text($0.url.lastPathComponent) }
                TableColumn("New Name") { plan in
                    if preview.collisions.contains(plan.url) {
                        Label(plan.newName, systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                    } else {
                        Text(plan.newName)
                    }
                }
            }
            .overlay {
                if preview.plans.isEmpty { Text("No files to rename.").foregroundStyle(.secondary) }
            }
        } else {
            ProgressView()
        }
    }

    private func summary(_ preview: RenamePreview) -> some View {
        let changed = preview.changedCount
        return VStack(alignment: .leading, spacing: PanelLayout.unitSpacing) {
            Text(
                "To rename \(changed) · Unchanged \(preview.plans.count - changed) · Excluded \(preview.excluded) · Conflicts \(preview.collisions.count)"
            )
            .monospacedDigit()
            if case .downloadedItems = model.scope, preview.changes.count > changed {
                Text("Matching subtitles will also be renamed (\(preview.changes.count - changed)).")
            }
            if !preview.collisions.isEmpty {
                Label(
                    "Names are already in use. Change the sequence or filter, or refresh.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .symbolRenderingMode(.multicolor)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, PanelLayout.rowSpacing)
    }
}

extension RenamePlan: @retroactive Identifiable {
    public var id: URL { url }
}

/// One AI suggestion, editable before applying.
struct NameSuggestion: Identifiable {
    let url: URL
    var name = ""
    var isSelected = true
    var failure: String?

    var id: URL { url }

    var plan: RenamePlan? {
        let base = name.trimmingCharacters(in: .whitespaces)
        guard failure == nil, !base.isEmpty else { return nil }
        let pathExtension = url.pathExtension
        return RenamePlan(url: url, newName: pathExtension.isEmpty ? base : "\(base).\(pathExtension)")
    }
}

struct AIRenamePanel: View {
    let files: [URL]
    let cancel: () -> Void
    let run: ([RenamePlan]) -> Void

    @State private var suggestions: [NameSuggestion] = []
    @State private var finished = 0
    @State private var isSuggesting = true

    private static let developmentLanguage = "en"

    var body: some View {
        VStack(spacing: 0) {
            if isSuggesting {
                ProgressView(value: Double(finished), total: Double(max(files.count, 1))) {
                    Text("Suggesting names… \(finished) of \(files.count)")
                }
                .padding()
            }
            Table($suggestions) {
                TableColumn("") { $suggestion in
                    Toggle("Apply", isOn: $suggestion.isSelected)
                        .labelsHidden()
                        .accessibilityLabel(Text("Rename “\(suggestion.url.lastPathComponent)”"))
                        .disabled(suggestion.plan == nil)
                }
                .width(PanelLayout.thumbnailEdge / 2)
                TableColumn("Current Name") { $suggestion in Text(suggestion.url.lastPathComponent) }
                TableColumn("Suggested Name") { $suggestion in
                    if let failure = suggestion.failure {
                        Text(failure).foregroundStyle(.secondary)
                    } else {
                        TextField("Suggested Name", text: $suggestion.name)
                            .labelsHidden()
                    }
                }
            }
            .frame(height: PanelLayout.listHeight)
            .overlay {
                if files.isEmpty {
                    Text("No files to rename.")
                        .foregroundStyle(.secondary)
                }
            }
            PanelBar(
                actionTitle: String(localized: "Rename Selected", comment: "AI rename action"),
                canRun: !isSuggesting && !selectedPlans.isEmpty, cancel: cancel
            ) {
                run(selectedPlans)
            } accessory: {
                Button("Rename All") { run(suggestions.compactMap(\.plan)) }
                    .disabled(isSuggesting || suggestions.allSatisfy { $0.plan == nil })
            }
        }
        .frame(width: PanelLayout.wideWidth)
        .task { await suggest() }
    }

    private var selectedPlans: [RenamePlan] {
        suggestions.filter(\.isSelected).compactMap(\.plan)
    }

    private func suggest() async {
        suggestions = files.map { NameSuggestion(url: $0) }
        let language = Bundle.main.preferredLocalizations.first ?? Self.developmentLanguage
        for index in suggestions.indices {
            let url = suggestions[index].url
            do {
                suggestions[index].name = try await offMain {
                    try await AINaming.suggestedName(for: url, languageCode: language)
                }
            } catch is CancellationError {
                return
            } catch {
                suggestions[index].failure = UserMessages.describe(
                    EngineError.wrapping(error, path: url.path), file: url.lastPathComponent)
                suggestions[index].isSelected = false
            }
            finished += 1
        }
        isSuggesting = false
    }
}
