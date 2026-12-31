import AppKit
import Engine
import SwiftUI
import UniformTypeIdentifiers

struct AdvancedSettingsView: View {
    @Bindable var store: SettingsStore
    let jobs: JobCenter
    let supportDirectory: URL
    let rotateToken: () throws -> Void
    var openDiagnostics: (() -> Void)? = nil
    var reportIssue: (() -> Void)? = nil

    @State private var pendingImport: SettingsArchive?
    @State private var confirmsClearHistory = false
    @State private var confirmsReset = false
    @State private var status: String?
    @State private var failure: String?

    static func concurrencyOptions(saved: Int, processors: Int) -> [Int] {
        Array(1...processors) + (saved > processors ? [saved] : [])
    }

    private static let statusDuration: Duration = .seconds(3)

    var body: some View {
        Form {
            Section {
                Picker(selection: $store.settings.concurrencyLimit) {
                    Text("Automatic (\(Settings().effectiveConcurrency))", comment: "Default number of parallel jobs")
                        .tag(0)
                    ForEach(
                        Self.concurrencyOptions(
                            saved: store.settings.concurrencyLimit,
                            processors: ProcessInfo.processInfo.activeProcessorCount
                        ), id: \.self
                    ) { count in
                        Text(count, format: .number).tag(count)
                    }
                } label: {
                    Text("Files processed at once")
                    Text("Lower numbers leave more of your Mac free for other work.")
                }
            }
            Section {
                HStack {
                    Button("Export Settings…", action: exportSettings)
                    Button("Import Settings…", action: importSettings)
                }
            } header: {
                Text("Transfer Settings")
            } footer: {
                Text(
                    "Includes Finder menus, gestures, workflows and edited presets. Folder access, history, tokens and deletion preferences stay on this Mac."
                )
            }
            Section("Security") {
                LabeledContent {
                    Button("Create New Token", action: rotate)
                } label: {
                    Text("Finder menu token")
                    Text("Replaces the secret that the Finder extension uses to talk to MacEase.")
                }
            }
            Section("History") {
                LabeledContent {
                    Button("Clear History…", role: .destructive) { confirmsClearHistory = true }
                } label: {
                    Text("Undo history")
                    Text("After clearing, past operations can’t be undone.")
                }
            }
            Section {
                LabeledContent {
                    Button("Reset All Settings…", role: .destructive) { confirmsReset = true }
                } label: {
                    Text("Undo history and edited presets are kept.")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Troubleshooting") {
                if let openDiagnostics { Button("Open Diagnostics & Logs", action: openDiagnostics) }
                if let reportIssue { Button("Report Issue…", action: reportIssue) }
                LabeledContent("Logs") {
                    Button("Open Console", action: openConsole)
                }
                LabeledContent {
                    Button("Copy Diagnostics", action: copyDiagnostics)
                } label: {
                    Text("Diagnostics")
                    Text("Copies versions and health indicators to this Mac only. Logs are excluded.")
                }
            }
            if let status {
                Label(status, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
        .confirmationDialog(
            "Replace settings, workflows and edited presets?", isPresented: isPresent($pendingImport),
            titleVisibility: .visible, presenting: pendingImport
        ) { archive in
            Button("Import Settings", role: .destructive) {
                do {
                    let languageChanged = store.language != archive.language
                    try archive.apply(to: store, supportDirectory: supportDirectory)
                    status =
                        languageChanged
                        ? String(localized: "Settings imported. Reopen MacEase to change the language.")
                        : String(localized: "Settings imported.")
                } catch {
                    failure = error.localizedDescription
                }
            }
        } message: { _ in
            Text(
                "This replaces the portable settings on this Mac, including Finder menu shortcuts. Only import a file you trust."
            )
        }
        .confirmationDialog("Clear the undo history?", isPresented: $confirmsClearHistory) {
            Button("Clear History", role: .destructive, action: clearHistory)
        } message: {
            Text("Past operations can no longer be undone. Items in the Trash stay there.")
        }
        .confirmationDialog("Reset all settings?", isPresented: $confirmsReset) {
            Button("Reset", role: .destructive) {
                store.resetAll()
                status = String(localized: "All settings were reset.")
            }
        } message: {
            Text("All settings, including the Finder menu layout, return to their defaults.")
        }
        .alert("The action couldn’t be completed.", isPresented: isPresent($failure), presenting: failure) { _ in
            Button("OK") {}
        } message: { text in
            Text(text)
        }
        .task(id: status) {
            guard status != nil else { return }
            do {
                try await Task.sleep(for: Self.statusDuration)
                status = nil
            } catch {
                // A newer status replaced this one.
            }
        }
    }

    private func exportSettings() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "MacEase.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SettingsArchive(store: store, supportDirectory: supportDirectory).write(to: url)
            status = String(localized: "Settings exported.")
        } catch {
            failure = error.localizedDescription
        }
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            pendingImport = try SettingsArchive.read(from: url)
        } catch {
            failure = String(localized: "Choose a valid settings file exported by this version of MacEase.")
        }
    }

    private func rotate() {
        do {
            try rotateToken()
            status = String(localized: "A new token was created.")
        } catch {
            failure = error.localizedDescription
        }
    }

    private func clearHistory() {
        Task {
            do {
                try await jobs.engine.history.clear()
                status = String(localized: "History cleared.")
            } catch {
                failure = UserMessages.describeHistoryError(error)
            }
            await jobs.refreshRecent()
        }
    }

    private func openConsole() {
        if !Diagnostics.openConsole() { failure = String(localized: "Console can’t be found.") }
    }

    private func copyDiagnostics() {
        Task {
            let snapshot = await DiagnosticsSnapshot.capture(history: jobs.engine.history)
            if snapshot.diagnostics.copy() {
                status = String(localized: "Diagnostics copied to the clipboard.")
            } else {
                failure = String(localized: "The clipboard could not be updated. Try again.")
            }
        }
    }
}

@MainActor
enum Diagnostics {
    static func openConsole() -> Bool {
        guard let console = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Console") else {
            return false
        }
        NSWorkspace.shared.openApplication(at: console, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}
