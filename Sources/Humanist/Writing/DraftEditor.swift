import AppKit
import SwiftUI
import WebKit
import Writing

/// The page in which a draft is written, and what Humanist knows of it. The
/// page is made from `Tools/writing-editor`; its text belongs to
/// `WritingDesk`, which gets every change as it is made.
@MainActor
@Observable
final class DraftEditor: NSObject {

    /// What the toolbar and the status line show.
    struct State: Equatable {
        /// title, p, h, q, ul, ol or note.
        var kind = "p"
        var look: Set<String> = []
        /// Where the cursor is.
        var section: UUID?
        var selectedWords = 0
        var canUndo = false
        var canRedo = false
        var matches = 0
        /// From 1.
        var match = 0
    }

    private struct Section: Equatable {
        let id: UUID
        let depth: Int
        var title: String
        let hint: String
        var blocks: [DraftBlock]
    }

    /// The one in the Writing window, once it has been open.
    fileprivate(set) static weak var onScreen: DraftEditor?

    private(set) var state = State()
    var isFinding = false
    /// The link to change, while the user is asked for it.
    var link: String?
    /// What is to be cited, while the user chooses it.
    var citing: CiteRequest?
    /// A citation whose book the user wants to see.
    var opening: Citation?

    @ObservationIgnored let webView: DraftWebView
    @ObservationIgnored private unowned let desk: WritingDesk
    @ObservationIgnored private var project: UUID?
    /// What the page has, as far as is known.
    @ObservationIgnored private var shown: [Section] = []
    /// What is wanted while the page isn't ready.
    @ObservationIgnored private var waiting: [Section]?
    @ObservationIgnored private var isReady = false
    /// Each time texts are given to the page they get a number, and the page
    /// sends it back with a change. So a change made just before another
    /// Mac's text came in isn't taken for one that knew of it.
    @ObservationIgnored private var version = 0
    @ObservationIgnored private var seen: [Int: [UUID: [String: Int]]] = [:]
    @ObservationIgnored private var titles: [UUID: String] = [:]
    @ObservationIgnored private var savingTitles: Task<Void, Never>?
    @ObservationIgnored private var style: [String: String] = [:]
    private struct Sources: Equatable {
        var forms: [UUID: SourceForms] = [:]
        /// Cited before what the page shows.
        var earlier: Set<UUID> = []
    }
    @ObservationIgnored private var sources = Sources()
    /// What the page has.
    @ObservationIgnored private var givenSources: Sources?
    /// The section to put the cursor in once it is there.
    @ObservationIgnored private var start: UUID?

    init(desk: WritingDesk) {
        self.desk = desk
        let configuration = WKWebViewConfiguration()
        webView = DraftWebView(frame: .zero, configuration: configuration)
        super.init()
        configuration.userContentController.add(Receiver(self), name: "draft")
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.draftUndo.editor = self
        load()
    }

    private func load() {
        isReady = false
        givenSources = nil
        guard let url = Bundle.module.url(
            forResource: "editor", withExtension: "html", subdirectory: "Writing"
        ), let page = try? String(contentsOf: url, encoding: .utf8) else {
            desk.failure = "The editor is missing from this copy of Humanist."
            return
        }
        webView.loadHTMLString(page, baseURL: nil)
    }

    // MARK: - To the page

    /// Show a section with everything inside it, or the whole draft.
    func show(_ project: WritingProject, part: UUID?, texts: [UUID: SectionText]) {
        if self.project != project.id {
            saveTitles()
            self.project = project.id
        }
        var wanted: [Section] = []
        func add(_ node: WritingProject.Node, depth: Int) {
            wanted.append(Section(
                id: node.id, depth: depth, title: titles[node.id] ?? node.item.title.value,
                hint: node.item.synopsis.value, blocks: texts[node.id]?.blocks ?? []
            ))
            for child in node.children { add(child, depth: depth + 1) }
        }
        func find(_ nodes: [WritingProject.Node]) -> WritingProject.Node? {
            for node in nodes {
                if node.id == part { return node }
                if let found = find(node.children) { return found }
            }
            return nil
        }
        let nodes = part == nil ? project.outline : find(project.outline).map { [$0] } ?? []
        for node in nodes { add(node, depth: 0) }
        guard !wanted.isEmpty else { return }
        sources = Sources(forms: project.sources.mapValues(\.forms))
        if part != nil {
            for item in project.itemsInOrder.prefix(while: { $0.id != wanted[0].id }) {
                sources.earlier.formUnion((desk.cited[item.id] ?? []).map(\.source))
            }
        }
        guard isReady else { waiting = wanted; return }
        if wanted != shown { give(wanted) }
        giveSources()
    }

    /// How the sources are written, for the words of the citations.
    private func giveSources() {
        guard isReady, sources != givenSources else { return }
        struct Span: Encodable { let t: String, f: Int }
        struct Forms: Encodable { let note: [Span], short: [Span] }
        func spans(_ text: String) -> [Span] {
            DraftSpan.marked(text).map { Span(t: $0.text, f: $0.look.rawValue) }
        }
        let forms = Dictionary(uniqueKeysWithValues: sources.forms.map {
            ($0.key.uuidString, Forms(note: spans($0.value.note), short: spans($0.value.short)))
        })
        guard let json = try? JSONEncoder().encode(forms) else { return }
        givenSources = sources
        run("draft.sources(JSON.parse(forms), earlier)", [
            "forms": String(decoding: json, as: UTF8.self),
            "earlier": sources.earlier.map(\.uuidString),
        ])
    }

