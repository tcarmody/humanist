import AppKit
import SwiftUI
import Layout

/// How to install Surya 2.5. Humanist doesn't run the command itself:
/// it downloads and installs programs, so it stays in plain view.
struct Surya2SetupSheet: View {
    @Binding var isPresented: Bool
    /// Called once Surya 2.5 is found.
    var onReady: () -> Void

    @State private var isInstalled = Surya2Installation.detect() != nil
    @State private var checkedInVain = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Set Up Surya 2.5").font(.title2.bold())
            Text("Surya 2.5 reads whole pages on this Mac: columns, tables, headings and footnotes. On scanned books it is far more accurate than the built-in engines, and it's free. It is separate from the Surya that finds page layout, and doesn't change it.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Label("About 1.5 GB to download, and up to 6 GB of memory while it runs", systemImage: "arrow.down.circle")
                Label("Around 10 to 20 seconds a page on a recent Mac", systemImage: "clock")
                Label("It sometimes writes a wrong digit or repeats a passage, so check figures that matter", systemImage: "exclamationmark.triangle")
                Label("Free for personal use, research and small companies; larger ones need a licence from Datalab", systemImage: "doc.text")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            Divider()
            if isInstalled {
                Label("Surya 2.5 is installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Text("Paste this into Terminal. Everything goes into Humanist’s own folder, apart from uv, a Python installer, if you don’t have it yet. Needs a Mac with Apple silicon.")
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    Text(Surya2Installation.installCommand)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 110)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                HStack {
                    Button("Copy Command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            Surya2Installation.installCommand, forType: .string
                        )
                    }
                    Button("Open Terminal") {
                        NSWorkspace.shared.open(URL(
                            fileURLWithPath: "/System/Applications/Utilities/Terminal.app"
                        ))
                    }
                    Button("Check Again") {
                        isInstalled = Surya2Installation.detect() != nil
                        checkedInVain = !isInstalled
                    }
                }
                if checkedInVain {
                    Text("Surya 2.5 isn't complete yet. Wait for “Surya 2.5 is ready.” in Terminal.")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
            HStack {
                Spacer()
                if isInstalled {
                    Button("Use Surya 2.5") {
                        onReady()
                        isPresented = false
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Not Now") { isPresented = false }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(24)
        .frame(width: 560)
    }
}
