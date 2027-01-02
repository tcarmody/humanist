import Combine
import Foundation
import Observation
import Writing

/// The writing projects, for the Writing window.
@MainActor
@Observable
final class WritingDesk {

    static let shared: WritingDesk = {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0]
        let store = ProjectStore(
            directory: support.appendingPathComponent("Humanist/Writing", isDirectory: true),
            mac: ReadingSync.thisMac()
        )
        return WritingDesk(store: store, sync: WritingSync(store: store))
    }()

    /// By name.
    private(set) var projects: [WritingProject] = []
    /// The texts of the open project's sections.
    private(set) var texts: [UUID: SectionText] = [:]
    /// Words in each section's own text.
    private(set) var words: [UUID: Int] = [:]
    /// What each section cites, in order.
    private(set) var cited: [UUID: [Citation]] = [:]
    /// Sections that two Macs wrote without knowing of each other.
    private(set) var undecided: Set<UUID> = []
    private(set) var openID: UUID?
    /// The project whose books the Library window should show; it clears
    /// this.
    var shownInLibrary: UUID?
    /// Shown to the user, then cleared.
    var failure: String?

    @ObservationIgnored let store: ProjectStore
    @ObservationIgnored private let sync: WritingSync?
    /// Kept while the window is closed, with its Undo.
    @ObservationIgnored private(set) lazy var editor = DraftEditor(desk: self)
    @ObservationIgnored private var arrivals: AnyCancellable?
    var mac: String { store.mac }
    /// The conversations about each project, kept while the app runs, so
    /// that an answer still arrives when the chat isn't shown.
    @ObservationIgnored private var chats: [UUID: LibraryChatViewModel] = [:]
    /// What the last check of the sources found.
    @ObservationIgnored private(set) lazy var checker = SourceChecker(desk: self)

    init(store: ProjectStore, sync: WritingSync?) {
        self.store = store
        self.sync = sync
        projects = store.projects()
        arrivals = NotificationCenter.default.publisher(for: .humanistWritingSynced)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
        if let sync { Task { await sync.start() } }
    }

    /// Kept on this Mac only, like other chats.
    func chat(about id: UUID) -> LibraryChatViewModel {
        if let known = chats[id] {
            known.library = OpenRouter.library
            return known
        }
        let folder = store.directory.deletingLastPathComponent().appendingPathComponent("Chats", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let new = LibraryChatViewModel(kind: .writing, transcriptURL: folder.appendingPathComponent("writing-\(id.uuidString).json"))
        new.library = OpenRouter.library
        chats[id] = new
        return new
    }

    func project(_ id: UUID?) -> WritingProject? { projects.first { $0.id == id } }

    func open(_ id: UUID?) {
        savePending()
        openID = id
        readTexts()
        if let id { Task { await updateSources(of: id) } }
    }

    /// Everything a project cites, in the order it is read.
    func citations(in id: UUID) -> [Citation] {
        guard id == openID, let project = project(id) else { return [] }
        return project.itemsInOrder.flatMap { cited[$0.id] ?? [] }
    }

    /// After something arrived from another Mac.
    func reload() {
        savePending()
        projects = store.projects()
        readTexts()
        // The project itself may have just come, or new sources in it.
        if let openID { Task { await updateSources(of: openID, onlyMissing: true) } }
    }

    private func readTexts() {
        guard let openID, project(openID) != nil else {
            texts = [:]; words = [:]; cited = [:]; undecided = []
            return
        }
        do {
            texts = try store.texts(in: openID)
        } catch {
            failure = error.localizedDescription
        }
        words = texts.mapValues { $0.blocks.wordCount }
        cited = texts.mapValues(\.blocks.citations)
        undecided = store.itemsWithOtherTexts(in: openID)
    }

    /// Words in an item and everything below it.
    func wordCount(of node: WritingProject.Node) -> Int {
        node.all.reduce(0) { $0 + (words[$1.id] ?? 0) }
    }

    // MARK: - Writing

    private struct Pending {
        let project: UUID
        let blocks: [DraftBlock]
        /// The saves the editor had seen.
        let known: [String: Int]
    }

    /// What was typed and isn't in a file yet, for a second at most.
    @ObservationIgnored private var pending: [UUID: Pending] = [:]
    @ObservationIgnored private weak var undoManager: UndoManager?
    @ObservationIgnored private var saving: Task<Void, Never>?
    private(set) var hasPending = false
    /// The last save failed. What was typed is kept and tried again.
    private(set) var cannotSave = false

    /// Take a section's text from the editor, to be saved shortly.
    func write(_ blocks: [DraftBlock], for item: UUID, in project: UUID, knowing known: [String: Int]) {
        // Its own saves since then are known too.
        let known = known.merging([mac: texts[item]?.saves[mac] ?? 0], uniquingKeysWith: max)
        pending[item] = Pending(project: project, blocks: blocks, known: known)
        if project == openID {
            texts[item, default: SectionText()].blocks = blocks
            let now = blocks.citations
            if now != cited[item] ?? [] {
                cited[item] = now
                adoptSources(for: now, in: project)
            }
        }
        if !hasPending { hasPending = true }
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.cannotSave == true ? 10 : 1))
            guard !Task.isCancelled else { return }
            self?.savePending()
        }
    }

    /// Save now what was typed. Before anything else touches the texts, and
    /// before the window or the app closes.
    func savePending() {
        saving?.cancel()
        saving = nil
        guard !pending.isEmpty else { return }
        var isShown = false
        for (item, change) in pending {
            do {
                let title = self.project(change.project)?.items[item]?.title.value ?? ""
                let saved = try store.save(
                    change.blocks, for: item, in: change.project, title: title, knowing: change.known
                )
                pending[item] = nil
                if change.project == openID {
                    texts[item] = saved
                    words[item] = saved.blocks.wordCount
                    isShown = true
                }
            } catch {
                if !cannotSave {
                    cannotSave = true
                    failure = "What you wrote couldn\u{2019}t be saved: \(error.localizedDescription) Humanist keeps it and tries again."
                }
            }
        }
        if pending.isEmpty {
            cannotSave = false
            hasPending = false
        } else {
            saving = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.savePending()
            }
        }
        if isShown, let openID { undecided = store.itemsWithOtherTexts(in: openID) }
        sync?.changed()
    }

    // MARK: - Earlier versions

    func versions(of item: UUID) -> [SectionVersion] {
        guard let openID else { return [] }
        return store.versions(of: item, in: openID)
    }

    func keepVersion(of item: UUID, name: String) {
        guard let openID else { return }
        savePending()
        attempt { try store.keep(texts[item]?.blocks ?? [], name: name, of: item, in: openID) }
    }

    /// Bring back an earlier text. The present one becomes a version.
    func restore(_ version: SectionVersion, of item: UUID) {
        guard let openID else { return }
        savePending()
        attempt {
            if let now = texts[item]?.blocks, !now.isEmpty, now != version.blocks {
                try store.keep(now, name: "Before going back", of: item, in: openID)
            }
            texts[item] = try store.save(
                version.blocks, for: item, in: openID,
                title: project(openID)?.items[item]?.title.value ?? "", knowing: texts[item]?.saves
            )
            words[item] = version.blocks.wordCount
            cited[item] = version.blocks.citations
        }
    }

    /// Open a daily copy as a project of its own.
    func openBackup(_ day: String, of id: UUID) -> UUID? {
        savePending()
        var new: UUID?
        attempt {
            new = try store.openBackup(day, of: id) { "\($0) (copy of \(Self.name(ofDay: day)))" }
            projects = store.projects()
        }
        return new
    }

    static func name(ofDay day: String) -> String {
        let style = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        return (try? Date(day, strategy: style))?.formatted(date: .long, time: .omitted) ?? day
    }

    // MARK: - Changes

    /// Change a project and save it.
    func change(_ id: UUID, _ change: (inout WritingProject) -> Void) {
        attempt {
            guard let changed = try store.change(id, change) else { return }
            if let index = projects.firstIndex(where: { $0.id == id }) {
                projects[index] = changed
            }
        }
    }

    /// Gather books, marks or notes for a project. What it already has in
    /// the same place isn't added again.
    func gather(_ materials: [ProjectMaterial], in id: UUID) {
        change(id) { project in
            for material in materials where !project.has(material) { project.add(material) }
        }
        Task { await updateSources(of: id, onlyMissing: true) }
    }

    /// Returns whether it was saved.
    @discardableResult
    func add(_ project: WritingProject, texts: [UUID: [DraftBlock]] = [:]) -> Bool {
        attempt {
            try store.add(project, texts: texts)
            projects = store.projects()
        }
    }

    /// Add imported sections to a project. The texts are saved first, so
    /// that the outline never names one that is missing. Text from before
    /// the first heading goes to the section they are added to, if that has
    /// none yet.
    @discardableResult
    func add(
        _ sections: [DraftSection], to id: UUID, under parent: UUID?, asSynopses: Bool
    ) -> Bool {
        savePending()
        return attempt {
            guard var project = store.project(id) else { return }
            var sections = sections
            var opening: [DraftBlock]?
            if let parent, !asSynopses, let first = sections.first, first.isOpening,
               try store.text(of: parent, in: id)?.blocks.isEmpty != false {
                opening = first.blocks
                sections.removeFirst()
            }
            var texts = project.add(sections, under: parent, asSynopses: asSynopses, by: mac)
            if let parent { texts[parent] = opening }
            for (item, blocks) in texts {
                try store.save(
                    blocks, for: item, in: id, title: project.items[item]?.title.value ?? ""
                )
            }
            try store.change(id) { $0.merge(project) }
            projects = store.projects()
            readTexts()
        }
    }

    func rename(_ id: UUID, to title: String) {
        change(id) { $0.title.set(title, by: mac) }
        projects = store.projects()
    }

    typealias Step = @MainActor @Sendable (WritingDesk) -> Void

    /// Let a change that was just made be undone, and made again.
    func register(_ name: String, in undo: UndoManager?, back: @escaping Step, again: @escaping Step) {
        undoManager = undo
        undo?.registerUndo(withTarget: self) { desk in
            MainActor.assumeIsolated {
                back(desk)
                // While undoing, this is what Redo does.
                desk.register(name, in: desk.undoManager, back: again, again: back)
            }
        }
        undo?.setActionName(name)
    }

    func setDeleted(_ isDeleted: Bool, _ id: UUID) {
        attempt {
            try store.change(id) { $0.isDeleted.set(isDeleted, by: mac) }
            projects = store.projects()
        }
    }

    func otherTexts(of item: UUID) -> [(mac: String, text: SectionText)] {
        guard let openID else { return [] }
        return store.otherTexts(of: item, in: openID).sorted { $0.key < $1.key }
            .map { ($0.key, $0.value) }
    }

    /// Settle on one of two versions of a section's text.
    func settle(on blocks: [DraftBlock], for item: UUID) {
        guard let openID else { return }
        savePending()
        attempt {
            try store.settle(
                on: blocks, for: item, in: openID,
                title: project(openID)?.items[item]?.title.value ?? ""
            )
            readTexts()
        }
    }

    @discardableResult
    private func attempt(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            sync?.changed()
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }
}
