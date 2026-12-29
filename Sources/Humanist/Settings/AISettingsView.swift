import SwiftUI
import AI

/// Settings for the AI models that conversion and import use. Chat has
/// its own tab, `ChatSettingsView`, and API keys have theirs.
///
/// A new copy of the app starts in Private mode, which needs no setup and
/// sends nothing off the Mac.
struct AISettingsView: View {
    @StateObject private var vm = AISettingsViewModel()

    var body: some View {
        Form {
            modeSection
            if vm.isCloud { cloudSection }
            organizeSection
            Section {
                Button("Restore Defaults", role: .destructive) {
                    vm.resetToDefaults()
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical)
        .frame(width: 520)
        // Match the floor used by the other panes so switching tabs
        // doesn't shrink the Settings window.
        .frame(minHeight: 460)
    }

    @ViewBuilder
    private var modeSection: some View {
        Section("Processing") {
            Picker("Mode", selection: $vm.settings.processingMode) {
                Text("Private (this Mac only)").tag(ProcessingMode.privateLocal)
                Text("Cloud").tag(ProcessingMode.cloud)
            }
            .pickerStyle(.radioGroup)
            switch vm.settings.processingMode {
            case .privateLocal:
                caption("Books are converted on this Mac, and nothing leaves it.")
            case .cloud:
                caption("A cloud model can read whole pages when you pick one in the launcher's OCR Engine menu. Claude also fills in book details and reads the printed contents page when a PDF has no bookmarks, for a cent or two a book. Add your key in the API Keys tab.")
                if !vm.hasKeyForReader {
                    Label("There's no key for this reader yet, so pages will be read on this Mac.",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    @ViewBuilder
    private var cloudSection: some View {
        Section("Cloud") {
            Picker("Page reader", selection: $vm.settings.pageOCRProvider) {
                Text("Claude Sonnet 5.5, about 4¢ a page").tag(PageOCRProvider.claude)
                Text("Gemini 3.5 Flash-Lite, about ½¢ a page").tag(PageOCRProvider.gemini35FlashLite)
            }
            caption("Early print always uses Claude Sonnet, and manuscripts always use Claude Opus, at about 10¢ a page.")

            LabeledContent("Spending limit per book") {
                TextField(
                    "Spending limit per book",
                    value: $vm.spendingLimit,
                    format: .currency(code: "USD")
                )
                .labelsHidden()
                .frame(width: 90)
                .multilineTextAlignment(.trailing)
            }
            caption("When a book reaches the limit, its remaining pages are read on this Mac.")
        }
    }

    @ViewBuilder
    private var organizeSection: some View {
        Section("On this Mac") {
            Toggle("Organize books with Apple Intelligence",
                   isOn: $vm.settings.organizeBooks)
            caption("Labels chapters, picks a genre and lists topics as books are added. Free, and nothing leaves this Mac.")
            if case .unavailable(let reason) = AppleFoundationModelClient.availability {
                Label("Apple Intelligence isn't available: \(reason)",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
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
    AISettingsView()
}
