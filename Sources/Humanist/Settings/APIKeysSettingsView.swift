import SwiftUI
import AI

/// Dedicated Settings tab for API-key entry. Lives separately from
/// the AI tab because keys are sensitive credentials that benefit
/// from a focused, single-purpose surface — you're not casually
/// configuring features; you're pasting a secret into the
/// Keychain.
///
/// Each key has a Test button: a one-token Haiku call for Anthropic, and
/// the free model list for Gemini.
///
/// Reuses `AISettingsViewModel`'s key-related state — the model
/// is lightweight enough that owning a separate instance per tab
/// is fine. Each instance reads the Keychain on init, so the two
/// tabs stay consistent through normal navigation.
struct APIKeysSettingsView: View {
    @StateObject private var vm = AISettingsViewModel()

    var body: some View {
        Form {
            Section("Privacy") {
                Text("Keys are stored in the macOS Keychain — encrypted at rest, scoped to your user, never written to disk in plaintext or persisted alongside the app's other settings. You only need the ones you want to use. The launcher's OCR Engine menu shows a cloud reader once its key is here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Anthropic (Claude)") {
                anthropicEntry
                if let result = vm.testResult {
                    switch result {
                    case .success(let msg):
                        Label(msg, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                    case .failure(let msg):
                        Label(msg, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
                caption("For reading pages with Claude, including early print and manuscripts, and for filling in book details in Cloud mode. Get one at console.anthropic.com.")
            }

            Section("Google AI Studio (Gemini)") {
                geminiEntry
                testResultRow(vm.geminiTestResult)
                caption("For reading pages with Gemini 3.5 Flash-Lite. Get one at aistudio.google.com. Testing it is free.")
            }
        }
        .formStyle(.grouped)
        .padding(.vertical)
        .frame(width: 520)
        .frame(minHeight: 460)
    }

    // MARK: - Entry rows

    @ViewBuilder
    private var anthropicEntry: some View {
        HStack {
            SecureField(
                vm.hasAPIKey ? "•••• stored — paste to replace ••••" : "sk-ant-…",
                text: $vm.pendingAPIKey
            )
            Button(vm.hasAPIKey ? "Replace" : "Save") {
                vm.commitAPIKey()
            }
            .disabled(vm.pendingAPIKey.isEmpty)
            if vm.hasAPIKey {
                Button("Remove", role: .destructive) {
                    vm.deleteAPIKey()
                }
                Button("Test") {
                    Task { await vm.testConnection() }
                }
            }
        }
    }

    @ViewBuilder
    private var geminiEntry: some View {
        HStack {
            SecureField(
                vm.hasGeminiKey
                    ? "•••• stored — paste to replace ••••"
                    : "AIza…",
                text: $vm.pendingGeminiKey
            )
            Button(vm.hasGeminiKey ? "Replace" : "Save") {
                vm.commitGeminiKey()
            }
            .disabled(vm.pendingGeminiKey.isEmpty)
            if vm.hasGeminiKey {
                Button("Remove", role: .destructive) {
                    vm.deleteGeminiKey()
                }
                Button("Test") {
                    Task { await vm.testGeminiConnection() }
                }
            }
        }
    }

    /// Render the inline success / failure status line for any
    /// provider's Test Connection result. Hidden when no test
    /// has fired yet.
    @ViewBuilder
    private func testResultRow(
        _ result: AISettingsViewModel.TestResult?
    ) -> some View {
        if let result {
            switch result {
            case .success(let msg):
                Label(msg, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
            case .failure(let msg):
                Label(msg, systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
            }
        }
    }

    @ViewBuilder
    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

#Preview {
    APIKeysSettingsView()
}
