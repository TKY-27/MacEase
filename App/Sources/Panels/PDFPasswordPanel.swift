import Engine
import SwiftUI

struct PDFPasswordPanel: View {
    let session: PDFPasswordSession
    let close: () -> Void
    let run: (String) async throws -> Void
    @State private var password = ""
    @State private var confirmation = ""
    @State private var failure: String?
    @State private var submission: Task<Void, Never>?

    private var canRun: Bool {
        if session.requiresPassword { return !password.isEmpty }
        return session.isEncrypted || (PDFPasswordSession.acceptsNewPassword(password) && password == confirmation)
    }

    var body: some View {
        PanelForm(
            actionTitle: session.isEncrypted ? String(localized: "Remove Password") : String(localized: "Add Password"),
            canRun: canRun && submission == nil, cancel: close
        ) {
            failure = nil
            submission = Task {
                defer { submission = nil }
                do {
                    try await run(password)
                    close()
                } catch {
                    guard !Task.isCancelled else { return }
                    failure = UserMessages.describe(
                        EngineError.wrapping(error, path: session.source.path), file: session.source.lastPathComponent)
                }
            }
        } content: {
            Section {
                Text(session.source.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } header: {
                Text("File")
            }
            Section {
                if session.requiresPassword {
                    SecureField("Current password", text: $password)
                } else if !session.isEncrypted {
                    SecureField("New password", text: $password)
                    SecureField("Confirm password", text: $confirmation)
                    Text("Use 1–32 printable ASCII characters.")
                        .foregroundStyle(.secondary)
                    Text(
                        "PDF passwords use older 128-bit RC4 encryption. For stronger protection, use Encrypt or Decrypt…."
                    )
                    .foregroundStyle(.secondary)
                } else {
                    Text("Remove the PDF’s editing and printing restrictions.")
                }
                if let failure {
                    Text(failure).foregroundStyle(.red)
                }
            }
            .disabled(submission != nil)
        }
        .onDisappear {
            submission?.cancel()
            password = ""
            confirmation = ""
        }
    }
}
