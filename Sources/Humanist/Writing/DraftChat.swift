import LibraryIndexing
import SwiftUI
import Writing

/// What a question asked beside a draft takes with it.
struct DraftContext {
    let brief: DraftBrief
    /// The books to answer from. Nil for the whole library.
    let books: [LibraryEntry]?

    /// Stands in place of the library chat's own instructions.
    static func instructions(onlyProject: Bool, findText: String, notes: String, length: String) -> String {
        """
        You help someone who is writing an essay or a book. Each question comes with a brief of \
        their project: the outline, the text of the part they are asking about, and the sources, \
        highlights and notes they gathered for it. It also comes with passages from \
        \(onlyProject ? "the books of this project" : "their library"), each labeled \
        `[book:N chapter:M para:K]`.

        The draft is theirs. Say what you see and suggest what could be done, but don't rewrite it \
        and don't write new text for it, even as an example, unless the question asks for wording. \
        Nothing you say changes the draft.

        - Be specific: name the section, and quote the few words of the draft you mean.
        - When asked what is missing, compare the draft with its synopsis, with what was gathered \
        for it, and with what the passages say. Say what is missing, why it matters here, and \
        which passage or note would supply it.
        - When asked about notes or highlights, go by the brief. It says which are quoted or cited \
        already. Judge for yourself whether the user's own notes have found their way into the text.
        - Point out a claim that its source doesn't support, and sources that disagree.
        - The brief may be cut short, and says so where it is. Don't take what isn't shown for \
        missing.
        - If neither the draft nor the passages answer the question, say so. Don't guess.

        Put the label of a passage right after what you take from it. The labels become links that \
        open the book. Never make up a label, and don't give one to the draft itself.

        `search_library(query, top_k?)` finds more passages \
        \(onlyProject ? "in the project's books" : "in the library"). Use it when the passages you \
        were given don't fit the question; search with the words of the subject, not of the question.

        \(findText)

        \(notes)

        \(length)
        """
    }
}

extension WritingDesk {

    /// The project's books that are in the library.
    func libraryBooks(of project: WritingProject) -> [LibraryEntry] {
        let ids = project.bookIDs.union(project.sources.keys)
        return (OpenRouter.library?.entries ?? []).filter { ids.contains($0.id) }
    }

    func brief(of project: WritingProject, part: UUID?) -> DraftBrief {
        DraftBrief(of: project, part: part, texts: texts.mapValues(\.blocks))
    }

    /// A passage that an answer names, ready to be cited where the cursor
    /// is, once the user has looked at it.
    func cite(_ found: BookChatCitation, in id: UUID) {
        guard let url = found.bookEpubURL?.canonicalForFile,
              let entry = OpenRouter.library?.entries.first(where: { $0.epubURL.canonicalForFile == url })
        else {
            failure = "This book isn\u{2019}t in your library any more."
            return
        }
        Task {
            await prepare(entry, for: id)
            let place = entry.isPDF
                ? .other("PDF p. \(found.chapterIndex + 1)")
                : await CitationDetails.load(for: [found], openBook: nil)[found.id]?.place
            let pages = switch place {
            case .pages(let text), .other(let text): text
            case nil: ""
            }
            editor.citing = CiteRequest(source: entry.id, pages: pages)
        }
    }

    /// Keep an answer with the section it is about.
    func keep(_ answer: BookChatMessage, to question: String?, for item: UUID?, in id: UUID) {
        gather([ProjectMaterial(
            .note, for: item, text: Self.note(of: answer, to: question), by: mac
        )], in: id)
    }

    static func note(of answer: BookChatMessage, to question: String?) -> String {
        let places = answer.citations.map { citation in
            let chapter = citation.bookEpubURL?.pathExtension.lowercased() == "pdf"
                ? "p. \(citation.chapterIndex + 1)" : "ch. \(citation.chapterIndex + 1)"
            return "\(citation.bookTitle ?? citation.title), \(chapter)"
        }
        var seen: Set<String> = []
        return [
            question.map { "Asked: \($0)" }, answer.text,
            places.isEmpty ? nil : "From: " + places.filter { seen.insert($0).inserted }.joined(separator: "; "),
        ].compactMap(\.self).joined(separator: "\n\n")
    }
}

/// Questions about the draft, answered from the project's own sources. It
/// can't change the draft.
struct DraftChatView: View {
    let desk: WritingDesk
    let project: WritingProject
    /// The section the questions are about, or nil for the whole draft.
    let part: UUID?
    @ObservedObject var chat: LibraryChatViewModel
    @ObservedObject private var index = VectorIndexCoordinator.shared
    @AppStorage("writing.chat.wholeLibrary") private var asksWholeLibrary = false
    @Environment(\.openWindow) private var openWindow

