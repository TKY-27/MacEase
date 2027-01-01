import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FinderBackgroundSettingsSection: View {
    var store = FinderBackgroundStore.shared

    private static let previewSize = CGSize(width: 64, height: 40)
    private static let previewCorner: CGFloat = 6
    private static let appearance = URL(
        string: "x-apple.systempreferences:com.apple.Appearance-Settings.extension")

    var body: some View {
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    if let preview = store.preview {
                        Image(nsImage: preview)
                            .resizable()
                            .scaledToFill()
                            .frame(width: Self.previewSize.width, height: Self.previewSize.height)
                            .clipShape(.rect(cornerRadius: Self.previewCorner))
                            .accessibilityHidden(true)
                    }
                    Button("Choose Image…", action: chooseImage)
                }
            } label: {
                Text("Background image")
            }
            Picker("Crop image to", selection: size) {
                Text("Full screen").tag(FinderBackgroundStore.PictureSize.screen)
                Text("Front Finder window").tag(FinderBackgroundStore.PictureSize.window)
            }
            Toggle(isOn: frosted) {
                Text("Frosted glass effect")
                Text("Softens and lightens the image so file names stay readable.")
            }
            ForEach(store.folders) { folder in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(folder.url.lastPathComponent, systemImage: "folder")
                        Text(verbatim: folder.url.path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    Spacer()
                    Button("Open in Finder") { NSWorkspace.shared.open(folder.url) }
                    Button("Remove") { Task { await store.remove(folder) } }
                }
            }
            HStack {
                Button("Add Folders…", action: addFolders).disabled(!store.hasImage || store.isDamaged)
                if store.isDamaged {
                    Button("Start Over") { store.startOver() }
                } else if store.hasImage || !store.folders.isEmpty {
                    Button("Remove Image and Backgrounds") { Task { await store.removeAll() } }
                }
                if store.busy { ProgressView().controlSize(.small) }
                if store.checking { Text("Checking…").foregroundStyle(.secondary) }
            }
            if let failure = store.failure {
                Label {
                    Text(verbatim: failure)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .foregroundStyle(.secondary)
            }
        } header: {
            Text("Folder Backgrounds")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    "Shows the image in the folders you add, in Icon view only. The image keeps its proportions and is cropped from the center. Reopen a folder’s window to see changes."
                )
                Text(
                    "Removing a background brings back Finder’s default look. To also clear the folder’s saved setting, choose View > Show View Options in Finder and set Background to Default."
                )
                Text(
                    "In the active window, Finder’s sidebar picks up the image’s colors through Liquid Glass. macOS controls the glass style for all apps."
                )
                Button("Open Appearance Settings") { SystemSettingsPane.open(Self.appearance) }
                    .buttonStyle(.link)
            }
        }
        .disabled(store.busy)
    }

    private var size: Binding<FinderBackgroundStore.PictureSize> {
        Binding {
            store.size
        } set: { size in
            Task { await store.setPictureSize(size) }
        }
    }

    private var frosted: Binding<Bool> {
        Binding {
            store.frosted
        } set: { frosted in
            Task { await store.setFrosted(frosted) }
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await store.chooseImage(url) }
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        panel.message = String(
            localized: "Finder saves the background setting for each folder. Your files aren’t changed.")
        guard panel.runModal() == .OK else { return }
        Task { await store.add(panel.urls) }
    }
}
