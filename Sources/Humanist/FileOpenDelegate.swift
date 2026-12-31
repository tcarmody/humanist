import AppKit
import LibraryIndexing

/// Receives the files macOS asks the app to open: a double-click or
/// *Open With* in Finder, a drop on the Dock icon, `open -a`, or a link to a
/// passage (`BookLink`).
final class FileOpenDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        FileOpenQueue.shared.receive(urls)
    }
}

/// Holds files that arrive before SwiftUI can open windows, which is the
/// case when opening a file is what started the app.
@MainActor
final class FileOpenQueue {
    static let shared = FileOpenQueue()

    private var waiting: [URL] = []
    private var open: ((URL) -> Void)?

    func receive(_ urls: [URL]) {
        waiting += urls.filter { $0.isFileURL || BookLink($0) != nil }
        flush()
    }

    /// Called while SwiftUI builds the menu bar, so files already waiting
    /// are opened just after, not during that update.
    func connect(_ open: @escaping (URL) -> Void) {
        self.open = open
        if !waiting.isEmpty {
            Task { self.flush() }
        }
    }

    private func flush() {
        guard let open else { return }
        let urls = waiting
        waiting = []
        urls.forEach(open)
    }
}
