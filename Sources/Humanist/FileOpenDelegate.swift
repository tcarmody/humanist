import AppKit

/// Receives the files macOS asks the app to open: a double-click or
/// *Open With* in Finder, a drop on the Dock icon, or `open -a`.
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
        waiting += urls.filter(\.isFileURL)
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
