import SwiftUI
import Writing

/// Writing projects: the list of them, the outline of one, and the details
/// of a section.
struct WritingWindowView: View {
    static let windowID = "writing"
    static let title = "Writing"

    private let desk: WritingDesk
    @SceneStorage("writing.project") private var storedProject = ""
    @State private var selected: UUID?
    @State private var collapsed: Set<UUID> = []
    @State private var importing: DraftFile?
    @State private var exporting: ExportDraftSheet.Request?
    @State private var renaming: UUID?
    @State private var name = ""
    /// The section whose title should get the keyboard.
    @State private var isNew: UUID?
    @Environment(\.undoManager) private var undo

    private var project: WritingProject? { desk.project(desk.openID) }

    init(desk: WritingDesk = .shared, selected: UUID? = nil) {
        self.desk = desk
        _selected = State(initialValue: selected)
    }

    var body: some View {
        NavigationSplitView {
            projectList
                .navigationSplitViewColumnWidth(min: 150, ideal: 190, max: 280)
        } content: {
            outline
                .navigationSplitViewColumnWidth(min: 280, ideal: 420)
        } detail: {
            detail.frame(minWidth: 320)
        }
        .frame(minWidth: 820, minHeight: 460)
        .navigationTitle(project?.title.value ?? Self.title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .background { moveKeys }
        .onAppear { desk.open(desk.openID ?? UUID(uuidString: storedProject)) }
        .sheet(item: $importing) { file in
            ImportDraftSheet(desk: desk, file: file, project: project, section: selected) {
                open($0)
            }
        }
        .sheet(item: $exporting) { ExportDraftSheet(desk: desk, request: $0) }
        .alert(
            "Something Went Wrong", isPresented: Binding(
                get: { desk.failure != nil }, set: { if !$0 { desk.failure = nil } }
            ), presenting: desk.failure
        ) { _ in Button("OK") {} } message: { Text($0) }
        .alert("Rename Project", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if let renaming, !name.isEmpty { desk.rename(renaming, to: name) }
            }
        }
    }

    private var subtitle: String {
        guard let project else { return "" }
        let count = project.itemsInOrder.reduce(0) { $0 + (desk.words[$1.id] ?? 0) }
        return Self.words(count, of: project.target.value)
    }

    static func words(_ count: Int, of target: Int?) -> String {
        guard let target else {
            return "\(count.formatted()) \(count == 1 ? "word" : "words")"
        }
        return "\(count.formatted()) of \(target.formatted()) words"
    }

    // MARK: - Projects

    private func open(_ id: UUID?) {
        guard id != desk.openID else { return }
        selected = nil
        collapsed = []
        storedProject = id?.uuidString ?? ""
        desk.open(id)
    }