    static let questions = [
        "What is missing here?",
        "Which of my notes and highlights haven\u{2019}t I used here, and where could they go?",
        "What in these books speaks against what I say here?",
    ]

    var body: some View {
        let books = desk.libraryBooks(of: project)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("About: \(subject)").lineLimit(1).truncationMode(.middle)
                HStack {
                    Picker("Answer from", selection: books.isEmpty ? .constant(true) : $asksWholeLibrary) {
                        Text("Project\u{2019}s books").tag(false)
                        Text("Whole library").tag(true)
                    }
                    .fixedSize()
                    .disabled(books.isEmpty)
                    Spacer()
                    if !chat.messages.isEmpty {
                        Button { chat.clear() } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .disabled(chat.isAnswering)
                            .help("Delete this conversation")
                            .accessibilityLabel("Delete this conversation")
                    }
                }
                if books.isEmpty {
                    Text("No book of your library is in this project yet, so answers come from the whole library.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout)
            .controlSize(.small)
            .padding(10)
            Divider()
            conversation(books)
            Divider()
            if let problem = index.isStable ? chat.errorMessage ?? chat.fallbackNote
                : index.activeDescription ?? "Library indexing in progress" {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
            }
            ChatInputRow(
                text: $chat.input, placeholder: "Ask about this text\u{2026}",
                isThinking: chat.isThinking, isBlocked: !index.isStable
            ) { ask(chat.input, books) }
        }
    }

    private var subject: String {
        guard let part, let item = project.items[part] else { return "the whole draft" }
        return item.title.value.isEmpty ? "Untitled" : item.title.value
    }

    private func conversation(_ books: [LibraryEntry]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if chat.messages.isEmpty {
                        Text("Ask about what you are writing. Answers come from your books, highlights and notes, and nothing here changes the draft.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(chat.messages) { message in
                        VStack(alignment: .leading, spacing: 6) {
                            ChatMessageRow(
                                message: message, onCitationTap: open,
                                onCiteInDraft: { desk.cite($0, in: project.id) }
                            )
                            if message.role == .assistant, !message.text.isEmpty, !isBeingWritten(message) {
                                keepButton(message)
                            }
                        }
                        .id(message.id)
                    }
                    if chat.isThinking || chat.toolStatus != nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(chat.toolStatus ?? "Thinking\u{2026}").foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(Self.questions, id: \.self) { question in
                            Button { ask(question, books) } label: {
                                Text(question).multilineTextAlignment(.leading)
                            }
                            .buttonStyle(.link)
                            .disabled(!index.isStable)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: chat.messages.count) {
                if let last = chat.messages.last { scroll.scrollTo(last.id, anchor: .top) }
            }
            .onAppear {
                if let last = chat.messages.last { scroll.scrollTo(last.id, anchor: .top) }
            }
        }
    }

    /// Words arrive one by one, and `isThinking` ends with the first.
    private func isBeingWritten(_ message: BookChatMessage) -> Bool {
        chat.isAnswering && message.id == chat.messages.last?.id
    }

    @ViewBuilder
    private func keepButton(_ message: BookChatMessage) -> some View {
        let question = chat.messages.prefix { $0.id != message.id }.last { $0.role == .user }?.text
        let note = WritingDesk.note(of: message, to: question)
        if project.allMaterials.contains(where: { $0.kind == .note && $0.text.value == note }) {
            Label("Kept with the notes", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
        } else {
            Button("Keep as Note") { desk.keep(message, to: question, for: part, in: project.id) }
                .buttonStyle(.link)
                .font(.caption)
                .help("Keep this answer with the notes of \u{201C}\(subject)\u{201D}")
        }
    }

    private func ask(_ question: String, _ books: [LibraryEntry]) {
        guard !chat.isAnswering else { return }
        chat.input = question
        desk.savePending()
        let context = DraftContext(
            brief: desk.brief(of: project, part: part), books: asksWholeLibrary || books.isEmpty ? nil : books
        )
        Task { await chat.send(about: context) }
    }

    private func open(_ citation: BookChatCitation) {
        guard let url = citation.bookEpubURL else { return }
        OpenRouter.openInReader(
            url: url, chapterIdx: citation.chapterIndex, paragraphIdx: citation.paragraphIndex,
            openWindow: openWindow
        )
    }
}
