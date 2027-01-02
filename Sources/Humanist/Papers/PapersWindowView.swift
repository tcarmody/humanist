import AppKit
import SwiftUI

/// The day's and the week's papers, to pick from.
struct PapersWindowView: View {
    static let windowID = "papers"
    static let title = "Find Papers"

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @AppStorage("papersSource") private var source = PaperSource.huggingFace
    private let lists = PaperLists.shared
    private let feeds = PaperFeeds.shared
    @State private var isSettingFeed = false
    @State private var query = ""
    @State private var selection: Set<Row.ID> = []
    private let adder = PaperAdder.shared
    private let shelf = PaperShelf.shared

    private struct Row: Identifiable {
        /// A paper can be on the list on two days.
        struct ID: Hashable { let group: String, paper: String }
        let id: ID
        let paper: ListedPaper
    }

    private struct Shelf: Identifiable {
        let id: String
        let name: String
        let rows: [Row]
    }

    private var sections: [Shelf] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return lists.groups(source).compactMap { group in
            let rows = group.papers.filter { $0.matches(words) }
                .map { Row(id: .init(group: group.id, paper: $0.id), paper: $0) }
            return rows.isEmpty ? nil : Shelf(id: group.id, name: group.name, rows: rows)
        }
    }

    var body: some View {
        let sections = sections
        VStack(spacing: 0) {
            if let problem = lists.problems[source] { banner(problem) }
            content(sections)
            indexing
        }
        .frame(minWidth: 700, minHeight: 400)
        .navigationTitle(Self.title)
        .navigationSubtitle(subtitle)
        .searchable(text: $query, prompt: "Search these papers")
        .toolbar { toolbar(sections) }
        .task { await lists.checkIfOld() }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification
        )) { _ in Task { await lists.checkIfOld() } }
        .onChange(of: source) { selection = [] }
    }

    private var subtitle: String {
        if lists.loading.contains(source) { return "Checking for new papers…" }
        guard let date = lists.lists[source]?.checkedAt else { return "" }
        return "Checked \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    @ToolbarContentBuilder
    private func toolbar(_ sections: [Shelf]) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("List", selection: $source) {
                ForEach(PaperSource.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        ToolbarItem {
            Button("Add Selected", systemImage: "plus") {
                adder.add(addable(sections), to: library)
            }
            .disabled(addable(sections).isEmpty)
            .help("Add the selected papers to your library")
        }
        ToolbarItem {
            Button {
                isSettingFeed.toggle()
            } label: {
                Label(
                    feeds.feed(source).mac == nil ? "Add Automatically" : "Adding Automatically",
                    systemImage: feeds.feed(source).mac == nil ? "tray.and.arrow.down" : "tray.and.arrow.down.fill"
                )
            }
            .help("Let new papers from this list come into your library by themselves")
            .popover(isPresented: $isSettingFeed) { PaperFeedView(source: source).id(source) }
        }
        ToolbarItem {
            Button("Check Now", systemImage: "arrow.clockwise") {
                Task { await lists.check(source) }
            }
            .disabled(lists.loading.contains(source))
            .help("Check for new papers now")
        }
    }

    private func addable(_ sections: [Shelf]) -> [ListedPaper] {
        sections.flatMap(\.rows).filter { selection.contains($0.id) }.map(\.paper)
            .filter { canAdd($0) }
    }

    private func canAdd(_ paper: ListedPaper) -> Bool {
        guard let id = paper.arxivID, shelf.files[id] == nil else { return false }
        return switch adder.states[id] {
        case .waiting, .working: false
        case .failed, nil: true
        }
    }

    @ViewBuilder
    private func content(_ sections: [Shelf]) -> some View {
        if sections.isEmpty {
            if lists.loading.contains(source) {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if query.isEmpty {
                ContentUnavailableView(
                    "No Papers", systemImage: "newspaper",
                    description: Text("Nothing could be found on \(source.name).")
                )
            } else {
                ContentUnavailableView.search(text: query)
            }
        } else {
            List(selection: $selection) {
                ForEach(sections) { section in
                    Section(section.name) {
                        ForEach(section.rows) { row($0) }
                    }
                }
            }
            .listStyle(.inset)
            .background(HumanistTheme.page)
        }
    }

    private func row(_ row: Row) -> some View {
        let paper = row.paper
        let isSelected = selection.contains(row.id)
        return HStack(alignment: .top, spacing: 12) {
            if source == .huggingFace {
                VStack(spacing: 0) {
                    Image(systemName: "arrowtriangle.up.fill").imageScale(.small)
                    Text("\(paper.votes ?? 0)").monospacedDigit()
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 36)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(paper.votes ?? 0) votes")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(paper.title).font(.headline)
                if !paper.authors.isEmpty {
                    Text(paper.authors.formatted(.list(type: .and)))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(isSelected ? nil : 1)
                }
                let text = paper.note ?? paper.abstract
                if !text.isEmpty {
                    Text(text).lineLimit(isSelected ? nil : 3)
                }
                if isSelected, paper.note != nil, !paper.abstract.isEmpty {
                    Text("Abstract").font(.subheadline.bold()).padding(.top, 4)
                    Text(paper.abstract)
                }
                details(paper)
            }
            Spacer(minLength: 8)
            action(paper)
        }
        .padding(.vertical, 6)
        .contextMenu { menu(paper) }
    }

    @ViewBuilder
    private func details(_ paper: ListedPaper) -> some View {
        let other: PaperSource = source == .huggingFace ? .weekly : .huggingFace
        let isOnBoth = paper.arxivID.map { lists.ids(on: other).contains($0) } ?? false
        HStack(spacing: 8) {
            if isOnBoth {
                Label("Also on \(other.name)", systemImage: "star.fill")
                    .foregroundStyle(HumanistTheme.accent)
            }
            if paper.arxivID == nil {
                Text("Not on arXiv, so it can only be opened in your browser.")
                    .foregroundStyle(.secondary)
            }
            if let id = paper.arxivID, case .failed(let reason) = adder.states[id] {
                Label(reason, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        }
        .font(.caption)
    }

    @ViewBuilder
    private func action(_ paper: ListedPaper) -> some View {
        Group {
            if let id = paper.arxivID {
                if let file = shelf.files[id] {
                    Button("Open") { open(file) }
                        .help("This paper is in your library")
                } else {
                    switch adder.states[id] {
                    case .waiting:
                        Button("Cancel") { adder.cancel(id) }
                            .help("Waiting for the papers before it")
                    case .working(let step):
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(step).font(.caption).foregroundStyle(.secondary)
                        }
                    case .failed:
                        Button("Try Again") { adder.add([paper], to: library) }
                    case nil:
                        Button("Add") { adder.add([paper], to: library) }
                            .help("Add this paper to your library")
                    }
                }
            } else {
                Button("View") { openURL(paper.link) }
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func menu(_ paper: ListedPaper) -> some View {
        if let id = paper.arxivID, let file = shelf.files[id] {
            Button("Open") { open(file) }
        } else if canAdd(paper) {
            Button("Add to Library") { adder.add([paper], to: library) }
        }
        Button(paper.arxivID == nil ? "View in Browser" : "View on arXiv") {
            openURL(paper.link)
        }
        Button("Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(paper.link.absoluteString, forType: .string)
        }
    }

    private func banner(_ problem: String) -> some View {
        HStack {
            Label(problem, systemImage: "exclamationmark.triangle")
            Spacer()
            Link("View the List", destination: source.page)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(HumanistTheme.bar)
    }

    @ViewBuilder
    private var indexing: some View {
        if adder.isIndexing {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Indexing new papers for chat…")
                Spacer()
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(HumanistTheme.bar)
        } else if let problem = adder.indexProblem {
            HStack {
                Label(
                    "New papers aren\u{2019}t indexed for chat yet. \(problem)",
                    systemImage: "exclamationmark.triangle"
                )
                Spacer()
                Button("Try Again") { Task { await adder.index() } }
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(HumanistTheme.bar)
        }
    }

    private func open(_ file: URL) {
        OpenRouter.open(file, openWindow: openWindow)
    }
}
