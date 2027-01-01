import SwiftUI
import XCTest
import Writing
@testable import Humanist

/// Only on this branch for a moment: shows the new windows in the log.
@MainActor
final class ZZPicturesTests: XCTestCase {
    private func shoot(_ name: String, _ view: some View, _ size: CGSize, dark: Bool = false) {
        let window = NSWindow(contentRect: CGRect(origin: .init(x: 40, y: 40), size: size),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: view.environmentObject(LibraryStore(storeURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))))
        window.setContentSize(size)
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        let target = window.contentView!.superview ?? window.contentView!
        let rep = target.bitmapImageRepForCachingDisplay(in: target.bounds)!
        target.cacheDisplay(in: target.bounds, to: rep)
        let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.6])!
        let text = data.base64EncodedString()
        var i = text.startIndex, n = 0
        while i < text.endIndex {
            let j = text.index(i, offsetBy: 3000, limitedBy: text.endIndex) ?? text.endIndex
            print("PIC \(name) \(n) \(text[i..<j])"); i = j; n += 1
        }
        window.orderOut(nil)
    }

    func test_pictures() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = WritingDesk(store: ProjectStore(directory: folder, mac: "a"), sync: nil)
        var project = WritingProject(title: "On Bridges", author: "A. Writer", by: "a")
        project.target.set(70_000, by: "a")
        var texts: [UUID: [DraftBlock]] = [:]
        var first: UUID!
        for t in ["Dedication", "Introduction: Why Cross", "Part One"] { project.add(t, synopsis: "x", by: "a") }
        let part = project.items.values.first { $0.title.value == "Part One" }!.id
        for n in 1...11 {
            let c = project.add("A Chapter about Bridges and Rivers", synopsis: "What this shows.", under: n < 4 ? part : nil, by: "a")
            if n == 1 { first = c; texts[c] = [DraftBlock(.paragraph, "It began with a crossing.")] }
        }
        project.add("Conclusion", by: "a")
        desk.add(project, texts: texts)
        desk.open(project.id)
        let size = CGSize(width: 1080, height: 640)
        shoot("section", WritingWindowView(desk: desk, selected: first), size)
        shoot("project", WritingWindowView(desk: desk), size, dark: true)
        shoot("export", ExportDraftSheet(desk: desk, request: .init(project: project, section: first)), CGSize(width: 440, height: 330))
        shoot("exportall", ExportDraftSheet(desk: desk, request: .init(project: project, section: nil)), CGSize(width: 440, height: 350))
    }
}
