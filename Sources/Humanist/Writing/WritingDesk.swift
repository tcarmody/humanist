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
    @ObservationIgnored private var arrivals: AnyCancellable?
    var mac: String { store.mac }

    init(store: ProjectStore, sync: WritingSync?) {
        self.store = store
        self.sync = sync
        projects = store.projects()
        arrivals = NotificationCenter.default.publisher(for: .humanistWritingSynced)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
        if let sync { Task { await sync.start() } }
    }

    func project(_ id: UUID?) -> WritingProject? { projects.first { $0.id == id } }

    func open(_ id: UUID?) {
        openID = id
        readTexts()
    }

    /// After something arrived from another Mac.
    func reload() {
        projects = store.projects()
        readTexts()
    }

    private func readTexts() {
        guard let openID, project(openID) != nil else {
            texts = [:]; words = [:]; undecided = []
            return
        }
        do {
            texts = try store.texts(in: openID)
        } catch {
            failure = error.localizedDescription
        }
        words = texts.mapValues { $0.blocks.wordCount }
        undecided = store.itemsWithOtherTexts(in: openID)
    }

    /// Words in an item and everything below it.
    func wordCount(of node: WritingProject.Node) -> Int {
        node.all.reduce(0) { $0 + (words[$1.id] ?? 0) }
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
        attempt {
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
