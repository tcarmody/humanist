import SwiftUI
import UniformTypeIdentifiers
import Writing

/// Saves a project, or a part of it, as a Word file or an EPUB.
struct ExportDraftSheet: View {
    struct Request: Identifiable {
        let id = UUID()
        let project: WritingProject
        let section: UUID?
    }

    enum FileFormat: String, CaseIterable {
        case word, epub

        var name: String { self == .word ? "Word" : "EPUB" }
        var suffix: String { self == .word ? "docx" : "epub" }
    }

    let desk: WritingDesk
    let request: Request
    @AppStorage("writing.export.format") private var format = FileFormat.word
    @State private var wholeProject: Bool
    @State private var unwritten = WritingProject.Unwritten.titleAndSynopsis
    @State private var bibliography = WritingProject.BibliographyChoice.cited
    @AppStorage("writing.export.numbers") private var isNumbered = true
    @AppStorage("writing.export.contents") private var hasContents = true
    @State private var failure: String?
    @State private var cover: ProjectCover
    @Environment(\.dismiss) private var dismiss

    init(desk: WritingDesk, request: Request) {
        self.desk = desk
        self.request = request
        _wholeProject = State(initialValue: request.section == nil)
        _cover = State(initialValue: ProjectCover.stored(for: request.project))
    }

    private var project: WritingProject { request.project }
    private var isBook: Bool { project.form == .book }

    private var sectionTitle: String? {
        request.section.flatMap { project.items[$0]?.title.value }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export").font(.headline)
            Form {
                Picker("File", selection: $format) {
                    ForEach(FileFormat.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                if let sectionTitle {
                    Picker("Export", selection: $wholeProject) {
                        Text("Whole project").tag(true)
                        Text(sectionTitle.isEmpty ? "This section" : "\u{201C}\(sectionTitle)\u{201D}").tag(false)
                    }
                }
                Picker("Sections without text", selection: $unwritten) {
                    Text("Title and synopsis").tag(WritingProject.Unwritten.titleAndSynopsis)
                    Text("Title only").tag(WritingProject.Unwritten.title)
                    Text("Leave out").tag(WritingProject.Unwritten.leaveOut)
                }
                if !project.sources.isEmpty {
                    Picker("Bibliography", selection: $bibliography) {
                        Text("What is cited").tag(WritingProject.BibliographyChoice.cited)
                        Text("All the project\u{2019}s sources").tag(WritingProject.BibliographyChoice.all)
                        Text("None").tag(WritingProject.BibliographyChoice.none)
                    }
                }
                if isBook {
                    Toggle("Number the chapters", isOn: $isNumbered)
                    if wholeProject { Toggle("List of contents", isOn: $hasContents) }
                }
            }
            if format == .epub { CoverPicker(cover: $cover, title: title, author: project.author.value) }
            Text(hint)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Export…") { export() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    /// Of what is exported.
    private var title: String {
        wholeProject ? project.title.value : sectionTitle ?? project.title.value
    }

    private var hint: String {
        switch format {
        case .word where isBook && wholeProject && hasContents:
            "If Word asks to update the fields when it opens the file, answer Yes, and it fills in the page numbers of the contents."
        case .word: "Google Docs, Scrivener and Ulysses open Word files too."
        case .epub: "For reading on a phone, a tablet or an e-reader, or in your Humanist library."
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format.suffix) ?? .data]
        panel.nameFieldStringValue = (title.isEmpty ? "Untitled" : title)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-") + "." + format.suffix
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let manuscript = project.manuscript(
                of: wholeProject ? nil : request.section,
                texts: try desk.store.texts(in: project.id).mapValues(\.blocks),
                unwritten: unwritten, isNumbered: isNumbered, hasContents: hasContents,
                bibliography: bibliography
            )
            switch format {
            case .word: try WordWriter.write(manuscript, to: url)
            case .epub:
                try BookWriter.write(
                    manuscript, cover: cover.jpeg(title: title, author: project.author.value), to: url
                )
                cover.keep()
            }
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
