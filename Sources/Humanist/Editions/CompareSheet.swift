import SwiftUI

/// Chooses the book to put beside another one.
struct CompareSheet: View {
    let book: LibraryEntry
    let entries: [LibraryEntry]
    let compare: (LibraryEntry) -> Void

    @State private var candidates = EditionFinder.Candidates()
    @State private var search = ""
    @State private var chosen: UUID?
    @FocusState private var isSearching: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let found = search.isEmpty ? [] : self.found
        VStack(alignment: .leading, spacing: 12) {
            Text("Compare \u{201C}\(book.title)\u{201D} with Another Edition").font(.headline).lineLimit(2)
            Text("Choose another edition or a translation. The two open side by side, each passage next to its match.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Find any book by author or title", text: $search)
                .textFieldStyle(.roundedBorder)
                .focused($isSearching)
            List(selection: $chosen) {
                if search.isEmpty {
                    section("Compared Before", candidates.compared)
                    section("Same Title", candidates.sameTitle)
                    section("Same Author", candidates.sameAuthor)
                } else {
                    ForEach(found, content: row)
                }
            }
            .listStyle(.bordered)
            .frame(height: 280)
            .overlay {
                if !search.isEmpty, found.isEmpty {
                    Text("No EPUB in your library matches.").foregroundStyle(.secondary)
                } else if search.isEmpty, candidates.compared.isEmpty, candidates.sameTitle.isEmpty,
                          candidates.sameAuthor.isEmpty {
                    Text("No other book by this author. Type a title to find any book.").foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Compare") {
                    guard let entry = entries.first(where: { $0.id == chosen }) else { return }
                    dismiss()
                    compare(entry)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen == nil)
            }
        }
        .padding(20)
        .frame(width: 540)
        .onAppear {
            let pairs = ReadingStore.shared.records(EditionPair.self)
            candidates = EditionFinder.candidates(
                for: book, in: entries, compared: Set(pairs.compactMap { $0.partner(of: book.id) })
            )
            chosen = (candidates.compared + candidates.sameTitle).first?.id
            isSearching = true
        }
        .onChange(of: search) { if !search.isEmpty { chosen = self.found.first?.id } }
    }

    private var found: [LibraryEntry] {
        let words = Self.folded(search).split(separator: " ")
        return Array(entries.lazy.filter { entry in
            guard entry.id != book.id, !entry.isPDF else { return false }
            let text = Self.folded("\(entry.title) \(entry.author ?? "")")
            return words.allSatisfy { text.contains($0) }
        }.prefix(60))
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    @ViewBuilder
    private func section(_ title: String, _ books: [LibraryEntry]) -> some View {
        if !books.isEmpty { Section(title) { ForEach(books, content: row) } }
    }

    private func row(_ entry: LibraryEntry) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(entry.title).lineLimit(1)
            // Editions of one title differ in little else.
            Text([entry.author, entry.languages.joined(separator: ", "), entry.epubURL.lastPathComponent]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .padding(.vertical, 2)
        .tag(entry.id)
    }
}
