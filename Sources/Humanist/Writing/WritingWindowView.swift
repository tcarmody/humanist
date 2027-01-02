import SwiftUI
import Writing

/// Writing projects: the list of them, the outline of one, the text to write
/// in, and beside it what is known of the section or the project.
struct WritingWindowView: View {
    static let windowID = "writing"
    static let title = "Writing"

    private let desk: WritingDesk
    @AppStorage("writing.project") private var storedProject = ""
    @State private var selected: UUID?
    @State private var collapsed: Set<UUID> = []
    @State private var importing: DraftFile?
    @State private var exporting: ExportDraftSheet.Request?
    @State private var renaming: UUID?
    @State private var name = ""
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var aside = Aside.section
    @AppStorage("writing.inspector") private var showsInspector = true
    @AppStorage("writing.outline") private var outlineWidth = OutlineDivider.normal
    @State private var lastToggle = Date.distantPast
    /// What was open before focus view.
    @State private var beforeFocus: (NavigationSplitViewVisibility, Bool)?
    @Environment(\.undoManager) private var undo

    private enum Aside { case section, project, chat, check }

    private var editor: DraftEditor { desk.editor }
    private var project: WritingProject? { desk.project(desk.openID) }
    /// The row for the whole draft has the project's own id.
    private var section: UUID? {
        selected.flatMap { project?.items[$0]?.isDeleted.value == false ? $0 : nil }
    }

