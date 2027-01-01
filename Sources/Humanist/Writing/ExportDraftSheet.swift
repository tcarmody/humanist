import SwiftUI
import UniformTypeIdentifiers
import Writing

/// Saves a project, or a part of it, as a Word file.
struct ExportDraftSheet: View {
    struct Request: Identifiable {
        let id = UUID()
        let project: WritingProject
        let section: UUID?
    }

    let desk: WritingDesk
    let request: Request
    @State private var wholeProject: Bool
    @State private var unwritten = WritingProject.Unwritten.titleAndSynopsis
    @State private var bibliography = Bibliography.cited
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    private enum Bibliography { case none, cited, all }

    init(desk: WritingDesk, request: Request) {
        self.desk = desk
        self.request = request
        _wholeProject = State(initialValue: request.section == nil)
    }

    private var sectionTitle: String? {
        request.section.flatMap { request.project.items[$0]?.title.value }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export as a Word File").font(.headline)
            Form {
                if let sectionTitle {
                    Picker("Export", selection: $wholeProject) {
                        Text("Whole project").tag(true)
                        Text("\u{201C}\(sectionTitle)\u{201D}").tag(false)
                    }
                }
                Picker("Sections without text", selection: $unwritten) {
                    Text("Title and synopsis").tag(WritingProject.Unwritten.titleAndSynopsis)
                    Text("Title only").tag(WritingProject.Unwritten.title)
                    Text("Leave out").tag(WritingProject.Unwritten.leaveOut)
                }
                if !request.project.sources.isEmpty {
                    Picker("Bibliography", selection: $bibliography) {
                        Text("What is cited").tag(Bibliography.cited)
                        Text("All the project\u{2019}s sources").tag(Bibliography.all)
                        Text("None").tag(Bibliography.none)
                    }
                }
            }
            Text("Google Docs, Scrivener and Ulysses open Word files too.")
                .font(.callout)
                .foregroundStyle(.secondary)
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

    private func export() {
        let project = request.project
        let title = wholeProject ? project.title.value : sectionTitle ?? project.title.value
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
        panel.nameFieldStringValue = title.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-") + ".docx"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let texts = try desk.store.texts(in: project.id).mapValues(\.blocks)
            let draft = project.draft(
                of: wholeProject ? nil : request.section, texts: texts, unwritten: unwritten
            )
            let sources = bibliography == .none ? []
                : project.bibliography(of: draft.citations, isComplete: bibliography == .all)
            try WordWriter.write(
                draft.withCitations(from: project.sources),
                // A part begins with its own heading.
                title: wholeProject ? title : nil, author: project.author.value,
                bibliography: sources.map(\.text), to: url
            )
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
