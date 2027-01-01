import SwiftUI

/// Takes files dropped on the Library window, and shows the Welcome sheet
/// there.
struct LibraryDropTarget: ViewModifier {
    @Binding var isTargeted: Bool
    @EnvironmentObject private var conversion: ConversionDesk
    /// Waiting for an answer.
    @State private var pdfs: [URL] = []
    @State private var isAsking = false
    @State private var isUnknown = false
    /// Adds EPUBs, and PDFs as they are. Folders too.
    let add: ([URL]) -> Void

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { files, _ in
                take(LibraryDrop(files))
            } isTargeted: { isTargeted = $0 }
            .alert(question, isPresented: $isAsking) {
                Button("Convert to EPUB") { conversion.convert(pdfs, in: .queue) }
                    .keyboardShortcut(.defaultAction)
                Button(pdfs.count == 1 ? "Keep as PDF" : "Keep as PDFs") { add(pdfs) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("An EPUB has text that fits the window, and you can chat about it. A PDF keeps its pages as they are.")
            }
            .alert("Nothing to Add", isPresented: $isUnknown) {
                Button("OK") {}
            } message: {
                Text("Humanist takes EPUBs, PDFs, Word files, web pages, RTF, ODT, Markdown and plain text.")
            }
            .sheet(isPresented: $conversion.showsWelcome) {
                WelcomeSheet(isPresented: $conversion.showsWelcome)
            }
    }

    private var question: String {
        pdfs.count == 1
            ? "Convert \u{201C}\(pdfs[0].lastPathComponent)\u{201D} to EPUB?"
            : "Convert \(pdfs.count) PDFs to EPUB?"
    }

    private func take(_ drop: LibraryDrop) -> Bool {
        if drop.isEmpty { isUnknown = true }
        if !drop.books.isEmpty { add(drop.books) }
        conversion.convert(drop.documents, in: .queue)
        if !drop.pdfs.isEmpty {
            pdfs = drop.pdfs
            isAsking = true
        }
        return !drop.isEmpty
    }
}
