import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The PDF reader window, for PDFs in the library and any other PDF the
/// user opens. The editor's PDF pane is separate; it shares only
/// `PDFViewerController`.
struct PDFViewerView: View {
    let pdfURL: URL

    @StateObject private var model: PDFReaderModel
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("humanist.pdfReader.sidebarTab")
    private var sidebarTab: SidebarTab = .pages
    @AppStorage(HighlightColor.settingKey)
    private var highlightColor: HighlightColor = .yellow
    @State private var isFindShown = false
    @State private var query = ""
    @FocusState private var isFindFocused: Bool

    private enum SidebarTab: String {
        case pages, contents, marks
    }

    init(pdfURL: URL) {
        self.pdfURL = pdfURL
        _model = StateObject(wrappedValue: PDFReaderModel(url: pdfURL))
    }

    var body: some View {
        Group {
            if let document = model.controller.document {
                NavigationSplitView {
                    sidebar
                        .background(HumanistTheme.sidebar)
                        .navigationSplitViewColumnWidth(min: 160, ideal: 200, max: 360)
                } detail: {
                    VStack(spacing: 0) {
                        if isFindShown {
                            findBar
                            Divider()
                        }
                        if model.hasNoText {
                            noTextBanner
                            Divider()
                        }
                        PDFKitView(pdfView: model.controller.pdfView)
                            .background(HumanistTheme.desk)
                    }
                    .frame(minWidth: 480, minHeight: 480)
                    .overlay(alignment: .bottom) { toast }
                }
                .navigationTitle(model.title)
                .navigationSubtitle(
                    "Page \(model.pageIndex + 1) of \(document.pageCount)"
                )
                .toolbar { toolbarContent }
            } else {
                ContentUnavailableView(
                    "Could Not Open PDF",
                    systemImage: "exclamationmark.triangle",
                    description: Text(model.controller.errorMessage ?? "")
                )
            }
        }
        .frame(minWidth: 720, minHeight: 540)
        .task { await model.start(library: library) }
        .onDisappear { model.savePosition() }
        .sheet(item: $model.editedMark) { mark in
            MarkNoteSheet(mark: mark) { model.setNote($0, on: mark) }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            Picker("Sidebar", selection: $sidebarTab) {
                Label("Pages", systemImage: "square.grid.2x2").tag(SidebarTab.pages)
                Label("Contents", systemImage: "list.bullet").tag(SidebarTab.contents)
                Label("Marks", systemImage: "bookmark").tag(SidebarTab.marks)
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .labelsHidden()
            .padding(8)
            Divider()
            switch sidebarTab {
            case .pages: PDFThumbnailSidebar(pdfView: model.controller.pdfView)
            case .contents: contents
            case .marks: marks
            }
        }
    }

    @ViewBuilder
    private var contents: some View {
        if model.contents.isEmpty {
            ContentUnavailableView(
                "No Contents", systemImage: "list.bullet",
                description: Text("This PDF doesn\u{2019}t include a table of contents.")
            )
        } else {
            List(Array(model.contents.enumerated()), id: \.offset) { _, entry in
                Button { model.go(toPage: entry.pdfPage) } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(entry.title).lineLimit(2)
                        Spacer()
                        Text("\(entry.pdfPage + 1)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.sidebar)
        }
    }

    @ViewBuilder
    private var marks: some View {
        if model.marks.isEmpty {
            ContentUnavailableView(
                "No Marks Yet", systemImage: "highlighter",
                description: Text(
                    "Select text and press \u{2303}\u{2318}H to highlight it, or \u{2318}D to bookmark a page."
                )
            )
        } else {
            List(model.marks) { mark in
                Button { model.go(to: mark) } label: { PDFMarkRow(mark: mark) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if mark.kind != .bookmark {
                            HighlightColorPicker(mark: mark) { model.setColor($0, on: mark) }
                        }
                        Button(mark.note == nil ? "Add Note…" : "Edit Note…") {
                            model.editedMark = mark
                        }
                        Button("Delete", role: .destructive) { model.remove(mark) }
                    }
            }
            .listStyle(.sidebar)
        }
    }

    // MARK: - Above the page

    private var findBar: some View {
        HStack(spacing: 8) {
            TextField("Find in this PDF", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
                .focused($isFindFocused)
                .onSubmit { model.findNext() }
                .onChange(of: query) { _, new in model.find(new) }
            Text(findStatus)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button { model.findPrevious() } label: {
                Label("Previous Match", systemImage: "chevron.up")
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(model.matches.isEmpty)
            Button { model.findNext() } label: {
                Label("Next Match", systemImage: "chevron.down")
            }
            .keyboardShortcut("g", modifiers: .command)
            .disabled(model.matches.isEmpty)
            Button("Done") { closeFind() }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .onAppear { isFindFocused = true }
    }

    private var findStatus: String {
        if query.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
        if model.isFinding { return "Finding…" }
        guard let current = model.currentMatch else { return "Not found" }
        return "\(current + 1) of \(model.matches.count)"
    }

    private func closeFind() {
        isFindShown = false
        query = ""
        model.endFind()
    }

    private var noTextBanner: some View {
        HStack {
            Label(
                "This PDF is a scan without text, so find and library search can\u{2019}t read it.",
                systemImage: "text.viewfinder"
            )
            Spacer()
            Button("Convert to EPUB") {
                NotificationCenter.default.post(
                    name: .humanistConvertPDF, object: nil, userInfo: ["url": pdfURL]
                )
                model.show(toast: "Added to the conversion queue.")
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var toast: some View {
        if let message = model.toast {
            Text(message)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 20)
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                model.controller.pdfView.goToPreviousPage(nil)
            } label: { Label("Previous Page", systemImage: "chevron.left") }
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Button {
                model.controller.pdfView.goToNextPage(nil)
            } label: { Label("Next Page", systemImage: "chevron.right") }
                .keyboardShortcut(.rightArrow, modifiers: .command)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.controller.pdfView.zoomOut(nil)
            } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                .keyboardShortcut("-", modifiers: .command)
            Button {
                model.controller.pdfView.zoomIn(nil)
            } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                .keyboardShortcut("=", modifiers: .command)
            Button {
                model.controller.fitPage()
            } label: { Label("Fit Page", systemImage: "rectangle.arrowtriangle.2.inward") }
                .keyboardShortcut("0", modifiers: .command)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.highlightSelection() } label: {
                Label("Highlight", systemImage: "highlighter")
            }
            .help("Highlight the selected text (\u{2303}\u{2318}H)")
            .keyboardShortcut("h", modifiers: [.command, .control])
            .disabled(!model.isReady)
            HighlightColorMenu(selection: $highlightColor)
            ReadingStatusMenu(url: model.url)
            Button { model.toggleBookmark() } label: {
                Label(
                    model.isPageBookmarked ? "Remove Bookmark" : "Bookmark Page",
                    systemImage: model.isPageBookmarked ? "bookmark.fill" : "bookmark"
                )
            }
            .help(model.isPageBookmarked
                ? "Remove this page\u{2019}s bookmark (\u{2318}D)"
                : "Bookmark this page (\u{2318}D)")
            .keyboardShortcut("d", modifiers: .command)
            .disabled(!model.isReady)
            Button {
                if isFindShown { closeFind() } else { isFindShown = true }
            } label: { Label("Find", systemImage: "magnifyingglass") }
                .help("Find in this PDF (\u{2318}F)")
                .keyboardShortcut("f", modifiers: .command)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isReady && !model.isInLibrary {
                Button { Task { await model.addToLibrary() } } label: {
                    Label("Add to Library", systemImage: "books.vertical")
                }
                .help("Keep a copy in your library and search inside it")
            }
            Menu {
                Button("Copy with Citation") { model.copyCitation() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Divider()
                Button("Export Marks…") { exportMarks() }
                    .disabled(model.marks.isEmpty)
                Button("Copy Marks") { model.copyMarks() }
                    .disabled(model.marks.isEmpty)
                Divider()
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([pdfURL])
                }
            } label: { Label("More", systemImage: "ellipsis.circle") }
        }
    }

    private func exportMarks() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue =
            AnnotationMarkdownExporter.defaultFilename(bookTitle: model.title)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.marksAsMarkdown.write(to: url, atomically: true, encoding: .utf8)
            model.show(toast: "Exported marks.")
        } catch {
            model.show(toast: "Export failed: \(error.localizedDescription)")
        }
    }
}

private struct PDFMarkRow: View {
    let mark: Annotation

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: mark.icon)
                .foregroundStyle(mark.tint)
                .imageScale(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Page \(mark.chapterIdx + 1)")
                    .font(.callout.weight(.medium))
                if let text = mark.passageText {
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let note = mark.note {
                    Text(note)
                        .font(.caption.italic())
                        .lineLimit(3)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// For writing a mark’s note.
struct MarkNoteSheet: View {
    let mark: Annotation
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var note: String

    init(mark: Annotation, onSave: @escaping (String) -> Void) {
        self.mark = mark
        self.onSave = onSave
        _note = State(initialValue: mark.note ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Note").font(.headline)
            if let text = mark.passageText {
                Text(text)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            TextEditor(text: $note)
                .font(.body)
                .frame(minHeight: 120)
                .accessibilityLabel("Note")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(note)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
