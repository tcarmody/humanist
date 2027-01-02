import SwiftUI

/// What one list adds by itself.
struct PaperFeedView: View {
    let source: PaperSource
    var feeds = PaperFeeds.shared
    @State private var words = ""

    var body: some View {
        let feed = feeds.feed(source), isHere = feeds.isOnHere(source)
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Add new papers to my library automatically", isOn: Binding(
                get: { feed.mac != nil },
                set: { isOn in
                    if isOn { Task { await feeds.switchOn(source) } } else { feeds.switchOff(source) }
                }
            ))
            .font(.headline)
            Text(what).foregroundStyle(.secondary)
            if source == .huggingFace {
                Picker("Papers a day", selection: Binding(
                    get: { feed.count }, set: { feeds.set(source, count: $0) }
                )) {
                    ForEach([1, 2, 3, 5, 10, 15], id: \.self) { Text("\($0)").tag($0) }
                }
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                TextField("Any subject", text: $words)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveWords)
                Text("To get only some, type words or phrases with commas between them, such as \u{201C}agents, memory\u{201D}. A paper needs one of them in its title, summary or authors.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if feed.mac != nil {
                Divider()
                if isHere {
                    Text(status(feed))
                } else {
                    Text("\(feed.macName ?? "Your other Mac") adds them. They come here with your shared library.")
                    Button("Use This Mac Instead") { Task { await feeds.switchOn(source) } }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 360)
        .onAppear { words = feed.words.joined(separator: ", ") }
        .onDisappear(perform: saveWords)
    }

    private func saveWords() { feeds.set(source, words: PaperFeed.words(in: words)) }

    private var what: String {
        switch source {
        case .huggingFace: "The papers of each day with the most votes, once the day is over."
        case .weekly: "All of each week\u{2019}s papers that are on arXiv."
        }
    }

    private func status(_ feed: PaperFeed) -> String {
        if feeds.isRunning { return "Looking for new papers\u{2026}" }
        let rule = "This Mac looks twice a day while Humanist is open."
        guard let date = feed.checkedAt else { return rule }
        return rule + " Last time: \(date.formatted(date: .abbreviated, time: .shortened))."
    }
}