    // MARK: - Citing

    /// Cite a source where the cursor is, in a note of its own or in the one
    /// that is open.
    func cite(_ source: UUID, pages: String, quote: String? = nil) {
        guard isReady else { return }
        refreshSources()
        takeKeyboard()
        run("draft.cite(source, pages, quote)", [
            "source": source.uuidString, "pages": pages, "quote": quote ?? "",
        ])
    }

    /// Give the citation that was clicked another source or page.
    func changeCitation(to source: UUID, pages: String) {
        guard isReady else { return }
        refreshSources()
        takeKeyboard()
        run("draft.setCitation(source, pages)", ["source": source.uuidString, "pages": pages])
    }

    /// A source that was just added may not have come through the window yet.
    private func refreshSources() {
        guard let project = desk.project(project) else { return }
        sources.forms = project.sources.mapValues(\.forms)
        giveSources()
    }

    private func give(_ sections: [Section]) {
        struct Given: Encodable {
            let id: String, depth: Int, title: String, hint: String, blocks: String
        }
        shown = sections
        version += 1
        seen[version] = desk.texts.mapValues(\.saves)
        seen[version - 20] = nil
        do {
            let given = try sections.map {
                Given(
                    id: $0.id.uuidString, depth: $0.depth, title: $0.title, hint: $0.hint,
                    blocks: try DraftJSON.encode($0.blocks)
                )
            }
            run(
                """
                draft.load(JSON.parse(sections).map(one => ({...one, blocks: JSON.parse(one.blocks)})), number)
                """,
                ["sections": String(decoding: try JSONEncoder().encode(given), as: UTF8.self), "number": version]
            )
        } catch {
            desk.failure = error.localizedDescription
        }
        if let start, sections.contains(where: { $0.id == start }) { write(in: start) }
    }

    /// Put the cursor in a section, in its title if that is empty.
    func write(in section: UUID) {
        guard isReady, shown.contains(where: { $0.id == section }) else { start = section; return }
        start = nil
        webView.window?.makeFirstResponder(webView)
        run("draft.start(id)", ["id": section.uuidString])
    }

    func takeKeyboard() { webView.window?.makeFirstResponder(webView) }

    /// `draft.name(argument)`, for buttons and menus.
    func perform(_ name: String, _ argument: String? = nil, focus: Bool = true) {
        guard isReady else { return }
        if focus { webView.window?.makeFirstResponder(webView) }
        run("draft[name](argument)", ["name": name, "argument": argument ?? NSNull()])
    }

