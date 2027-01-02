import SwiftUI
import Writing

/// The text of a section and everything inside it, or of the whole draft,
/// to write in.
struct DraftPane: View {
    let desk: WritingDesk
    let editor: DraftEditor
    let project: WritingProject
    /// Nil for the whole draft.
    let part: UUID?
    @AppStorage("writing.font") private var font = Font.serif
    @AppStorage("writing.size") private var size = 17
    @State private var wanted = ""
    @State private var replacement = ""
    @State private var link = ""
    @FocusState private var isSearchFocused: Bool
    @Environment(\.openWindow) private var openWindow

    enum Font: String, CaseIterable {
        case serif, sans, mono

        var name: String {
            switch self {
            case .serif: "New York"
            case .sans: "San Francisco"
            case .mono: "Monospaced"
            }
        }

        fileprivate var css: String {
            switch self {
            case .serif: "ui-serif, 'New York', Georgia, serif"
            case .sans: "-apple-system, system-ui, sans-serif"
            case .mono: "ui-monospace, 'SF Mono', Menlo, monospace"
            }
        }
    }

    @Environment(\.humanistTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            formatBar
            Divider()
            if editor.isFinding { findBar; Divider() }
            DraftPage(
                editor: editor, project: project, part: part, texts: desk.texts,
                style: HumanistTheme.draftStyle(theme)
                    .merging(["font": font.css, "size": "\(size)px"]) { $1 }
            )
            Divider()
            statusLine
        }
        .background(HumanistTheme.page)
        .background { keys }
        .onDisappear {
            editor.saveTitles()
            desk.savePending()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.willTerminateNotification
        )) { _ in
            editor.saveTitles()
            desk.savePending()
        }
        .onChange(of: editor.isFinding) {
            if editor.isFinding { isSearchFocused = true } else { editor.perform("find", "") }
        }
        .sheet(item: Binding(get: { editor.citing }, set: { editor.citing = $0 })) {
            CiteSheet(desk: desk, project: project, request: $0)
        }
        .onChange(of: editor.opening) {
            guard let citation = editor.opening else { return }
            editor.opening = nil
            desk.openSource(citation.source, pages: citation.pages, openWindow: openWindow)
        }
        .alert("Link", isPresented: Binding(
            get: { editor.link != nil }, set: { if !$0 { editor.link = nil } }
        )) {
            TextField("https://", text: $link)
            Button("Cancel", role: .cancel) {}
            if editor.link?.isEmpty == false {
                Button("Remove Link", role: .destructive) { editor.perform("setLink", "") }
            }
            Button("Set Link") { editor.perform("setLink", Self.address(link)) }
                .keyboardShortcut(.defaultAction)
        }
        .onChange(of: editor.link) { link = editor.link ?? "" }
    }

    /// "x.org" is meant as a web address.
    static func address(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text.contains("://") || text.lowercased().hasPrefix("mailto:") { return text }
        return text.contains("@") && !text.contains("/") ? "mailto:" + text : "https://" + text
    }

    // MARK: - Format

    private static let kinds = [
        ("p", "Text", "0"), ("h", "Subheading", "1"), ("q", "Quotation", "2"),
        ("ul", "Bulleted List", "3"), ("ol", "Numbered List", "4"),
    ]

    private var formatBar: some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(Self.kinds, id: \.0) { kind, name, key in
                    Button(name) { editor.perform("kind", kind) }
                        .keyboardShortcut(KeyEquivalent(Character(key)), modifiers: [.command, .option])
                }
            } label: {
                Text(Self.kinds.first { $0.0 == editor.state.kind }?.1
                    ?? (editor.state.kind == "title" ? "Title" : "Footnote"))
            }
            .fixedSize()
            .disabled(editor.state.kind == "title" || editor.state.kind == "note")
            .padding(.trailing, 6)
            look("strong", "Bold", "bold", "⌘B")
            look("em", "Italic", "italic", "⌘I")
            look("underline", "Underline", "underline", "⌘U")
            Menu {
                Button("Strikethrough") { editor.perform("look", "struck") }
                Button("Small Capitals") { editor.perform("look", "small_caps") }
                Button("Superscript") { editor.perform("look", "superscript") }
                Button("Subscript") { editor.perform("look", "subscript") }
            } label: { Image(systemName: "textformat") }
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More formatting")
                .accessibilityLabel("More formatting")
            Divider().frame(height: 16).padding(.horizontal, 4)
            button("Footnote", "note.text.badge.plus", "⌥⌘F") { editor.perform("note") }
                .disabled(editor.state.kind == "title" || editor.state.kind == "note")
            button("Cite a Source", "quote.closing", "⌥⌘C") { editor.citing = CiteRequest() }
                .disabled(editor.state.kind == "title")
            button("Link", "link", "⌘K", isOn: editor.state.look.contains("link")) { editor.askForLink() }
                .disabled(editor.state.kind == "title")
            Spacer()
            button("Find and Replace", "magnifyingglass", "⌘F", isOn: editor.isFinding) { editor.isFinding.toggle() }
            Menu {
                Picker("Font", selection: $font) {
                    ForEach(Font.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.inline)
                Divider()
                Button("Larger") { size = min(size + 1, 32) }
                Button("Smaller") { size = max(size - 1, 12) }
                Button("Normal Size") { size = 17 }
            } label: { Image(systemName: "textformat.size") }
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Font and size on screen. Exported files don\u{2019}t change.")
                .accessibilityLabel("Font and size")
        }
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(HumanistTheme.bar)
    }

    private func look(_ name: String, _ title: String, _ icon: String, _ key: String) -> some View {
        button(title, icon, key, isOn: editor.state.look.contains(name)) { editor.perform("look", name) }
            .disabled(editor.state.kind == "title")
    }

    private func button(
        _ title: String, _ icon: String, _ key: String, isOn: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 26, height: 22)
                .background(
                    isOn ? AnyShapeStyle(.tint.opacity(0.22)) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 5)
                )
                .contentShape(Rectangle())
        }
        .help("\(title) (\(key))")
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// Shortcuts that the page doesn't handle itself.
    private var keys: some View {
        Group {
            Button("") { editor.isFinding = true; isSearchFocused = true }.keyboardShortcut("f", modifiers: .command)
            Button("") { editor.citing = CiteRequest() }.keyboardShortcut("c", modifiers: [.command, .option])
            Button("") { editor.askForLink() }.keyboardShortcut("k", modifiers: .command)
            Button("") { editor.perform("next", focus: false) }.keyboardShortcut("g", modifiers: .command)
            Button("") { editor.perform("previous", focus: false) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Button("") { size = min(size + 1, 32) }.keyboardShortcut("+", modifiers: .command)
            Button("") { size = max(size - 1, 12) }.keyboardShortcut("-", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: - Find

    private var findBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                TextField("Find", text: $wanted)
                    .focused($isSearchFocused)
                    .onSubmit { editor.perform("next", focus: false); isSearchFocused = true }
                    .onChange(of: wanted) { editor.perform("find", wanted, focus: false) }
                    .onAppear { isSearchFocused = true; editor.perform("find", wanted, focus: false) }
                    .frame(maxWidth: 220)
                Text(editor.state.matches == 0
                    ? (wanted.isEmpty ? "" : "Not found")
                    : "\(editor.state.match.formatted()) of \(editor.state.matches.formatted())")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 62, alignment: .leading)
                Button { editor.perform("previous", focus: false) } label: { Image(systemName: "chevron.up") }
                    .help("Previous (⇧⌘G)").accessibilityLabel("Previous")
                Button { editor.perform("next", focus: false) } label: { Image(systemName: "chevron.down") }
                    .help("Next (⌘G)").accessibilityLabel("Next")
                Spacer(minLength: 0)
                Button("Done") { editor.isFinding = false }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                TextField("Replace with", text: $replacement).frame(maxWidth: 220)
                Button("Replace") { editor.perform("replace", replacement, focus: false) }
                Button("All") { editor.perform("replaceAll", replacement, focus: false) }
                    .help("Replace everywhere in what is shown")
                Spacer(minLength: 0)
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(HumanistTheme.bar)
    }

    // MARK: - Status

    private var statusLine: some View {
        HStack(spacing: 14) {
            if let section = editor.state.section ?? part, let item = project.items[section] {
                Text(WritingWindowView.words(desk.words[section] ?? 0, of: nil) + " in \u{201C}"
                    + (item.title.value.isEmpty ? "Untitled" : item.title.value) + "\u{201D}")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if editor.state.selectedWords > 0 {
                Text("\(editor.state.selectedWords.formatted()) selected")
            }
            Spacer()
            if desk.cannotSave {
                Label("Not saved", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                Text(desk.hasPending ? "Saving…" : "Saved")
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(HumanistTheme.bar)
    }
}