    private var projectList: some View {
        List(selection: Binding(get: { desk.openID }, set: { open($0) })) {
            Section("Projects") {
                ForEach(desk.projects) { project in
                    Label(project.title.value, systemImage: "text.book.closed")
                        .lineLimit(1)
                        .tag(project.id)
                        .contextMenu {
                            Button("Rename…") {
                                name = project.title.value
                                renaming = project.id
                            }
                            Button("Export…") {
                                open(project.id)
                                exporting = .init(project: project, section: nil)
                            }
                            Divider()
                            Button("Delete", role: .destructive) { delete(project) }
                        }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Menu("New Project") {
                Button("Empty Project") { addProject() }
                Button("From a Word File…") { chooseFile() }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func addProject() {
        let project = WritingProject(title: "Untitled Project", by: desk.mac)
        guard desk.add(project) else { return }
        open(project.id)
        name = project.title.value
        renaming = project.id
    }

    private func delete(_ project: WritingProject) {
        if desk.openID == project.id { open(nil) }
        desk.setDeleted(true, project.id)
        undo?.registerUndo(withTarget: desk) { desk in
            MainActor.assumeIsolated { desk.setDeleted(false, project.id) }
        }
        undo?.setActionName("Delete Project")
    }

    private func chooseFile() {
        Task {
            do {
                if let file = try await DraftFile.choose() { importing = file }
            } catch {
                desk.failure = error.localizedDescription
            }
        }
    }

    // MARK: - Outline

    @ViewBuilder
    private var outline: some View {
        if let project {
            let rows = project.rows(collapsed: collapsed)
            if rows.isEmpty {
                ContentUnavailableView {
                    Label("Empty Outline", systemImage: "list.bullet.indent")
                } description: {
                    Text("Add parts, chapters and sections, or import a draft and take its headings as the outline.")
                } actions: {
                    Button("Add Section") { addSection(inside: false) }
                    Button("Import a Word File…") { chooseFile() }
                }
            } else {
                let counts = counts(project)
                List(selection: $selected) {
                    ForEach(rows) { row in
                        line(row, words: counts[row.id] ?? 0)
                            .tag(row.id)
                            .contextMenu { menu(for: row.id, in: project) }
                    }
                    .onMove { from, to in
                        guard let first = from.first else { return }
                        move { $0.move(rows[first].id, before: to, in: rows, by: desk.mac) }
                    }
                }
                .onDeleteCommand { if let selected { deleteSection(selected) } }
            }
        } else {
            ContentUnavailableView(
                "No Project Open", systemImage: "text.book.closed",
                description: Text("Choose a project, or make one with New Project.")
            )
        }
    }

    private func counts(_ project: WritingProject) -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        func count(_ node: WritingProject.Node) -> Int {
            let words = node.children.reduce(desk.words[node.id] ?? 0) { $0 + count($1) }
            out[node.id] = words
            return words
        }
        for node in project.outline { _ = count(node) }
        return out
    }

    private func line(_ row: OutlineRow, words: Int) -> some View {
        HStack(spacing: 6) {
            Button {
                if collapsed.remove(row.id) == nil { collapsed.insert(row.id) }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(collapsed.contains(row.id) ? 0 : 90))
                    .frame(width: 12, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(row.hasChildren ? 1 : 0)
            .disabled(!row.hasChildren)
            .accessibilityLabel(collapsed.contains(row.id) ? "Show sections" : "Hide sections")
            .accessibilityHidden(!row.hasChildren)
            Image(systemName: row.item.status.icon)
                .foregroundStyle(row.item.status == .toDo ? .tertiary : .secondary)
                .help(row.item.status.name)
                .accessibilityLabel(row.item.status.name)
            Text(row.item.title.value.isEmpty ? "Untitled" : row.item.title.value)
                .fontWeight(row.depth == 0 ? .medium : .regular)
                .lineLimit(2)
            if desk.undecided.contains(row.id) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("Two Macs changed this text. Choose which to keep.")
                    .accessibilityLabel("Two versions")
            }
            Spacer(minLength: 8)
            if words > 0 || row.item.target.value != nil {
                Text(row.item.target.value.map {
                    "\(words.formatted()) / \($0.formatted())"
                } ?? words.formatted())
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Self.words(words, of: row.item.target.value))
            }
        }
        .padding(.leading, CGFloat(row.depth) * 16)
    }

    @ViewBuilder
    private func menu(for id: UUID, in project: WritingProject) -> some View {
        Button("New Section After") { addSection(inside: false, at: id) }
        Button("New Section Inside") { addSection(inside: true, at: id) }
        Divider()
        moveButtons(id, in: project)
        Divider()
        Button("Export…") { exporting = .init(project: project, section: id) }
        Button("Delete", role: .destructive) { deleteSection(id) }
    }

    @ViewBuilder
    private func moveButtons(_ id: UUID, in project: WritingProject) -> some View {
        ForEach(Self.steps, id: \.name) { step in
            Button(step.name) { move { $0.move(id, step.step, by: desk.mac) } }
                .disabled(!project.canMove(id, step.step))
        }
    }

    private static let steps: [(name: String, step: WritingProject.Step, key: KeyEquivalent)] = [
        ("Move Up", .up, .upArrow), ("Move Down", .down, .downArrow),
        ("Move Inside the One Above", .inward, .rightArrow), ("Move Out", .outward, .leftArrow),
    ]

    /// The keys of the toolbar's Move menu, which a menu in a toolbar shows
    /// but doesn't listen for.
    @ViewBuilder
    private var moveKeys: some View {
        if let project, let selected {
            ForEach(Self.steps, id: \.name) { step in
                Button("") { move { $0.move(selected, step.step, by: desk.mac) } }
                    .keyboardShortcut(step.key, modifiers: [.command, .control])
                    .disabled(!project.canMove(selected, step.step))
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private func addSection(inside: Bool, at id: UUID? = nil) {
        guard let project else { return }
        let id = id ?? selected
        var new: UUID?
        desk.change(project.id) { project in
            guard let id else { new = project.add("", by: desk.mac); return }
            if inside {
                new = project.add("", under: id, by: desk.mac)
            } else {
                let parent = project.parent(of: id)
                let index = project.children(of: parent).firstIndex { $0.id == id }
                new = project.add("", under: parent, at: index.map { $0 + 1 }, by: desk.mac)
            }
        }
        if inside, let id { collapsed.remove(id) }
        selected = new
        isNew = new
    }

    /// Change the order, and let it be undone.
    private func move(_ change: (inout WritingProject) -> Void) {
        guard let before = project else { return }
        desk.change(before.id, change)
        guard let after = project else { return }
        let moved = after.items.values.filter { before.items[$0.id]?.place != $0.place }.map(\.id)
        guard !moved.isEmpty else { return }
        // An item moved inside a closed one would seem gone.
        if let selected, let parent = after.parent(of: selected) { collapsed.remove(parent) }
        let mac = desk.mac
        undo?.registerUndo(withTarget: desk) { desk in
            MainActor.assumeIsolated {
                desk.change(before.id) { $0.putBack(moved, as: before, by: mac) }
            }
        }
        undo?.setActionName("Move Section")
    }

    private func deleteSection(_ id: UUID) {
        guard let project else { return }
        let ids = project.below(id), mac = desk.mac
        desk.change(project.id) { $0.delete(id, by: mac) }
        if let selected, ids.contains(selected) { self.selected = nil }
        undo?.registerUndo(withTarget: desk) { desk in
            MainActor.assumeIsolated {
                desk.change(project.id) { $0.restore(ids, by: mac) }
            }
        }
        undo?.setActionName("Delete Section")
    }

    // MARK: - Details

    @ViewBuilder
    private var detail: some View {
        if let project, let selected, let item = project.items[selected], !item.isDeleted.value {
            OutlineItemView(desk: desk, projectID: project.id, item: item, isNew: $isNew)
                .id(item.id)
        } else if let project {
            ProjectDetailView(desk: desk, project: project).id(project.id)
        } else {
            Color.clear
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("New Section After") { addSection(inside: false) }
                Button("New Section Inside") { addSection(inside: true) }
                    .disabled(selected == nil)
            } label: {
                Label("New Section", systemImage: "plus")
            } primaryAction: { addSection(inside: false) }
                .help("Add a part, chapter or section")
                .disabled(project == nil)
            Menu {
                if let project, let selected {
                    ForEach(Self.steps, id: \.name) { step in
                        Button(step.name) { move { $0.move(selected, step.step, by: desk.mac) } }
                            .disabled(!project.canMove(selected, step.step))
                            .keyboardShortcut(step.key, modifiers: [.command, .control])
                    }
                }
            } label: {
                Label("Move", systemImage: "arrow.up.arrow.down")
            }
            .help("Move the section")
            .disabled(project == nil || selected == nil)
            Button { chooseFile() } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .help("Import a Word file")
            Button {
                if let project { exporting = .init(project: project, section: selected) }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .help("Export as a Word file")
            .disabled(project == nil)
        }
    }
}

extension OutlineItem.Status {
    var name: String {
        switch self {
        case .toDo: "To Do"
        case .drafted: "Drafted"
        case .revised: "Revised"
        case .done: "Done"
        }
    }

    var icon: String {
        switch self {
        case .toDo: "circle"
        case .drafted: "circle.lefthalf.filled"
        case .revised: "circle.inset.filled"
        case .done: "checkmark.circle.fill"
        }
    }
}
