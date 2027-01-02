import SwiftUI
import Layout
import OCR

/// First-run welcome sheet. Presented automatically when
/// `@AppStorage(welcomeShownKey)` is false; the user dismisses it
/// by clicking "Got it" (which flips the flag) or by opening
/// Settings (which also flips the flag — there's nothing to come
/// back to). Help > Show Welcome reopens it on demand without
/// resetting the flag.
///
/// Content is intentionally short: what Humanist is for, where to
/// start, and the optional parts to set up.
struct WelcomeSheet: View {
    /// `@AppStorage` key the sheet flips on dismiss. Same key is
    /// used by `HumanistApp` to decide whether to present on launch.
    static let welcomeShownKey = "humanist.welcomeShown"

    @Binding var isPresented: Bool
    @AppStorage(welcomeShownKey) private var welcomeShown: Bool = false
    @Environment(\.openSettings) private var openSettings
    @State private var showingSurya2Setup = false
    @State private var showingTesseractSetup = false
    @State private var surya2Installed = Surya2Installation.detect() != nil

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    quickStart
                    Divider()
                    suryaSection
                    Divider()
                    tesseractSection
                    Divider()
                    cloudSection
                    Divider()
                    privacyNote
                }
                .padding(28)
            }
            footerBar
        }
        .frame(width: 560, height: 600)
    }

    // MARK: - Sections

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Welcome to Humanist")
                .font(.largeTitle.bold())
            Text("Read, search and annotate your books and papers, and write with them beside you.")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var quickStart: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick start").font(.headline)
            bullet(
                systemImage: "books.vertical",
                title: "Fill your library",
                detail: "Drop EPUBs, PDFs, Word files or whole folders on the Library window. A PDF can stay as it is or become an EPUB."
            )
            bullet(
                systemImage: "book",
                title: "Read and take notes",
                detail: "Double-click a book to read it. Your highlights and notes from all books are together in Notes and Highlights (\u{2318}6)."
            )
            bullet(
                systemImage: "magnifyingglass",
                title: "Search and ask",
                detail: "Search inside all your books (\u{21E7}\u{2318}L), or chat about one of them or all of them."
            )
            bullet(
                systemImage: "pencil.and.outline",
                title: "Write",
                detail: "Plan and write essays and books in the Writing window (\u{2318}7), with your sources beside the text."
            )
            bullet(
                systemImage: "doc.text.viewfinder",
                title: "Convert many books at once",
                detail: "The converter (\u{2318}1) has the options for scans, languages and output files."
            )
        }
    }

    @ViewBuilder
    private var suryaSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Better scans (Surya 2.5)").font(.headline)
                Text(surya2Installed ? "ready" : "optional")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(surya2Installed ? Color.green : Color.gray, in: Capsule())
            }
            Text("Humanist reads scans with Apple's built-in text recognition. Surya 2.5 reads whole pages more accurately, including columns and tables. It's free and runs on this Mac, at around 10 to 20 seconds a page.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !surya2Installed {
                Button("Set up Surya 2.5…") {
                    showingSurya2Setup = true
                }
                .buttonStyle(.bordered)
                .sheet(isPresented: $showingSurya2Setup, onDismiss: {
                    surya2Installed = Surya2Installation.detect() != nil
                }) {
                    Surya2SetupSheet(
                        isPresented: $showingSurya2Setup, readyLabel: "Done"
                    ) {}
                }
            }
        }
    }

    @ViewBuilder
    private var tesseractSection: some View {
        let installed = TesseractOCREngine.detect() != nil
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Classical OCR (Tesseract)").font(.headline)
                if installed {
                    Text("ready")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green, in: Capsule())
                } else {
                    Text("optional")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.gray, in: Capsule())
                }
            }
            Text("Tesseract specializes in classical scripts — polytonic Greek, classical Latin, Hebrew, and other languages where Apple Vision tends to drop diacritics. Humanist uses it on the lines Vision wasn't sure about.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !installed {
                Text("Without Tesseract, you'll fall back to Apple Vision — fine for modern English material, less accurate on classical or ancient texts.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Set up Tesseract…") {
                    showingTesseractSetup = true
                }
                .buttonStyle(.bordered)
                .sheet(isPresented: $showingTesseractSetup) {
                    TesseractSetupSheet(isPresented: $showingTesseractSetup)
                }
            }
        }
    }

    @ViewBuilder
    private var cloudSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Cloud features").font(.headline)
                Text("optional, off by default")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("In Cloud mode, Claude or Gemini can read whole pages. It suits hard scripts, dense scholarly layouts, early print and handwriting. You need your own API key from Anthropic or Google.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            bullet(
                systemImage: "dollarsign.circle",
                title: "You set the limit",
                detail: "The queue shows an estimated cost before a book starts, and no book spends more than the limit you set in Settings."
            )
        }
    }

    @ViewBuilder
    private var privacyNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Private mode is the default", systemImage: "lock.shield")
                .font(.headline)
            Text("With Private mode (the default), every page is read on this Mac and nothing leaves it. Cloud models are used only after you choose Cloud in Settings.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var footerBar: some View {
        HStack {
            Button("Open Settings…") {
                welcomeShown = true
                isPresented = false
                openSettings()
            }
            Spacer()
            Button("Got it") {
                welcomeShown = true
                isPresented = false
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(16)
        .background(HumanistTheme.bar)
    }

    // MARK: - Bullet helper

    @ViewBuilder
    private func bullet(systemImage: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .frame(width: 24, height: 24, alignment: .center)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
