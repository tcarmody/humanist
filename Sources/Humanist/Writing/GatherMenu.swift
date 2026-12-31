import SwiftUI
import Writing

/// Adds something to a writing project, or to a section of one. Hidden
/// while there are no projects.
struct GatherMenu: View {
    /// What to add, for a section or for the whole project.
    let materials: (UUID?) -> [ProjectMaterial]
    private let desk = WritingDesk.shared

    init(_ materials: @escaping (UUID?) -> [ProjectMaterial]) { self.materials = materials }

    var body: some View {
        if !desk.projects.isEmpty {
            Menu("Add to Writing Project") {
                ForEach(desk.projects) { project in
                    Menu(project.title.value) {
                        SectionButtons(project: project) { item in
                            desk.gather(materials(item), in: project.id)
                        }
                    }
                }
            }
        }
    }
}

/// The whole project and each of its sections, to choose from in a menu.
struct SectionButtons: View {
    let project: WritingProject
    let onChoose: (UUID?) -> Void

    var body: some View {
        Button("Whole Project") { onChoose(nil) }
        Divider()
        ForEach(project.rows()) { row in
            Button(
                String(repeating: "    ", count: row.depth)
                    + (row.item.title.value.isEmpty ? "Untitled" : row.item.title.value)
            ) { onChoose(row.id) }
        }
    }
}

extension ProjectMaterial {
    @MainActor
    static func book(_ entry: LibraryEntry, for item: UUID?) -> ProjectMaterial {
        ProjectMaterial(
            .book, for: item, bookID: entry.id, title: entry.title, author: entry.author,
            by: WritingDesk.shared.mac
        )
    }

    @MainActor
    static func mark(
        _ mark: Annotation, bookID: UUID?, title: String?, author: String?, for item: UUID?
    ) -> ProjectMaterial {
        ProjectMaterial(
            .mark, for: item, bookID: bookID, markID: mark.id, title: title, author: author,
            quote: mark.passageText, text: mark.note ?? "", by: WritingDesk.shared.mac
        )
    }
}
