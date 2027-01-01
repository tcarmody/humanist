import SwiftUI
import WebKit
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
        func web(_ view: NSView) -> WKWebView? { view as? WKWebView ?? view.subviews.lazy.compactMap(web).first }
        if let page = web(target) {
            var image: NSImage?
            page.takeSnapshot(with: nil) { image = $0; if let e = $1 { print("PICERR", e) } }
            let end = Date().addingTimeInterval(8)
            while image == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            var at = page.convert(page.bounds, to: target)
            if target.isFlipped { at.origin.y = target.bounds.height - at.maxY }
            image?.draw(in: at)
            NSGraphicsContext.restoreGraphicsState()
        }
        let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.6])!
        let text = data.base64EncodedString()
        var i = text.startIndex, n = 0
        while i < text.endIndex {
            let j = text.index(i, offsetBy: 3000, limitedBy: text.endIndex) ?? text.endIndex
            print("PIC \(name) \(n) \(text[i..<j])"); fflush(stdout); i = j; n += 1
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
        let words = "The bridge was older than the town, and the town knew it. "
        for n in 1...12 {
            let c = project.add("\(n). A Chapter about Bridges and Rivers", synopsis: "What this chapter shows, and how it gets there from the last one.", by: "a")
            if n == 1 { first = c }
            project.change(c) { $0.target.set(6_000, by: "a"); $0.statusName.set(OutlineItem.Status.allCases[n % 4].rawValue, by: "a") }
            for s in 1...5 {
                let i = project.add("Section \(s)", under: c, by: "a")
                texts[i] = [DraftBlock(.paragraph, String(repeating: words, count: 95))]
            }
            if n == 1 {
                texts[c] = [DraftBlock(.paragraph, [DraftSpan("It began with "), DraftSpan("a crossing", .italic), DraftSpan("."), .note([[DraftSpan("See the map.")]])]),
                            DraftBlock(.quotation, words), DraftBlock(.listItem(isNumbered: false, level: 0), "A point"), DraftBlock(.paragraph, String(repeating: words, count: 8))]
            }
        }
        for item in [nil, first] as [UUID?] {
            project.add(ProjectMaterial(.book, for: item, bookID: UUID(), title: "The River", author: "Ann Smith", by: "a"))
            project.add(ProjectMaterial(.mark, for: item, bookID: UUID(), markID: UUID(), title: "The River", author: "Ann Smith", quote: String(repeating: words, count: 3), text: "Use this early.", by: "a"))
            project.add(ProjectMaterial(.note, for: item, text: "Ask at the archive.", by: "a"))
            project.add(ProjectMaterial(.source, for: item, quote: "Smith, Ann. The River. Norton, 1999.", by: "a"))
        }
        desk.add(project, texts: texts)
        desk.add(WritingProject(title: "An Essay", by: "a"))
        desk.open(project.id)
        var start = Date()
        desk.change(project.id) { $0.change(first) { $0.title.set("1. Another Title", by: "a") } }
        print("TIME change", Date().timeIntervalSince(start))
        start = Date(); desk.reload(); print("TIME reload", Date().timeIntervalSince(start))
        let size = CGSize(width: 1280, height: 760)
        shoot("section", WritingWindowView(desk: desk, selected: first), size)
        shoot("project-dark", WritingWindowView(desk: desk), size, dark: true)
        desk.keepVersion(of: first, name: "Sent to Ann")
        desk.write([DraftBlock(.paragraph, "It began with a new crossing. " + words)], for: first, in: project.id, knowing: desk.texts[first]?.saves ?? [:])
        desk.savePending()
        shoot("versions", VersionsSheet(desk: desk, item: desk.project(project.id)!.items[first]!), CGSize(width: 820, height: 560))
    }
}
