import SwiftUI
import UniformTypeIdentifiers
import Writing

/// A file that was read and is about to be imported.
struct DraftFile: Identifiable {
    let id = UUID()
    let name: String
    let draft: WordReader.Draft

    /// Ask for a Word file and read it. Nil if none was chosen.
    @MainActor
    static func choose() async throws -> DraftFile? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
        panel.message = "Choose a Word file. From Google Docs, download the document as Microsoft Word first."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let draft = try await Task.detached { try WordReader.read(url) }.value
        return DraftFile(name: url.deletingPathExtension().lastPathComponent, draft: draft)
    }
}

/// Decides how a Word file becomes an outline.
struct ImportDraftSheet: View {
    let desk: WritingDesk
    let file: DraftFile
    let project: WritingProject?
    let section: UUID?
    /// Gets the project it was added to.
    let onDone: (UUID) -> Void

    private enum Destination: Hashable { case newProject, project, section }

    @State private var destination: Destination
    /// Nil for the whole file.
    @State private var part: UUID?
    @State private var depth = 3
    @State private var asSynopses = false
    /// The file taken apart, `depth` levels deep.
    @State private var sections: [DraftSection] = []
    @State private var title: String?
    @Environment(\.dismiss) private var dismiss

    init(
        desk: WritingDesk, file: DraftFile, project: WritingProject?, section: UUID?,
        onDone: @escaping (UUID) -> Void
    ) {
        self.desk = desk
        self.file = file
        self.project = project
        self.section = section
        self.onDone = onDone
        _destination = State(initialValue: project == nil ? .newProject
            : section == nil ? .project : .section)
        let (title, sections) = Self.read(file, depth: 3)
        _title = State(initialValue: title)
        _sections = State(initialValue: sections)
    }

    private static func read(_ file: DraftFile, depth: Int) -> (String?, [DraftSection]) {
        let whole = DraftSection.withoutTitle(
            DraftSection.sections(of: file.draft.blocks, depth: depth + 1)
        )
        // A single top heading is the file's title, and doesn't use up a
        // level.
        return whole.title != nil ? (whole.title, whole.sections)
            : (nil, DraftSection.sections(of: file.draft.blocks, depth: depth))
    }

    /// What will be added.
    private var chosen: [DraftSection] {
        guard let part, let found = sections.flatMap(\.all).first(where: { $0.id == part })
        else { return sections }
        // Of a part with chapters, the chapters.
        return DraftSection.withoutTitle([found]).sections
    }

    var body: some View {
        let chosen = chosen
        VStack(alignment: .leading, spacing: 14) {
            Text("Import \u{201C}\(file.name)\u{201D}").font(.headline)
            Form {
                Picker("Add to", selection: $destination) {
                    Text("New project").tag(Destination.newProject)
                    if let project {
                        Text(project.title.value).tag(Destination.project)
                        if let section, let item = project.items[section] {
                            Text("Inside \u{201C}\(item.title.value)\u{201D}").tag(Destination.section)
                        }
                    }
                }
                Picker("Import", selection: $part) {
                    Text("Whole file").tag(UUID?.none)
                    Divider()
                    ForEach(Self.lines(sections, 0), id: \.section.id) { line in
                        Text(String(repeating: "    ", count: line.depth) + line.section.title)
                            .tag(UUID?.some(line.section.id))
                    }
                }
                Picker("Make sections from", selection: $depth) {
                    Text("Main headings only").tag(1)
                    Text("Two levels of headings").tag(2)
                    Text("Three levels of headings").tag(3)
                    Text("Four levels of headings").tag(4)
                }
                Picker("Use the text as", selection: $asSynopses) {
                    Text("Draft").tag(false)
                    Text("Synopses").tag(true)
                }
            }
            List {
                ForEach(Self.lines(chosen, 0), id: \.section.id) { line in
                    HStack {
                        Text(line.section.title).lineLimit(1)
                        Spacer()
                        Text(line.section.blocks.wordCount.formatted())
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(
                                WritingWindowView.words(line.section.blocks.wordCount, of: nil)
                            )
                    }
                    .padding(.leading, CGFloat(line.depth) * 16)
                }
            }
            .frame(height: 220)
            Text(summary(chosen))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Import") { importDraft(chosen) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 540)
        .onChange(of: depth) {
            // The sections are made anew, so the choice is found by its name.
            let name = sections.flatMap(\.all).first { $0.id == part }?.title
            (title, sections) = Self.read(file, depth: depth)
            part = name.flatMap { name in
                sections.flatMap(\.all).first { $0.title == name }?.id
            }
        }
    }

    private static func lines(
        _ sections: [DraftSection], _ depth: Int
    ) -> [(section: DraftSection, depth: Int)] {
        sections.flatMap { [($0, depth)] + lines($0.children, depth + 1) }
    }

    private func summary(_ chosen: [DraftSection]) -> String {
        let all = chosen.flatMap(\.all)
        let blocks = all.flatMap(\.blocks)
        let words = WritingWindowView.words(blocks.wordCount, of: nil)
        var out = "\(all.count.formatted()) \(all.count == 1 ? "section" : "sections"), \(words)"
        let notes = blocks.noteCount
        if notes > 0 { out += ", \(notes.formatted()) \(notes == 1 ? "note" : "notes")" }
        out += "."
        if asSynopses, notes > 0 { out += " Synopses can\u{2019}t hold notes, so those are left out." }
        let left = file.draft.leftOut
        let lost = [
            (left.pictures, "picture", "pictures"), (left.comments, "comment", "comments"),
        ].filter { $0.0 > 0 }.map { "\($0.0.formatted()) \($0.0 == 1 ? $0.1 : $0.2)" }
        if !lost.isEmpty {
            out += " Not imported from the file: \(lost.joined(separator: " and "))."
        }
        if left.tables > 0 { out += " Tables become plain paragraphs." }
        if left.trackedChanges > 0 { out += " Tracked changes are read as accepted." }
        return out
    }

    private func importDraft(_ chosen: [DraftSection]) {
        let id: UUID
        if destination != .newProject, let project {
            id = project.id
            guard desk.add(
                chosen, to: id, under: destination == .section ? section : nil,
                asSynopses: asSynopses
            ) else { return }
        } else {
            var project = WritingProject(
                title: title ?? file.draft.title ?? file.name,
                author: file.draft.author ?? "", by: desk.mac
            )
            let texts = project.add(chosen, asSynopses: asSynopses, by: desk.mac)
            guard desk.add(project, texts: texts) else { return }
            id = project.id
        }
        onDone(id)
        dismiss()
    }
}
