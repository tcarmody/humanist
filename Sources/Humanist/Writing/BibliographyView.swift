import SwiftUI
import Writing

/// What the draft cites, by author. It follows the text by itself.
struct BibliographyView: View {
    /// Its row in the outline.
    static let rowID = UUID(uuidString: "B1B11093-0000-4000-8000-000000000001")!

    let desk: WritingDesk
    let project: WritingProject
    @AppStorage("writing.bibliography.complete") private var isComplete = false
    @State private var editing: CitedSource?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let entries = project.bibliography(of: desk.citations(in: project.id), isComplete: isComplete)
        VStack(spacing: 0) {
            HStack {
                Toggle("Include sources that aren\u{2019}t cited", isOn: $isComplete)
                Spacer()
                Button("Copy") { Self.copy(entries) }
                    .disabled(entries.isEmpty)
                    .help("Copy the list with its italics")
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.bar)
            Divider()
            if entries.isEmpty {
                ContentUnavailableView(
                    "Nothing Cited Yet", systemImage: "books.vertical",
                    description: Text("Cite a source with ⌥⌘C while you write, and it is listed here.")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        Text("Bibliography").font(.title2.bold())
                        ForEach(entries) { entry in row(entry) }
                    }
                    .frame(maxWidth: 620, alignment: .leading)
                    .padding(32)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .sheet(item: $editing) { SourceFormsSheet(desk: desk, projectID: project.id, source: $0) }
    }

    private func row(_ entry: WritingProject.BibliographyEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(AttributedString(entry.text))
                .font(.system(.body, design: .serif))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.count == 0 ? "Not cited" : entry.count == 1 ? "Cited once" : "Cited \(entry.count.formatted()) times")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            Button("Edit…") { editing = project.sources[entry.id] }
                .controlSize(.small)
                .help("Correct how this source is written")
        }
        .contextMenu {
            Button("Edit…") { editing = project.sources[entry.id] }
            Button("Open Book") { desk.openSource(entry.id, pages: "", openWindow: openWindow) }
        }
    }

    private static func copy(_ entries: [WritingProject.BibliographyEntry]) {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        }
        let html = entries.map { entry in
            "<p style=\"margin-left:.5in;text-indent:-.5in\">" + entry.text.map {
                $0.look.contains(.italic) ? "<i>\(escaped($0.text))</i>" : escaped($0.text)
            }.joined() + "</p>"
        }.joined()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("<meta charset=\"utf-8\">" + html, forType: .html)
        pasteboard.setString(
            entries.map { $0.text.map(\.text).joined() }.joined(separator: "\n"), forType: .string
        )
    }
}

/// The three ways a source is written, to correct.
private struct SourceFormsSheet: View {
    let desk: WritingDesk
    let projectID: UUID
    let source: CitedSource
    @State private var forms: SourceForms
    @Environment(\.dismiss) private var dismiss

    init(desk: WritingDesk, projectID: UUID, source: CitedSource) {
        self.desk = desk
        self.projectID = projectID
        self.source = source
        _forms = State(initialValue: source.forms)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("How This Source Is Written").font(.headline)
            field("First note", $forms.note)
            field("Later notes", $forms.short)
            field("Bibliography", $forms.entry)
            Text(verbatim: "Put asterisks around what goes in italics: *Orality and Literacy*. Leave out the page and the last period of a note. If a colon comes before the page, as with a journal article, end the first note with it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Use Humanist\u{2019}s") { forms = source.found.value }
                    .disabled(forms == source.found.value)
                    .help("Go back to what Humanist makes of the book or the reference")
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    let forms = SourceForms(
                        note: Self.trimmed(forms.note), short: Self.trimmed(forms.short),
                        entry: Self.trimmed(forms.entry)
                    )
                    desk.change(projectID) {
                        $0.setOwnForms(forms == source.found.value ? nil : forms, of: source.id, by: desk.mac)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled([forms.note, forms.short, forms.entry].contains { Self.trimmed($0).isEmpty })
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            TextField(title, text: text, axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...5)
        }
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
