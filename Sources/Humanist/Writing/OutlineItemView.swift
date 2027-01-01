import SwiftUI
import Writing

/// What the user decides about a section, and what is gathered for it.
struct OutlineItemView: View {
    let desk: WritingDesk
    let projectID: UUID
    let item: OutlineItem
    @State private var showsVersions = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(item.title.value.isEmpty ? "Untitled" : item.title.value)
                    .font(.headline)
                    .textSelection(.enabled)
                if desk.undecided.contains(item.id) { versions }
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Status", selection: Binding(
                        get: { item.status },
                        set: { new in change { $0.statusName.set(new.rawValue, by: desk.mac) } }
                    )) {
                        ForEach(OutlineItem.Status.allCases, id: \.self) {
                            Label($0.name, systemImage: $0.icon).tag($0)
                        }
                    }
                    .fixedSize()
                    if let place = desk.project(projectID)?.bookPlaces[item.id] {
                        Picker("In the book", selection: Binding(
                            get: { place.role },
                            set: { new in change { $0.setRole(new, by: desk.mac) } }
                        )) {
                            ForEach(roles, id: \.self) { role in
                                Text(role == place.role ? place.label ?? role.name : role.name).tag(role)
                            }
                        }
                        .fixedSize()
                        .help("Chapters and parts are numbered by themselves. A page without a title is for a dedication or an epigraph.")
                    }
                    TargetField(target: item.target.value) { new in
                        change { $0.target.set(new, by: desk.mac) }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Synopsis").font(.headline)
                    SavedField("What this section is about", text: item.synopsis.value, isLong: true) { new in
                        change { $0.synopsis.set(new, by: desk.mac) }
                    }
                }
                MaterialsView(desk: desk, projectID: projectID, itemID: item.id)
                Button("Earlier Versions…") { showsVersions = true }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showsVersions) { VersionsSheet(desk: desk, item: item) }
    }

    /// A part can't be inside another.
    private var roles: [BookRole] {
        let isInside = desk.project(projectID)?.parent(of: item.id) != nil
        return BookRole.allCases.filter { $0 != .part || !isInside }
    }

    private func change(_ change: (inout OutlineItem) -> Void) {
        desk.change(projectID) { $0.change(item.id, change) }
    }

    private static func size(of blocks: [DraftBlock]) -> String {
        let words = WritingWindowView.words(blocks.wordCount, of: nil), notes = blocks.noteCount
        return notes == 0 ? words : words + ", \(notes.formatted()) \(notes == 1 ? "note" : "notes")"
    }

    // MARK: - Two versions

    private var versions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Two Macs changed this text", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
            Text("Both versions are kept until you choose. The draft shows this Mac\u{2019}s.")
                .foregroundStyle(.secondary)
            ForEach(desk.otherTexts(of: item.id), id: \.mac) { other in
                DisclosureGroup("The other Mac\u{2019}s version, \(Self.size(of: other.text.blocks))") {
                    DraftTextView(
                        blocks: other.text.blocks.withCitations(from: desk.project(projectID)?.sources ?? [:])
                    ).padding(.top, 6)
                }
                VStack(alignment: .leading) {
                    Button("Use the Other Version") {
                        desk.settle(on: other.text.blocks, for: item.id)
                    }
                    Button("Keep Both, One After the Other") {
                        desk.settle(on: own + other.text.blocks, for: item.id)
                    }
                }
            }
            Button("Keep This Mac\u{2019}s Version") { desk.settle(on: own, for: item.id) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private var own: [DraftBlock] { desk.texts[item.id]?.blocks ?? [] }
}

/// Shown when no section is chosen.
struct ProjectDetailView: View {
    let desk: WritingDesk
    let project: WritingProject

