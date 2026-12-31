import MenuCatalog
import SwiftUI

struct FinderGestureEditor: View {
    typealias Slot = FinderGestureSettings.Slot
    let file: MenuFile
    @Binding var settings: FinderGestureSettings
    @State private var kind: FileKind? = .image
    @State private var highlighted: Int?
    private static let directions: [LocalizedStringKey] = [
        "Up", "Upper Right", "Lower Right", "Down", "Lower Left", "Upper Left",
    ]

    var body: some View {
        let urls = samples
        let choices = FinderQuickMenu.radialNodes(
            file: file, urls: urls, nodes: FinderQuickMenu.actions(file: file, urls: urls), settings: settings)
        let entries = file.entries.filter {
            $0.op != .archiveHatchExtract && (kind == nil || $0.kind == kind || ($0.kind == .any && kind != .folder))
        }
        let groups = Dictionary(grouping: entries, by: \.resolvedGroupID).values.sorted {
            ($0.first?.path.first ?? "").localizedStandardCompare($1.first?.path.first ?? "") == .orderedAscending
        }
        Picker("File type", selection: $kind) {
            ForEach(FileKind.menuOrder, id: \.self) { category in
                Text(verbatim: category == .any ? String(localized: "Other Files") : file.kindTitle(category))
                    .tag(Optional(category))
            }
            Text("Mixed Selection").tag(FileKind?.none)
        }
        .onChange(of: kind) { highlighted = nil }
        ForEach(Self.directions.indices, id: \.self) { index in
            LabeledContent {
                Menu {
                    Button("Automatic") { assign(.automatic, at: index) }
                    Button("Empty") { assign(.empty, at: index) }
                    Button("MacEase Menu") { assign(.menu, at: index) }
                    Divider()
                    ForEach(groups.indices, id: \.self) { groupIndex in
                        let group = groups[groupIndex]
                        if let entry = group.first, let title = entry.path.first {
                            if group.count == 1 {
                                Button(entry.path.joined(separator: " › ")) {
                                    assign(.entry(entry.op, entry.preset), at: index)
                                }
                            } else {
                                Menu(title) {
                                    ForEach(group, id: \.self) { leaf in
                                        Button(leaf.path.last ?? title) {
                                            assign(.entry(leaf.op, leaf.preset), at: index)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    ForEach(file.commands, id: \.group) { row in
                        if let command = row.command, command != .update,
                            command != .newFile || kind == .folder,
                            command != .openTerminal || kind != nil
                        {
                            if let leaves = row.leaves {
                                ForEach(leaves, id: \.preset) { leaf in
                                    Button(row.title + " › " + leaf.title) {
                                        assign(.command(command, leaf.preset), at: index)
                                    }
                                }
                            } else {
                                Button(row.title) { assign(.command(command, nil), at: index) }
                            }
                        }
                    }
                } label: {
                    Text(verbatim: title(settings[kind][index])).lineLimit(1)
                }
                .accessibilityLabel(Text(Self.directions[index]))
                .accessibilityValue(Text(verbatim: title(settings[kind][index])))
            } label: {
                Text(Self.directions[index])
            }
        }
        Button("Reset This File Type") {
            settings[kind] = FinderGestureSettings.automatic
            highlighted = nil
        }
        .disabled(settings[kind] == FinderGestureSettings.automatic)
        Text("Drag from the center to try the menu. No files will change. Unavailable actions stay blank.")
            .font(.callout).foregroundStyle(.secondary)
        Text(verbatim: urls.map(\.lastPathComponent).joined(separator: ", "))
            .font(.caption).foregroundStyle(.secondary)
        GeometryReader { frame in
            let scale = min(settings.size.scale, frame.size.width / 396)
            let diameter = 396 * scale
            RadialChoices(nodes: choices, highlighted: highlighted)
                .scaleEffect(scale)
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let x = drag.location.x / scale - 198
                            let y = drag.location.y / scale - 198
                            highlighted = FinderRadialMenu.segment(x: x, y: y, count: choices.count)
                                .flatMap { choices[$0] == nil ? nil : $0 }
                        }
                        .onEnded { _ in highlighted = nil }
                )
                .frame(maxWidth: .infinity)
        }
        .frame(height: 396 * settings.size.scale)
    }

    private func assign(_ slot: Slot, at index: Int) {
        settings[kind][index] = slot
        highlighted = nil
    }

    private func title(_ slot: Slot) -> String {
        switch slot {
        case .automatic: return String(localized: "Automatic")
        case .empty: return String(localized: "Empty")
        case .menu: return String(localized: "MacEase Menu")
        case .entry(let op, let preset):
            if let entry = file.entries.first(where: { $0.op == op && $0.preset == preset }) {
                return entry.path.joined(separator: " › ")
            }
        case .command(let command, let preset):
            if let row = file.commands.first(where: { $0.command == command }) {
                guard let preset else { return row.title }
                if let leaf = row.leaves?.first(where: { $0.preset == preset }) {
                    return row.title + " › " + leaf.title
                }
            }
        }
        return String(localized: "Unavailable")
    }

    private var samples: [URL] {
        switch kind {
        case .folder: return [URL(filePath: "/Folder/", directoryHint: .isDirectory)]
        case .none: return [URL(filePath: "/Photo.png"), URL(filePath: "/Movie.mov")]
        case .image: return [URL(filePath: "/Photo.png")]
        case .video: return [URL(filePath: "/Movie.mov")]
        case .audio: return [URL(filePath: "/Audio.wav")]
        case .text: return [URL(filePath: "/Text.txt")]
        case .archive: return [URL(filePath: "/Archive.zip")]
        default: return [URL(filePath: "/Sample." + (kind?.pathExtensions.first ?? "bin"))]
        }
    }
}
