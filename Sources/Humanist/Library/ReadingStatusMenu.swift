import SwiftUI

/// The reader's button for a book's reading status. Hidden for books that
/// aren't in the library.
struct ReadingStatusMenu: View {
    let url: URL
    private let shelves = LibraryShelves.shared
    @State private var bookID: UUID?

    var body: some View {
        Group {
            if let bookID {
                let current = shelves.status(of: bookID)
                Menu {
                    Picker("Reading Status", selection: Binding(
                        get: { current },
                        set: { shelves.setStatus($0, for: [bookID]) }
                    )) {
                        ForEach(ReadingStatus.allCases) { status in
                            Label(status.name, systemImage: status.icon).tag(status)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Reading Status", systemImage: current.icon)
                }
                .help("Reading status: \(current.name)")
            }
        }
        // Opening a book can add it to the library.
        .task(id: shelves.contents.counts) { bookID = shelves.bookID(for: url) }
    }
}
