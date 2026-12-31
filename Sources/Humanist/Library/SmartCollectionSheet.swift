import Document
import SwiftUI

/// Makes or changes a smart collection.
struct SmartCollectionSheet: View {
    @State private var draft: SmartCollection
    private let isNew: Bool
    private let languages: [String]
    private let onSave: (SmartCollection) -> Void
    private let shelves = LibraryShelves.shared
    /// How many books it would have. Nil while that is being worked out.
    @State private var count: Int?
    @FocusState private var isNaming: Bool
    @Environment(\.dismiss) private var dismiss

    init(
        collection: SmartCollection, languages: [String],
        onSave: @escaping (SmartCollection) -> Void
    ) {
        _draft = State(initialValue: collection)
        isNew = collection.name.isEmpty
        self.languages = languages
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "New Smart Collection" : "Edit Smart Collection")
                .font(.headline)
            TextField("Name", text: $draft.name)
                .textFieldStyle(.roundedBorder)
                .focused($isNaming)
            HStack(spacing: 6) {
                Text("Books that meet")
                Picker("Books that meet", selection: $draft.matchesAll) {
                    Text("all").tag(true)
                    Text("any").tag(false)
                }
                .labelsHidden()
                .fixedSize()
                Text("of these conditions:")
            }
            VStack(spacing: 8) {
                ForEach(draft.conditions.indices, id: \.self) { index in
                    row(index)
                }
            }
            Text(summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") {
                    onSave(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.isComplete)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { isNaming = true }
        .task(id: Question(conditions: draft.conditions, all: draft.matchesAll,
                           yearsLeft: shelves.yearsLeft)) {
            count = nil
            guard draft.conditions.allSatisfy(\.isComplete) else { return }
            // Wait for the end of a word.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = await shelves.members(of: draft).count
            if !Task.isCancelled { count = found }
        }
    }

    private struct Question: Equatable {
        let conditions: [SmartCondition]
        let all: Bool
        let yearsLeft: Int
    }

    private var summary: String {
        var parts: [String] = []
        if let count {
            parts.append("\(count.formatted()) \(count == 1 ? "book" : "books") now.")
        }
        if draft.conditions.contains(where: { $0.field == .genre }) {
            let missing = shelves.booksWithoutGenre
            if missing > 0 {
                parts.append("\(missing.formatted()) \(missing == 1 ? "book has" : "books have") no genre yet. The wand button above the collections adds genres.")
            }
        }
        if draft.asksForYear {
            if shelves.yearsLeft > 0 {
                parts.append("Reading copyright pages, \(shelves.yearsLeft.formatted()) books to go.")
            } else if shelves.booksWithoutYear > 0 {
                parts.append("The year comes from each book\u{2019}s copyright page. \(shelves.booksWithoutYear.formatted()) books don\u{2019}t give one.")
            }
        }
        return parts.isEmpty ? " " : parts.joined(separator: " ")
    }

    // MARK: - A condition

    private func row(_ index: Int) -> some View {
        // The row may still be drawn once after its condition is removed.
        let condition = Binding(
            get: { draft.conditions.indices.contains(index)
                ? draft.conditions[index] : Self.start(.status) },
            set: { if draft.conditions.indices.contains(index) { draft.conditions[index] = $0 } }
        )
        return HStack(spacing: 6) {
            Picker("Field", selection: Binding(
                get: { condition.wrappedValue.field },
                set: { condition.wrappedValue = Self.start($0) }
            )) {
                ForEach(SmartCondition.Field.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .frame(width: 140, alignment: .leading)
            Picker("Comparison", selection: condition.comparison) {
                ForEach(condition.wrappedValue.field.comparisons, id: \.self) {
                    Text($0.name).tag($0)
                }
            }
            .frame(width: 130, alignment: .leading)
            value(condition)
            Spacer(minLength: 0)
            Button {
                draft.conditions.remove(at: index)
            } label: { Image(systemName: "minus.circle") }
                .help("Remove this condition")
                .disabled(draft.conditions.count < 2)
            Button {
                draft.conditions.insert(Self.start(.genre), at: index + 1)
            } label: { Image(systemName: "plus.circle") }
                .help("Add a condition")
        }
        .labelsHidden()
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private func value(_ condition: Binding<SmartCondition>) -> some View {
        switch condition.wrappedValue.field {
        case .status:
            choices(condition, ReadingStatus.allCases.map { ($0.rawValue, $0.name) })
        case .genre:
            choices(condition, SmartCondition.genreChoices)
        case .language:
            choices(condition, languages.map { ($0, LanguageGroup.name(for: $0)) })
        case .type:
            choices(condition, BookConversionType.allCases.map { ($0.rawValue, $0.displayName) }
                + [(SmartCondition.pdf, "PDF")])
        case .year:
            TextField("Year", text: condition.value, prompt: Text("1950"))
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
        case .added:
            HStack(spacing: 6) {
                TextField("Days", text: condition.value, prompt: Text("30"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                Text("days")
            }
        case .author, .title:
            TextField("Text", text: condition.value)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func choices(
        _ condition: Binding<SmartCondition>, _ all: [(value: String, name: String)]
    ) -> some View {
        Picker("Value", selection: condition.value) {
            // A language may have left the library since.
            if !all.contains(where: { $0.value == condition.wrappedValue.value }) {
                Text(condition.wrappedValue.value.isEmpty ? "Choose…" : condition.wrappedValue.value)
                    .tag(condition.wrappedValue.value)
            }
            ForEach(all, id: \.value) { Text($0.name).tag($0.value) }
        }
    }

    /// A new condition about `field`.
    private static func start(_ field: SmartCondition.Field) -> SmartCondition {
        let value = switch field {
        case .status: ReadingStatus.unread.rawValue
        case .genre: SmartCondition.genreChoices.first?.value ?? ""
        case .type: BookConversionType.digital.rawValue
        case .added: "30"
        case .year, .author, .title, .language: ""
        }
        return SmartCondition(field: field, comparison: field.comparisons[0], value: value)
    }
}
