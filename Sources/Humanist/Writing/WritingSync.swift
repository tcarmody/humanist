import AppKit
import Writing

extension Notification.Name {
    /// A writing project changed on another Mac. `userInfo["projects"]` is
    /// the `Set<UUID>` of those that did.
    static let humanistWritingSynced = Notification.Name("humanistWritingSynced")
}

/// Shares writing projects between Macs through the shared library folder,
/// when *Share library across machines* is on:
///
///     <output folder>/.humanist/Writing/<project>/
///
/// As with marks, each Mac writes only files of its own; `ProjectStore`
/// has the details.
actor WritingSync {

    private let store: ProjectStore
    private let folder: @Sendable () -> URL?
    private var sending: Task<Void, Never>?
    private var hasStarted = false

    /// File access can block, so it gets a queue of its own.
    private let queue = DispatchSerialQueue(label: "Humanist.WritingSync", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    init(store: ProjectStore, folder: @escaping @Sendable () -> URL? = WritingSync.sharedFolder) {
        self.store = store
        self.folder = folder
    }

    @Sendable
    static func sharedFolder() -> URL? {
        guard UserDefaults.standard.bool(
            forKey: ConversionSettingsKeys.shareLibraryAcrossMachines
        ), let root = ConversionOutputResolver.currentRoot() else { return nil }
        return root
            .appendingPathComponent(".humanist", isDirectory: true)
            .appendingPathComponent("Writing", isDirectory: true)
    }

    /// Sync now, every minute, and when the app comes forward.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { _ in Task { await self.sync() } }
        Task {
            while true {
                sync()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// Send a change shortly, with those that follow it.
    nonisolated func changed() {
        Task { await sendSoon() }
    }

    private func sendSoon() {
        guard sending == nil else { return }
        sending = Task {
            try? await Task.sleep(for: .seconds(3))
            sending = nil
            sync()
        }
    }

    func sync() {
        guard let folder = folder() else { return }
        let changed = store.exchange(with: folder) { file in
            guard file.isDatalessFile else { return false }
            // Reading would wait for the download. Ask for it, and read it
            // in a later round.
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
            return true
        }
        guard !changed.isEmpty else { return }
        Task { @MainActor in
            NotificationCenter.default.post(
                name: .humanistWritingSynced, object: nil, userInfo: ["projects": changed]
            )
        }
    }
}