    /// Save everything, with what the page hasn't reported yet. False if
    /// something couldn't be saved. A page that doesn't answer isn't waited
    /// for long.
    func finish() async -> Bool {
        if isReady {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                var waiting: CheckedContinuation<Void, Never>? = done
                func go() { waiting?.resume(); waiting = nil }
                webView.callAsyncJavaScript("draft.send()", arguments: [:], in: nil, in: .page) { _ in go() }
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    go()
                }
            }
        }
        saveTitles()
        desk.savePending()
        return !desk.hasPending
    }

    func askForLink() {
        Task {
            let at = try? await webView.callAsyncJavaScript("return draft.link()", contentWorld: .page)
            link = at as? String
        }
    }

    func set(style: [String: String]) {
        guard self.style != style else { return }
        self.style = style
        if isReady { run("draft.style(values)", ["values": style]) }
    }

    private func run(_ script: String, _ arguments: [String: Any]) {
        webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
            if case .failure(let error) = result {
                NSLog("Humanist: editor: %@", String(describing: error))
                _ = self
            }
        }
    }

    // MARK: - From the page

    fileprivate func receive(_ message: [String: Any]) {
        let id = (message["id"] as? String).flatMap(UUID.init)
        switch message["type"] as? String {
        case "ready":
            isReady = true
            if !style.isEmpty { run("draft.style(values)", ["values": style]) }
            if let waiting { self.waiting = nil; give(waiting) }
            giveSources()
        case "text":
            guard let id, let project, let json = message["blocks"] as? String,
                  let number = message["version"] as? Int else { return }
            do {
                let blocks = try DraftJSON.decode(json)
                if let index = shown.firstIndex(where: { $0.id == id }) { shown[index].blocks = blocks }
                desk.write(blocks, for: id, in: project, knowing: seen[number]?[id] ?? [:])
            } catch {
                desk.failure = "A change couldn\u{2019}t be read, so it isn\u{2019}t saved: \(error.localizedDescription)"
            }
        case "title":
            guard let id, let title = message["title"] as? String else { return }
            if let index = shown.firstIndex(where: { $0.id == id }) { shown[index].title = title }
            titles[id] = title
            savingTitles?.cancel()
            savingTitles = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                if !Task.isCancelled { self?.saveTitles() }
            }
        case "state":
            let find = message["find"] as? [String: Int] ?? [:]
            let new = State(
                kind: message["kind"] as? String ?? "p",
                look: Set(message["look"] as? [String] ?? []),
                section: (message["section"] as? String).flatMap(UUID.init),
                selectedWords: message["selectedWords"] as? Int ?? 0,
                canUndo: message["canUndo"] as? Bool ?? false,
                canRedo: message["canRedo"] as? Bool ?? false,
                matches: find["count"] ?? 0, match: find["at"] ?? 0
            )
            if new != state { state = new }
        case "paste":
            // Without its HTML, the page was asked for the text only.
            let isPlain = message["hasHTML"] as? Bool == false
                && NSPasteboard.general.string(forType: .html) != nil
            paste(from: .general, isPlain: isPlain)
        case "citation":
            guard let source = (message["source"] as? String).flatMap(UUID.init) else { return }
            let pages = message["pages"] as? String ?? ""
            if message["opens"] as? Bool == true {
                opening = Citation(source, pages: pages)
            } else {
                citing = CiteRequest(source: source, pages: pages, isChange: true)
            }
        case "open":
            guard let url = (message["url"] as? String).flatMap(URL.init(string:)),
                  ["http", "https", "mailto"].contains(url.scheme?.lowercased()) else { return }
            NSWorkspace.shared.open(url)
        default:
            break
        }
    }

    /// Titles are in the outline's file, which isn't written for each key.
    func saveTitles() {
        savingTitles?.cancel()
        guard let project, !titles.isEmpty else { return }
        let new = titles
        titles = [:]
        desk.change(project) { [mac = desk.mac] project in
            for (id, title) in new { project.change(id) { $0.title.set(title, by: mac) } }
        }
    }

    func paste(from pasteboard: NSPasteboard, isPlain: Bool) {
        let text = pasteboard.string(forType: .string) ?? ""
        var html = pasteboard.string(forType: .html)
        if html == nil, let rtf = pasteboard.data(forType: .rtf),
           let rich = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            html = (try? rich.data(
                from: NSRange(location: 0, length: rich.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.html]
            )).map { String(decoding: $0, as: UTF8.self) }
        }
        guard !text.isEmpty || html != nil else { return }
        run("draft.paste(html, text, plain)", ["html": html ?? "", "text": text, "plain": isPlain])
    }
}

/// The page's messages, without keeping the editor alive.
private final class Receiver: NSObject, WKScriptMessageHandler {
    private weak var editor: DraftEditor?

    init(_ editor: DraftEditor) { self.editor = editor }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        if let body = message.body as? [String: Any] { editor?.receive(body) }
    }
}

extension DraftEditor: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        // Only the page itself. A dropped file or a link would replace it.
        decisionHandler(action.navigationType == .other && action.request.url?.scheme == "about" ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Everything but the last tenth of a second is in `shown`.
        waiting = shown
        load()
    }
}

/// The web view, with the editor's own Undo in the Edit menu instead of the
/// browser's, which knows nothing of the draft, or the window's, which has
/// the changes to the outline.
final class DraftWebView: WKWebView {
    let draftUndo = DraftUndo()
    override var undoManager: UndoManager? { draftUndo }

    @objc func undo(_ sender: Any?) { draftUndo.undo() }
    @objc func redo(_ sender: Any?) { draftUndo.redo() }

    /// Paste and Match Style. The page couldn't tell it from a paste of
    /// rich text that has no HTML, as TextEdit's.
    @objc func pasteAsPlainText(_ sender: Any?) {
        draftUndo.editor?.paste(from: .general, isPlain: true)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            (item as? NSMenuItem)?.title = draftUndo.undoMenuItemTitle
            return draftUndo.canUndo
        case #selector(redo(_:)):
            (item as? NSMenuItem)?.title = draftUndo.redoMenuItemTitle
            return draftUndo.canRedo
        default:
            return super.validateUserInterfaceItem(item)
        }
    }
}

final class DraftUndo: UndoManager {
    fileprivate weak var editor: DraftEditor?

    override var canUndo: Bool { editor?.state.canUndo ?? false }
    override var canRedo: Bool { editor?.state.canRedo ?? false }
    override func undo() { editor?.perform("undo") }
    override func redo() { editor?.perform("redo") }
    override var undoMenuItemTitle: String { "Undo" }
    override var redoMenuItemTitle: String { "Redo" }
    override func registerUndo(withTarget target: Any, selector: Selector, object: Any?) {}
    override func setActionName(_ name: String) {}
}

struct DraftPage: NSViewRepresentable {
    let editor: DraftEditor
    let project: WritingProject
    let part: UUID?
    let texts: [UUID: SectionText]
    let style: [String: String]

    func makeNSView(context: Context) -> DraftWebView {
        DraftEditor.onScreen = editor
        Task { EditorCommandRouter.shared.recompute() }
        return editor.webView
    }

    func updateNSView(_ view: DraftWebView, context: Context) {
        editor.set(style: style)
        editor.show(project, part: part, texts: texts)
    }
}
