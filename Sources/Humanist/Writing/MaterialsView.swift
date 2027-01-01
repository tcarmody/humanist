import SwiftUI
import Writing

/// What was gathered for a section, or for the whole project.
struct MaterialsView: View {
    let desk: WritingDesk
    let projectID: UUID
    /// Nil for the whole project.
    let itemID: UUID?
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.openWindow) private var openWindow
    @State private var editing: UUID?
    /// How a list of references was matched.
    @State private var matched: String?

    var body: some View {
        if let project = desk.project(projectID) {
            let materials = project.materials(for: itemID)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Sources and Notes").font(.headline)
                    Spacer()
                    Menu("Add") {
                        Button("Note") { addNote() }
                        Button("References from a Word File…") { addReferences() }
                    }
                    .fixedSize()
                }
                if itemID == nil, !project.bookIDs.isEmpty {
                    Button("Show Books in Library") {
                        desk.shownInLibrary = projectID
                        openWindow(id: "library")
                    }
                    .help("List the project\u{2019}s books, to search or chat with only them")
                }
                if materials.isEmpty {
                    Text("Right-click a book in the library, or a mark in Notes and Highlights, and choose Add to Writing Project.")
                        .foregroundStyle(.secondary)
                }
                ForEach(materials) { material in
                    row(material).contextMenu { menu(material, in: project) }
                }
            }
            .alert("References Added", isPresented: Binding(
                get: { matched != nil }, set: { if !$0 { matched = nil } }
            ), presenting: matched) { _ in Button("OK") {} } message: { Text($0) }
        }
    }

    private func entry(_ material: ProjectMaterial) -> LibraryEntry? {
        material.bookID.flatMap { id in library.entries.first { $0.id == id } }
    }

    private func row(_ material: ProjectMaterial) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon(material))
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                switch material.kind {
                case .note:
                    if editing == material.id {
                        SavedField(
                            "Note", text: material.text.value, isLong: true, isFocused: true
                        ) { new in
                            desk.change(projectID) {
                                $0.change(material: material.id) { $0.text.set(new, by: desk.mac) }
                            }
                        }
                    } else {
                        Text(material.text.value.isEmpty ? "Empty note" : material.text.value)
                            .foregroundStyle(material.text.value.isEmpty ? .secondary : .primary)
                    }
                case .mark:
                    if let quote = material.quote { Text(quote).lineLimit(5) }
                    if !material.text.value.isEmpty { Text(material.text.value).italic() }
                    Text(name(material)).font(.caption).foregroundStyle(.secondary)
                case .source:
                    Text(material.quote ?? "")
                    if entry(material) == nil {
                        Text("Not in your library").font(.caption).foregroundStyle(.secondary)
                    }
                case .book, nil:
                    Text(name(material))
                    if entry(material) == nil {
                        Text("Not in your library").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { open(material) }
    }

    private func icon(_ material: ProjectMaterial) -> String {
        switch material.kind {
        case .mark: "highlighter"
        case .note: "note.text"
        case .source: entry(material) == nil ? "questionmark.square.dashed" : "book.closed"
        case .book, nil: "book.closed"
        }
    }

    private func name(_ material: ProjectMaterial) -> String {
        let entry = entry(material)
        return [entry?.title ?? material.title, entry?.author ?? material.author]
            .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    @ViewBuilder
    private func menu(_ material: ProjectMaterial, in project: WritingProject) -> some View {
        if material.kind == .note {
            Button(editing == material.id ? "Finish Editing" : "Edit Note") { open(material) }
        } else {
            Button("Open Book") { open(material) }.disabled(entry(material) == nil)
            if let source = material.sourceID, !project.outline.isEmpty {
                Divider()
                Button("Cite…") { cite(material, source, quote: nil) }
                if material.kind == .mark, let quote = material.quote, !quote.isEmpty {
                    Button("Quote and Cite") { cite(material, source, quote: quote) }
                }
            }
        }
        Menu("Move To") {
            SectionButtons(project: project) { item in
                desk.change(projectID) {
                    $0.change(material: material.id) { $0.item.set(item, by: desk.mac) }
                }
            }
        }
        Divider()
        Button("Remove from Project", role: .destructive) {
            desk.change(projectID) { $0.delete(material: material.id, by: desk.mac) }
        }
    }

    // MARK: - Actions

    private func open(_ material: ProjectMaterial) {
        if material.kind == .note {
            editing = editing == material.id ? nil : material.id
            return
        }
        guard let entry = entry(material) else { return }
        guard let markID = material.markID, let source = NotesModel.Source(entry) else {
            OpenRouter.open(entry.epubURL, openWindow: openWindow)
            return
        }
        Task {
            let marks = await NotesModel.read([source], from: .shared)
                .first { $0.entryID == entry.id }?.marks
            if let mark = marks?.first(where: { $0.id == markID }) {
                OpenRouter.openInReader(url: entry.epubURL, at: mark, openWindow: openWindow)
            } else {
                // The mark was deleted since.
                OpenRouter.open(entry.epubURL, openWindow: openWindow)
            }
        }
    }

    /// Where the cursor is in the draft. A quotation whose page is known
    /// needs no questions.
    private func cite(_ material: ProjectMaterial, _ source: UUID, quote: String?) {
        Task {
            var pages = ""
            if let mark = material.markID, let entry = entry(material) {
                pages = await desk.pages(of: mark, in: entry)
            }
            await desk.updateSources(of: projectID, onlyMissing: true)
            if quote != nil, !pages.isEmpty {
                desk.editor.cite(source, pages: pages, quote: quote)
            } else {
                desk.editor.citing = CiteRequest(source: source, pages: pages, quote: quote)
            }
        }
    }

    private func addNote() {
        let note = ProjectMaterial(.note, for: itemID, by: desk.mac)
        desk.change(projectID) { $0.add(note) }
        editing = note.id
    }

    private func addReferences() {
        let books = library.entries.map {
            References.Book(id: $0.id, title: $0.title, author: $0.author)
        }
        let byID = Dictionary(library.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        Task {
            do {
                guard let file = try await DraftFile.choose() else { return }
                let found = await Task.detached {
                    References.read(file.draft.blocks).map {
                        ($0, References.book(for: $0, in: books))
                    }
                }.value
                guard !found.isEmpty else {
                    matched = "No references were found in \u{201C}\(file.name)\u{201D}. Each should be a paragraph of its own, with a year."
                    return
                }
                desk.gather(found.map { reference, id in
                    let entry = id.flatMap { byID[$0] }
                    return ProjectMaterial(
                        .source, for: itemID, bookID: id, title: entry?.title,
                        author: entry?.author, quote: reference, by: desk.mac
                    )
                }, in: projectID)
                let owned = found.count { $0.1 != nil }
                matched = "\(found.count.formatted()) references, \(owned.formatted()) of them matched to books in your library."
            } catch {
                desk.failure = error.localizedDescription
            }
        }
    }
}