    init(desk: WritingDesk = .shared, selected: UUID? = nil) {
        self.desk = desk
        _selected = State(initialValue: selected)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            projectList
                .background(HumanistTheme.sidebar)
                .navigationSplitViewColumnWidth(Self.listWidth)
        } detail: {
            // The outline isn't a column of the window, because SwiftUI
            // can't hide the middle one of three for focus view. An
            // HSplitView would take the keyboard from the text when the
            // outline goes, and forget its width.
            HStack(spacing: 0) {
                if !isFocused {
                    outline
                        .listStyle(.inset)
                        .frame(width: outlineWidth)
                        .frame(maxHeight: .infinity)
                        .background(HumanistTheme.page)
                    OutlineDivider(width: $outlineWidth)
                }
                detail
                    .frame(minWidth: Self.textWidth, maxWidth: .infinity, maxHeight: .infinity)
            }
            // The side columns don't get narrower with the window, so each
            // has one width.
            .inspector(isPresented: $showsInspector) {
                inspector
                    .background(HumanistTheme.sidebar)
                    .inspectorColumnWidth(Self.inspectorWidth)
            }
        }
        .frame(minWidth: narrowest, minHeight: 460)
        .navigationTitle(project?.title.value ?? Self.title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .background { moveKeys }
        .onAppear {
            desk.open(desk.openID ?? UUID(uuidString: storedProject))
            if selected == nil { selected = desk.openID }
        }
        .onChange(of: selected) {
            if aside == .section || aside == .project { aside = section == nil ? .project : .section }
            editor.saveTitles()
        }
        .sheet(item: $importing) { file in
            ImportDraftSheet(desk: desk, file: file, project: project, section: section) {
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

    private static let listWidth: CGFloat = 200
    private static let textWidth: CGFloat = 420
    private static let inspectorWidth: CGFloat = 290

    /// Room for what is open, which would be cut off otherwise.
    private var narrowest: CGFloat {
        Self.textWidth + 20
            + (columns == .detailOnly ? 0 : Self.listWidth)
            + (isFocused ? 0 : outlineWidth)
            + (showsInspector ? Self.inspectorWidth : 0)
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
        editor.saveTitles()
        selected = id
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
                            BackupMenu(desk: desk, project: project.id) { open($0) }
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
        let id = project.id
        desk.register("Delete Project", in: undo) { $0.setDeleted(false, id) } again: { $0.setDeleted(true, id) }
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
                    VStack {
                        Button("Add Section") { addSection(inside: false) }
                        Button("Import a Word File…") { chooseFile() }
                    }
                }
            } else {
                let counts = counts(project), places = project.bookPlaces
                List(selection: $selected) {
                    HStack {
                        Label("Whole Draft", systemImage: "doc.text")
                        Spacer()
                        Text(project.outline.reduce(0) { $0 + (counts[$1.id] ?? 0) }.formatted())
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .tag(project.id)
                    ForEach(rows) { row in
                        line(row, place: places[row.id], words: counts[row.id] ?? 0)
                            .tag(row.id)
                            .contextMenu { menu(for: row.id, in: project) }
                    }
                    .onMove { from, to in
                        guard let first = from.first else { return }
                        move { $0.move(rows[first].id, before: to, in: rows, by: desk.mac) }
                    }
                    if !project.sources.isEmpty {
                        Label("Bibliography", systemImage: "books.vertical").tag(BibliographyView.rowID)
                    }
                }
                .onDeleteCommand { if let section { deleteSection(section) } }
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

    private func line(_ row: OutlineRow, place: BookPlace?, words: Int) -> some View {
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
            if let place, !place.isNumberInTitle, let label = place.label {
                Text(place.shortNumber)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help(label)
                    .accessibilityLabel(label)
            }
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
                    .fixedSize()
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
        if let project, let section {
            ForEach(Self.steps, id: \.name) { step in
                Button("") { move { $0.move(section, step.step, by: desk.mac) } }
                    .keyboardShortcut(step.key, modifiers: [.command, .control])
                    .disabled(!project.canMove(section, step.step))
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private func addSection(inside: Bool, at id: UUID? = nil) {
        guard let project else { return }
        let id = id ?? section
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
        // The title is empty, so it gets the keyboard.
        if let new { editor.write(in: new) }
    }

    /// Change the order, and let it be undone.
    private func move(_ change: (inout WritingProject) -> Void) {
        guard let before = project else { return }
        desk.change(before.id, change)
        guard let after = project else { return }
        let moved = after.items.values.filter { before.items[$0.id]?.place != $0.place }.map(\.id)
        guard !moved.isEmpty else { return }
        // An item moved inside a closed one would seem gone.
        if let section, let parent = after.parent(of: section) { collapsed.remove(parent) }
        let mac = desk.mac
        desk.register("Move Section", in: undo) { desk in
            desk.change(before.id) { $0.putBack(moved, as: before, by: mac) }
        } again: { desk in
            desk.change(before.id) { $0.putBack(moved, as: after, by: mac) }
        }
    }

    private func deleteSection(_ id: UUID) {
        guard let project else { return }
        let ids = project.below(id), mac = desk.mac
        desk.change(project.id) { $0.delete(id, by: mac) }
        if let selected, ids.contains(selected) { self.selected = project.id }
        let projectID = project.id
        desk.register("Delete Section", in: undo) { desk in
            desk.change(projectID) { $0.restore(ids, by: mac) }
        } again: { desk in
            desk.change(projectID) { $0.delete(id, by: mac) }
        }
    }

    // MARK: - Details

    @ViewBuilder
    private var detail: some View {
        if let project, selected == BibliographyView.rowID, !project.outline.isEmpty {
            BibliographyView(desk: desk, project: project)
        } else if let project, !project.outline.isEmpty {
            DraftPane(
                desk: desk, editor: editor, project: project, part: section
            )
        } else {
            Color.clear
        }
    }

    /// Beside the text: the section the cursor is in, or the project.
    @ViewBuilder
    private var inspector: some View {
        if let project {
            VStack(spacing: 0) {
                Picker("Show", selection: $aside) {
                    Text("Section").tag(Aside.section)
                    Text("Project").tag(Aside.project)
                    Text("Chat").tag(Aside.chat)
                    Text("Check").tag(Aside.check)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(10)
                Divider()
                if aside == .chat {
                    DraftChatView(
                        desk: desk, project: project, part: inspected(in: project), chat: desk.chat(about: project.id)
                    ).id(project.id)
                } else if aside == .check {
                    SourceCheckView(checker: desk.checker, project: project, part: section) { selected = $0 }
                        .id(project.id)
                } else if aside == .section, let id = inspected(in: project), let item = project.items[id] {
                    OutlineItemView(desk: desk, projectID: project.id, item: item).id(id)
                } else if aside == .section {
                    ContentUnavailableView("No Section", systemImage: "list.bullet.indent")
                } else {
                    ProjectDetailView(desk: desk, project: project).id(project.id)
                }
            }
        } else {
            Color.clear
        }
    }

    private func inspected(in project: WritingProject) -> UUID? {
        if let at = editor.state.section, project.items[at]?.isDeleted.value == false,
           section.map({ project.below($0).contains(at) }) ?? true { return at }
        return section
    }

    private var isFocused: Bool { beforeFocus != nil }

    private func toggleFocus() {
        // The inspector doesn't come back while it is still closing.
        guard Date().timeIntervalSince(lastToggle) > 0.7 else { return }
        lastToggle = Date()
        defer { editor.takeKeyboard() }
        withAnimation {
            if let before = beforeFocus {
                (columns, showsInspector) = before
                beforeFocus = nil
            } else {
                beforeFocus = (columns, showsInspector)
                (columns, showsInspector) = (.detailOnly, false)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("New Section After") { addSection(inside: false) }
                Button("New Section Inside") { addSection(inside: true) }
                    .disabled(section == nil)
            } label: {
                Label("New Section", systemImage: "plus")
            } primaryAction: { addSection(inside: false) }
                .help("Add a part, chapter or section")
                .disabled(project == nil)
            Menu {
                if let project, let section {
                    ForEach(Self.steps, id: \.name) { step in
                        Button(step.name) { move { $0.move(section, step.step, by: desk.mac) } }
                            .disabled(!project.canMove(section, step.step))
                            .keyboardShortcut(step.key, modifiers: [.command, .control])
                    }
                }
            } label: {
                Label("Move", systemImage: "arrow.up.arrow.down")
            }
            .help("Move the section")
            .disabled(project == nil || section == nil)
            Button { chooseFile() } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .help("Import a Word file")
            Button {
                if let project { exporting = .init(project: project, section: section) }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .help("Export as a Word file")
            .disabled(project == nil)
            Button { toggleFocus() } label: {
                Label("Focus", systemImage: isFocused
                    ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .help(isFocused ? "Show the outline and the inspector again (⇧⌘F)" : "Show only the text (⇧⌘F)")
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(project?.outline.isEmpty != false && !isFocused)
            Button { showsInspector.toggle() } label: {
                Label("Inspector", systemImage: "sidebar.right")
            }
            .help("Show or hide synopsis, status and sources")
            .disabled(project == nil)
        }
    }
}

/// The daily copies of a project.
private struct BackupMenu: View {
    let desk: WritingDesk
    let project: UUID
    let onOpen: (UUID) -> Void

    var body: some View {
        let days = desk.store.backups(of: project)
        Menu("Open Daily Copy") {
            ForEach(days, id: \.self) { day in
                Button(WritingDesk.name(ofDay: day)) {
                    if let new = desk.openBackup(day, of: project) { onOpen(new) }
                }
            }
        }
        .disabled(days.isEmpty)
    }
}

extension BookRole {
    var name: String {
        switch self {
        case .part: "Part"
        case .chapter: "Chapter"
        case .unnumbered: "Without a Number"
        case .page: "Page without a Title"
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

/// Between the outline and the text, to drag.
private struct OutlineDivider: View {
    static let normal: Double = 300
    private static let range: ClosedRange<Double> = 240...460

    @Binding var width: Double
    @State private var start: Double?

    var body: some View {
        // Wide enough to grab: the views beside it take the clicks on them.
        Rectangle().fill(HumanistTheme.page)
            .frame(width: 7)
            .overlay { Divider() }
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let from = start ?? width
                        start = from
                        set(from + drag.translation.width)
                    }
                    .onEnded { _ in start = nil }
            )
            .onTapGesture(count: 2) { width = Self.normal }
            .accessibilityElement()
            .accessibilityLabel("Width of the outline")
            .accessibilityValue(Int(width).formatted())
            .accessibilityAdjustableAction { set(width + ($0 == .increment ? 20 : -20)) }
    }

    private func set(_ new: Double) {
        width = min(max(new, Self.range.lowerBound), Self.range.upperBound)
    }
}
