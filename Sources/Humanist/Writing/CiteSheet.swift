import LibraryIndexing
import SwiftUI
import Writing

/// What is to be cited where the cursor is.
struct CiteRequest: Identifiable, Equatable {
    let id = UUID()
    var source: UUID?
    var pages = ""
    /// Put in the text before the note.
    var quote: String?
    /// Another source or page for the citation that was clicked.
    var isChange = false
}

/// Chooses a source and a page. The project's sources come first, then the
/// library.
struct CiteSheet: View {
    let desk: WritingDesk
    let project: WritingProject
    let request: CiteRequest
    @State private var search = ""
    @State private var chosen: UUID?
    @State private var pages: String
    @State private var isWorking = false
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    private enum Field { case search, pages }

    struct Candidate: Identifiable, Equatable {
        let id: UUID
        let text: AttributedString
        let words: String
    }

    init(desk: WritingDesk, project: WritingProject, request: CiteRequest) {
        self.desk = desk
        self.project = project
        self.request = request
        _pages = State(initialValue: request.pages)
        _chosen = State(initialValue: request.source)
    }

    var body: some View {
        let own = Self.matching(search, in: Self.sources(of: project))
        let library = search.isEmpty ? [] : Self.library(search, without: Set(project.sources.keys))
        let all = own + library
        VStack(alignment: .leading, spacing: 12) {
            Text(request.isChange ? "Change Citation" : request.quote == nil ? "Cite a Source" : "Quote and Cite")
                .font(.headline)
            if let quote = request.quote {
                Text("\u{201C}\(quote)\u{201D}").lineLimit(3).foregroundStyle(.secondary)
            }
            TextField("Author or title", text: $search)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .search)
                .onKeyPress(.downArrow) { step(1, in: all) }
                .onKeyPress(.upArrow) { step(-1, in: all) }
            ScrollViewReader { scroll in
                List(selection: $chosen) {
                    if !own.isEmpty { Section("In This Project") { ForEach(own, content: row) } }
                    if !library.isEmpty { Section("In Your Library") { ForEach(library, content: row) } }
                }
                .onChange(of: chosen) { if let chosen { scroll.scrollTo(chosen) } }
                .task {
                    // The list has no rows to go to at first.
                    try? await Task.sleep(for: .milliseconds(80))
                    if let chosen { scroll.scrollTo(chosen, anchor: .center) }
                }
            }
            .listStyle(.bordered)
            .frame(height: 250)
            .overlay {
                if all.isEmpty {
                    Text(search.isEmpty
                        ? "Type an author or a title to find a book in your library."
                        : "Nothing in this project or your library matches.")
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent("Pages") {
                TextField("201\u{2013}203", text: $pages)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 130)
                    .focused($focus, equals: .pages)
            }
            .fixedSize()
            HStack {
                if request.isChange, let chosen,
                   OpenRouter.library?.entries.contains(where: { $0.id == chosen }) == true {
                    Button("Open Book") {
                        desk.openSource(chosen, pages: Citation.tidied(pages), openWindow: openWindow)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.isChange ? "Change" : "Cite") { cite() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen == nil || isWorking)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { focus = request.source == nil ? .search : .pages }
        .onChange(of: search) {
            // What was chosen may be out of sight now.
            if !search.isEmpty {
                chosen = (Self.matching(search, in: Self.sources(of: project)).first
                    ?? Self.library(search, without: Set(project.sources.keys)).first)?.id
            }
        }
    }

    private func row(_ candidate: Candidate) -> some View {
        Text(candidate.text).lineLimit(2).padding(.vertical, 2).tag(candidate.id)
    }

    private func step(_ by: Int, in all: [Candidate]) -> KeyPress.Result {
        guard !all.isEmpty else { return .ignored }
        let now = all.firstIndex { $0.id == chosen }
        chosen = all[min(max((now ?? (by > 0 ? -1 : all.count)) + by, 0), all.count - 1)].id
        return .handled
    }

    private func cite() {
        guard let chosen else { return }
        isWorking = true
        let pages = Citation.tidied(pages)
        Task {
            if project.sources[chosen] == nil,
               let entry = OpenRouter.library?.entries.first(where: { $0.id == chosen }) {
                await desk.prepare(entry, for: project.id)
            }
            dismiss()
            if request.isChange {
                desk.editor.changeCitation(to: chosen, pages: pages)
            } else {
                desk.editor.cite(chosen, pages: pages, quote: request.quote)
            }
        }
    }

    // MARK: - Finding

    static func sources(of project: WritingProject) -> [Candidate] {
        project.sources.values.map { source in
            let spans = DraftSpan.marked(source.forms.entry)
            return Candidate(
                id: source.id, text: AttributedString(spans), words: folded(spans.map(\.text).joined())
            )
        }.sorted { ($0.words, $0.id.uuidString) < ($1.words, $1.id.uuidString) }
    }

    static func matching(_ search: String, in candidates: [Candidate]) -> [Candidate] {
        let wanted = folded(search).split(separator: " ")
        return candidates.filter { one in wanted.allSatisfy { one.words.contains($0) } }
    }

    /// The first forty, those whose title or author begins with the words
    /// before the others.
    static func library(_ search: String, without known: Set<UUID>) -> [Candidate] {
        let wanted = folded(search).split(separator: " ")
        guard let first = wanted.first else { return [] }
        var starts: [Candidate] = [], others: [Candidate] = []
        for entry in OpenRouter.library?.entries ?? [] where !known.contains(entry.id) {
            let title = folded(entry.title), author = folded(entry.author ?? "")
            let words = author + " " + title
            guard wanted.allSatisfy({ words.contains($0) }) else { continue }
            let detail = entry.author.map { ", \($0)" } ?? ""
            let one = Candidate(
                id: entry.id, text: AttributedString([DraftSpan(entry.title, .italic), DraftSpan(detail)]),
                words: words
            )
            if (" " + words).contains(" " + first) { starts.append(one) } else { others.append(one) }
            if starts.count == 40 { break }
        }
        return Array((starts + others).prefix(40))
    }

    private static func folded(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
