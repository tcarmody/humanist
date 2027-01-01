import AppKit
import SwiftUI

/// A window that opens again the next time Humanist starts. The converter
/// and the queue aren't among them.
struct RememberedWindow: Codable, Equatable {
    /// The ids of the scenes in `HumanistApp`.
    enum Kind: String, Codable, CaseIterable {
        case library, reader, editor, notes, papers, writing
        case original = "source-viewer"

        /// One window for each file.
        var needsFile: Bool { self == .reader || self == .editor || self == .original }
    }

    var kind: Kind
    var file: URL?
    /// `NSWindow.frameDescriptor`, which allows for other screens.
    var frame: String?

    func isSameWindow(as other: RememberedWindow) -> Bool {
        kind == other.kind && file == other.file
    }

    /// What to open at the start, the window in front last. Files opened
    /// from Finder come alone.
    static func toOpen(
        _ last: [RememberedWindow], hasFiles: Bool, exists: (URL) -> Bool
    ) -> [RememberedWindow] {
        if hasFiles { return [] }
        var out: [RememberedWindow] = []
        for window in last where !out.contains(where: window.isSameWindow) {
            if window.kind.needsFile {
                guard let file = window.file, exists(file) else { continue }
            }
            out.append(window)
        }
        return out.isEmpty ? [RememberedWindow(kind: .library)] : out
    }

    private static let key = "humanist.openWindows"

    static func save(_ windows: [RememberedWindow], in defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(windows), forKey: key)
    }

    /// Removes them too. They are saved again when Humanist quits, so a book
    /// that makes it crash isn't opened at every start.
    static func take(from defaults: UserDefaults = .standard) -> [RememberedWindow] {
        defer { defaults.removeObject(forKey: key) }
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([RememberedWindow].self, from: data)) ?? []
    }
}

/// Opens windows at the start, and keeps track of the ones that are open.
/// SwiftUI's own restoring is off (see `HumanistApp`), because it follows the
/// system setting that closes windows when quitting.
@MainActor
final class OpenWindows {
    static let shared = OpenWindows()

    private struct Entry {
        weak var window: NSWindow?
        var remembered: RememberedWindow
        var isOpen = true
    }

    private var entries: [Entry] = []
    private var frames: [RememberedWindow] = []
    private var openWindow: OpenWindowAction?
    private var isLaunched = false
    private var isStarted = false

    /// Called while SwiftUI builds the menu bar.
    func connect(_ openWindow: OpenWindowAction) {
        self.openWindow = openWindow
        start()
    }

    func appLaunched() {
        isLaunched = true
        start()
    }

    /// When the app has launched, files that started it have arrived.
    private func start() {
        guard isLaunched, openWindow != nil, !isStarted else { return }
        isStarted = true
        Task {
            ConversionDesk.shared?.start()
            let windows = RememberedWindow.toOpen(
                RememberedWindow.take(), hasFiles: FileOpenQueue.shared.hasReceived,
                exists: { FileManager.default.fileExists(atPath: $0.path) }
            )
            frames = windows
            windows.forEach(open)
        }
    }

    private func open(_ window: RememberedWindow) {
        if let file = window.file {
            openWindow?(id: window.kind.rawValue, value: file)
        } else {
            openWindow?(id: window.kind.rawValue)
        }
    }

    func open(id: String) { openWindow?(id: id) }

    /// A click on the Dock icon. Returns whether AppKit should do the rest,
    /// which is to bring back a minimized window.
    func reopen(hasVisibleWindows: Bool) -> Bool {
        if hasVisibleWindows || NSApp.windows.contains(where: \.isMiniaturized) { return true }
        open(id: RememberedWindow.Kind.library.rawValue)
        return false
    }

    fileprivate func add(_ window: NSWindow, as remembered: RememberedWindow) {
        entries.removeAll { $0.window == nil || $0.window === window }
        entries.append(Entry(window: window, remembered: remembered))
        guard let at = frames.firstIndex(where: remembered.isSameWindow) else { return }
        // After SwiftUI has given the window its size.
        if let frame = frames.remove(at: at).frame {
            Task { window.setFrame(from: frame) }
        }
    }

    fileprivate func set(_ window: NSWindow, isOpen: Bool) {
        guard let at = entries.firstIndex(where: { $0.window === window }) else { return }
        entries[at].isOpen = isOpen
    }

    func save() {
        // A hidden app's windows aren't visible, so they are open until
        // they close.
        let order = NSApp.orderedWindows
        let open = entries.compactMap { entry -> (Int, RememberedWindow)? in
            guard entry.isOpen, let window = entry.window else { return nil }
            var remembered = entry.remembered
            if !window.styleMask.contains(.fullScreen) { remembered.frame = window.frameDescriptor }
            return (order.firstIndex(of: window) ?? order.count, remembered)
        }
        RememberedWindow.save(open.sorted { $0.0 > $1.0 }.map(\.1))
    }
}

extension View {
    /// Opens this window again the next time, if it is open when Humanist
    /// quits.
    func remembered(_ kind: RememberedWindow.Kind, file: URL? = nil) -> some View {
        background(WindowFinder(remembered: RememberedWindow(kind: kind, file: file)))
    }
}

private struct WindowFinder: NSViewRepresentable {
    let remembered: RememberedWindow

    func makeNSView(context: Context) -> FinderView { FinderView(remembered) }
    func updateNSView(_ view: FinderView, context: Context) {}

    final class FinderView: NSView {
        private let remembered: RememberedWindow

        init(_ remembered: RememberedWindow) {
            self.remembered = remembered
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            OpenWindows.shared.add(window, as: remembered)
            center.addObserver(
                self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: window
            )
            // SwiftUI may show a closed window again.
            center.addObserver(
                self, selector: #selector(shown), name: NSWindow.didBecomeKeyNotification, object: window
            )
        }

        @objc private func closed(_ note: Notification) {
            (note.object as? NSWindow).map { OpenWindows.shared.set($0, isOpen: false) }
        }

        @objc private func shown(_ note: Notification) {
            (note.object as? NSWindow).map { OpenWindows.shared.set($0, isOpen: true) }
        }
    }
}
