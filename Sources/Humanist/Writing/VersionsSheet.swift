import SwiftUI
import Writing

/// Earlier texts of a section, to read, compare and bring back.
struct VersionsSheet: View {
    let desk: WritingDesk
    let item: OutlineItem
    @State private var versions: [SectionVersion] = []
    @State private var selected: String?
    @State private var showsChanges = true
    @State private var name = ""
    @State private var isNaming = false
    @Environment(\.dismiss) private var dismiss

    private var now: [DraftBlock] { desk.texts[item.id]?.blocks ?? [] }

    /// With the words of the citations.
    private func readable(_ blocks: [DraftBlock]) -> [DraftBlock] {
        blocks.withCitations(from: desk.project(desk.openID)?.sources ?? [:])
    }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                List(selection: $selected) {
                    ForEach(versions) { version in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(version.name.isEmpty ? "Before changes" : version.name).lineLimit(2)
                            Text("\(version.date.formatted(date: .abbreviated, time: .shortened)), \(WritingWindowView.words(version.blocks.wordCount, of: nil))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .tag(version.id)
                    }
                }
                .frame(minWidth: 200, idealWidth: 240, maxWidth: 320)
                .overlay {
                    if versions.isEmpty {
                        ContentUnavailableView(
                            "No Earlier Versions", systemImage: "clock",
                            description: Text("Humanist keeps one before the first change of each day, and before much is deleted.")
                        )
                    }
                }
                ScrollView {
                    if let version = versions.first(where: { $0.id == selected }) {
                        Group {
                            if showsChanges {
                                Text(DraftChanges.shown(from: readable(version.blocks), to: readable(now))).lineSpacing(3)
                            } else {
                                DraftTextView(blocks: readable(version.blocks))
                            }
                        }
                        .textSelection(.enabled)
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Button("Keep Present Version…") { name = ""; isNaming = true }
                    .disabled(now.isEmpty)
                Toggle("Show what changed since", isOn: $showsChanges)
                    .disabled(selected == nil)
                    .help("Red was in the earlier version and is gone. Green is new.")
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Bring Back This Version") {
                    if let version = versions.first(where: { $0.id == selected }) {
                        desk.restore(version, of: item.id)
                        dismiss()
                    }
                }
                .disabled(selected == nil)
                .help("The present text is kept as a version.")
            }
            .padding(14)
        }
        .frame(minWidth: 680, idealWidth: 820, minHeight: 420, idealHeight: 560)
        .onAppear(perform: read)
        .alert("Keep the Present Version", isPresented: $isNaming) {
            TextField("Name, such as \u{201C}Sent to the editor\u{201D}", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Keep") {
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                desk.keepVersion(of: item.id, name: name.isEmpty ? "Kept" : name)
                read()
            }
        }
    }

    private func read() {
        desk.savePending()
        versions = desk.versions(of: item.id)
        if !versions.contains(where: { $0.id == selected }) { selected = versions.first?.id }
    }
}

/// Two texts in one, with what is gone in red and what is new in green.
enum DraftChanges {

    enum Kind: Equatable { case same, gone, new }

    static func parts(from old: String, to new: String) -> [(Kind, String)] {
        let old = words(old), new = words(new)
        var gone: Set<Int> = [], added: Set<Int> = []
        // "here" and "here " are the same word.
        for change in new.map(bare).difference(from: old.map(bare)) {
            switch change {
            case .remove(let offset, _, _): gone.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var out: [(Kind, String)] = []
        func add(_ kind: Kind, _ text: Substring) {
            if out.last?.0 == kind { out[out.count - 1].1 += text } else { out.append((kind, String(text))) }
        }
        var a = 0, b = 0
        while a < old.count || b < new.count {
            if a < old.count, gone.contains(a) {
                add(.gone, old[a]); a += 1
            } else if b < new.count, added.contains(b) {
                add(.new, new[b]); b += 1
            } else {
                guard b < new.count else { break }
                add(.same, new[b]); a += 1; b += 1
            }
        }
        return out
    }

    private static func bare(_ word: Substring) -> String {
        word.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Words, each with the space after it.
    private static func words(_ text: String) -> [Substring] {
        var out: [Substring] = [], start = text.startIndex, hasSpace = false
        for index in text.indices {
            let isSpace = text[index].isWhitespace
            if hasSpace, !isSpace { out.append(text[start..<index]); start = index }
            hasSpace = isSpace
        }
        if start < text.endIndex { out.append(text[start...]) }
        return out
    }

    /// Notes stand in the text in brackets.
    private static func text(_ blocks: [DraftBlock]) -> String {
        blocks.map { block in
            block.spans.map { span in
                span.note.map { " [" + $0.map { $0.map(\.text).joined() }.joined(separator: " ") + "]" } ?? span.text
            }.joined()
        }.joined(separator: "\n\n")
    }

    static func shown(from old: [DraftBlock], to new: [DraftBlock]) -> AttributedString {
        var out = AttributedString()
        for (kind, text) in parts(from: text(old), to: text(new)) {
            var part = AttributedString(text)
            switch kind {
            case .same: break
            case .gone:
                part.foregroundColor = .red
                part.strikethroughStyle = .single
            case .new:
                part.foregroundColor = .green
                part.underlineStyle = .single
            }
            out += part
        }
        return out
    }
}
