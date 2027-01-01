import AppKit
import LibraryIndexing

/// Receives the files macOS asks the app to open: a double-click or
/// *Open With* in Finder, a drop on the Dock icon, `open -a`, or a link to a
/// passage (`BookLink`).
final class FileOpenDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        FileOpenQueue.shared.receive(urls)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        OpenWindows.shared.appLaunched()
    }

    /// The app goes on without windows, whichever scene comes first.
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        OpenWindows.shared.reopen(hasVisibleWindows: hasVisibleWindows)
    }

    /// Not when the app is asked to quit, which can still be called off.
    func applicationWillTerminate(_ notification: Notification) {
        OpenWindows.shared.save()
    }

    /// The draft's page reports what is typed a moment later, so it is asked
    /// for the last of it first.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let editor = DraftEditor.onScreen else { return .terminateNow }
        Task {
            let isSaved = await editor.finish()
            app.reply(toApplicationShouldTerminate: isSaved || Self.quitsAnyway())
        }
        return .terminateLater
    }

    private static func quitsAnyway() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Your last changes to the draft couldn\u{2019}t be saved."
        alert.informativeText = "If you quit now, they are lost. You can also go back and copy them elsewhere."
        alert.addButton(withTitle: "Go Back")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// Holds files that arrive before SwiftUI can open windows, which is the
/// case when opening a file is what started the app.
@MainActor
final class FileOpenQueue {
    static let shared = FileOpenQueue()

    private var waiting: [URL] = []
    private var open: ((URL) -> Void)?
    private(set) var hasReceived = false

    func receive(_ urls: [URL]) {
        let files = urls.filter { $0.isFileURL || BookLink($0) != nil }
        hasReceived = hasReceived || !files.isEmpty
        waiting += files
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
