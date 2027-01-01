import Combine
import Pipeline
import SwiftUI

/// The converter's work that goes on whichever windows are open: watching
/// the Input folder, and taking PDFs and other documents from anywhere in
/// the app.
@MainActor
final class ConversionDesk: ObservableObject {
    /// Set once in `HumanistApp.init`.
    static var shared: ConversionDesk?

    /// The window that asks about facing pages.
    enum Host { case converter, queue }

    let twoUp = TwoUpProcessor()
    @Published private(set) var host = Host.queue
    /// The Welcome sheet, which is the Library window's.
    @Published var showsWelcome = false
    /// How many converter windows are open.
    var converters = 0

    private let queue: QueueViewModel
    private let library: LibraryStore
    private let scanner = InputFolderScanner()
    private var watched: String?
    private var work: Task<Void, Never>?
    private var listeners: Set<AnyCancellable> = []

    init(queue: QueueViewModel, library: LibraryStore) {
        self.queue = queue
        self.library = library
    }

    func start() {
        guard listeners.isEmpty else { return }
        listen(for: .humanistConvertPDF) { [weak self] note in
            guard let self, let url = note.userInfo?["url"] as? URL else { return }
            convert([url], in: converters > 0 ? .converter : .queue)
        }
        listen(for: .humanistShowEPUBDiff) { _ in OpenWindows.shared.open(id: "epub-diff") }
        listen(for: .humanistShowWelcome) { [weak self] _ in
            self?.showsWelcome = true
            OpenWindows.shared.open(id: "library")
        }
        listen(for: UserDefaults.didChangeNotification) { [weak self] _ in self?.watchInput() }
        watchInput()
        if !UserDefaults.standard.bool(forKey: WelcomeSheet.welcomeShownKey) { showsWelcome = true }
        // Building the topics takes long in a large library, so they are
        // ready before they are asked for.
        Task(priority: .utility) { await prewarmConceptGraph(library: library) }
    }

    private func listen(for name: Notification.Name, _ act: @escaping @MainActor (Notification) -> Void) {
        NotificationCenter.default.publisher(for: name)
            .receive(on: DispatchQueue.main)
            .sink { note in MainActor.assumeIsolated { act(note) } }
            .store(in: &listeners)
    }

    /// Follows the two settings. Every change to any setting comes here.
    private func watchInput() {
        let defaults = UserDefaults.standard
        let folder = defaults.string(forKey: ConversionSettingsKeys.outputFolderPath) ?? ""
        let wanted = defaults.bool(forKey: ConversionSettingsKeys.autoScanInputFolder) && !folder.isEmpty
            ? folder : nil
        guard wanted != watched else { return }
        watched = wanted
        scanner.stop()
        if wanted != nil { scanner.start(queue: queue, library: library) }
    }

    /// Puts PDFs in the queue, after asking about facing pages. Documents of
    /// other kinds go straight there. One batch at a time.
    func convert(_ files: [URL], in host: Host) {
        guard !files.isEmpty else { return }
        let (pdfs, documents) = Self.split(files)
        documents.forEach(queue.addPDF)
        if host == .queue { OpenWindows.shared.open(id: "queue") }
        guard !pdfs.isEmpty else { return }
        work = Task { [work] in
            await work?.value
            self.host = host
            for url in await twoUp.process(pdfs) { queue.addPDF(url) }
        }
    }

    private static func split(_ files: [URL]) -> ([URL], [URL]) {
        (files.filter { $0.pathExtension.lowercased() == "pdf" },
         files.filter { $0.pathExtension.lowercased() != "pdf" })
    }
}

/// The question about facing pages, in the window it was asked from.
struct TwoUpSheet: ViewModifier {
    let host: ConversionDesk.Host
    @ObservedObject var desk: ConversionDesk
    @ObservedObject private var twoUp: TwoUpProcessor

    init(host: ConversionDesk.Host, desk: ConversionDesk) {
        self.host = host
        self.desk = desk
        twoUp = desk.twoUp
    }

    func body(content: Content) -> some View {
        // The sheet goes when the processor is done.
        content.sheet(isPresented: Binding(
            get: { twoUp.phase != .idle && desk.host == host }, set: { _ in }
        )) {
            TwoUpProgressSheet(processor: twoUp)
        }
    }
}

/// What was dropped on the Library window.
struct LibraryDrop: Equatable {
    /// EPUBs and folders, which are added with the PDFs inside them.
    var books: [URL] = []
    /// To add as they are or to convert, as the user likes.
    var pdfs: [URL] = []
    /// Word files and others that can only be converted.
    var documents: [URL] = []

    var isEmpty: Bool { books.isEmpty && pdfs.isEmpty && documents.isEmpty }

    init(_ files: [URL], isFolder: (URL) -> Bool = Self.isFolder) {
        for file in files {
            switch file.pathExtension.lowercased() {
            case "epub": books.append(file)
            case "pdf": pdfs.append(file)
            case _ where isFolder(file): books.append(file)
            case _ where DocumentIngest.isSupported(file): documents.append(file)
            default: break
            }
        }
    }

    private static func isFolder(_ file: URL) -> Bool {
        (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }
}