    var body: some View {
        let items = project.itemsInOrder
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Author")
                        SavedField("Author", text: project.author.value) { new in
                            desk.change(project.id) { $0.author.set(new, by: desk.mac) }
                        }
                    }
                    Picker("Written as", selection: Binding(
                        get: { project.form },
                        set: { new in desk.change(project.id) { $0.setForm(new, by: desk.mac) } }
                    )) {
                        Text("Essay").tag(WritingProject.Form.essay)
                        Text("Book").tag(WritingProject.Form.book)
                    }
                    .fixedSize()
                    .help("A book has numbered chapters, and a title page and contents when it is exported.")
                    TargetField(target: project.target.value) { new in
                        desk.change(project.id) { $0.target.set(new, by: desk.mac) }
                    }
                }
                if !items.isEmpty { progress(items) }
                MaterialsView(desk: desk, projectID: project.id, itemID: nil)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func progress(_ items: [OutlineItem]) -> some View {
        let words = items.reduce(0) { $0 + (desk.words[$1.id] ?? 0) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Progress").font(.headline)
            count(words) { Text("Words") }
            if let target = project.target.value, target > 0 {
                ProgressView(value: min(Double(words) / Double(target), 1))
                    .accessibilityLabel(WritingWindowView.words(words, of: target))
            }
            ForEach(OutlineItem.Status.allCases, id: \.self) { status in
                count(items.count { $0.status == status }) { Label(status.name, systemImage: status.icon) }
            }
        }
    }

    private func count(_ number: Int, @ViewBuilder of label: () -> some View) -> some View {
        HStack {
            label()
            Spacer(minLength: 8)
            Text(number.formatted()).monospacedDigit().foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A text field that saves a moment after the last key, and before it goes
/// away. Changes from elsewhere show up while it isn't being used.
struct SavedField: View {
    let label: String
    let text: String
    var isLong = false
    let isFocusedAtFirst: Bool
    let onSave: (String) -> Void
    @State private var draft: String
    @FocusState private var isFocused: Bool

    init(
        _ label: String, text: String, isLong: Bool = false, isFocused: Bool = false,
        onSave: @escaping (String) -> Void
    ) {
        self.label = label
        self.text = text
        self.isLong = isLong
        isFocusedAtFirst = isFocused
        self.onSave = onSave
        _draft = State(initialValue: text)
    }

    var body: some View {
        TextField(label, text: $draft, axis: isLong ? .vertical : .horizontal)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .lineLimit(isLong ? 4...20 : 1...1)
            .focused($isFocused)
            .onAppear { if isFocusedAtFirst { isFocused = true } }
            .onSubmit(save)
            .task(id: draft) {
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                save()
            }
            .onChange(of: isFocused) { if !isFocused { save() } }
            .onChange(of: text) { if !isFocused { draft = text } }
            .onDisappear(perform: save)
            .onReceive(NotificationCenter.default.publisher(
                for: NSApplication.willTerminateNotification
            )) { _ in save() }
    }

    private func save() {
        if draft != text { onSave(draft) }
    }
}

/// How many words to aim for. Empty for none.
private struct TargetField: View {
    let target: Int?
    let onSave: (Int?) -> Void

    var body: some View {
        LabeledContent("Word target") {
            SavedField("None", text: target.map { $0.formatted(.number.grouping(.never)) } ?? "") { new in
                let digits = new.filter(\.isNumber)
                if digits.isEmpty { onSave(nil) } else if let count = Int(digits) { onSave(count) }
            }
            .frame(width: 90)
        }
        .fixedSize()
    }
}

/// A section's text, to read. Notes follow it.
struct DraftTextView: View {
    let blocks: [DraftBlock]

    var body: some View {
        let shown = Self.shown(blocks)
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(shown.text.indices, id: \.self) { index in
                paragraph(blocks[index].kind, shown.text[index])
            }
            if !shown.notes.isEmpty {
                Divider().frame(width: 120)
                ForEach(shown.notes.indices, id: \.self) { index in
                    Text(shown.notes[index]).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .textSelection(.enabled)
        .lineSpacing(3)
    }

    @ViewBuilder
    private func paragraph(_ kind: DraftBlock.Kind, _ text: AttributedString) -> some View {
        switch kind {
        case .paragraph: Text(text)
        case .heading: Text(text).font(.headline).padding(.top, 6)
        case .quotation: Text(text).padding(.horizontal, 24)
        case .listItem(_, let level):
            // Numbers are left to Word, which counts them itself.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\u{2022}")
                Text(text)
            }
            .padding(.leading, CGFloat(level) * 18 + 10)
        }
    }

    private static func shown(
        _ blocks: [DraftBlock]
    ) -> (text: [AttributedString], notes: [AttributedString]) {
        var notes: [AttributedString] = []
        let text = blocks.map { block in
            var out = AttributedString()
            for span in block.spans {
                guard let note = span.note else { out += styled(span); continue }
                var number = AttributedString("\(notes.count + 1)")
                number.baselineOffset = 5
                number.font = .caption2
                out += number
                var words = AttributedString("\(notes.count + 1). ")
                for (index, paragraph) in note.enumerated() {
                    if index > 0 { words += AttributedString("\n") }
                    for span in paragraph { words += styled(span) }
                }
                notes.append(words)
            }
            return out
        }
        return (text, notes)
    }

    static func styled(_ span: DraftSpan) -> AttributedString {
        var out = AttributedString(span.text)
        var intent: InlinePresentationIntent = []
        if span.look.contains(.bold) { intent.insert(.stronglyEmphasized) }
        if span.look.contains(.italic) { intent.insert(.emphasized) }
        if !intent.isEmpty { out.inlinePresentationIntent = intent }
        if span.look.contains(.struckOut) { out.strikethroughStyle = .single }
        if span.look.contains(.underlined) { out.underlineStyle = .single }
        if span.look.contains(.superscript) { out.baselineOffset = 5 }
        if span.look.contains(.subscript) { out.baselineOffset = -3 }
        if let link = span.link, let url = URL(string: link),
           ["http", "https", "mailto"].contains(url.scheme?.lowercased()) { out.link = url }
        return out
    }
}
