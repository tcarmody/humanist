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

    func test_pictures() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let desk = WritingDesk(store: ProjectStore(directory: folder.appendingPathComponent("Writing"), mac: "a"), sync: nil)
        var project = WritingProject(title: "On Bridges", author: "A. Writer", by: "a")
        let c = project.add("The River and Its Memory", synopsis: "What this shows.", by: "a")
        project.add(ProjectMaterial(.mark, for: c, title: "Water", author: "B. Author", quote: "Rain falls on all of us alike, whatever we built to keep it out.", by: "a"))
        project.add(ProjectMaterial(.source, for: c, quote: "Ong, Walter J. Orality and Literacy. London: Methuen, 1982.", by: "a"))
        desk.add(project, texts: [c: [DraftBlock(.paragraph, [
            DraftSpan("It began with \u{201C}a crossing that nobody remembered\u{201D} and then \u{201C}the long summer of the flood.\u{201D}"),
            .note([[.cite(Citation(UUID(), pages: "12"))]]), DraftSpan(" Also \u{201C}nobody ever said this\u{201D}."),
        ])]])
        desk.open(project.id)
        let chats = folder.appendingPathComponent("Chats")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        struct Payload: Encodable { let version = 1; let messages: [BookChatMessage] }
        let cite = BookChatCitation(chapterIndex: 2, title: "Water", resourceID: "", bookEpubURL: URL(fileURLWithPath: "/a.epub"), bookTitle: "Water and Its Uses", paragraphIndex: 4)
        try encoder.encode(Payload(messages: [
            BookChatMessage(role: .user, text: "What is missing here?"),
            BookChatMessage(role: .assistant, text: "The synopsis promises the **flood of 1910**, and the text stops before it. Your highlight in *Water* would supply it.", citations: [cite], createdAt: Date().addingTimeInterval(5)),
        ])).write(to: chats.appendingPathComponent("writing-\(project.id.uuidString).json"))
        let size = CGSize(width: 290, height: 620)
        shoot("chat", DraftChatView(desk: desk, project: project, part: c, chat: desk.chat(about: project.id)), size)
        desk.checker.check(project, part: nil)
        for _ in 0..<100 where desk.checker.progress != nil { try await Task.sleep(for: .milliseconds(50)) }
        shoot("check", SourceCheckView(checker: desk.checker, project: project, part: nil) { _ in }, size)
        shoot("window", WritingWindowView(desk: desk, selected: c), CGSize(width: 1080, height: 640))
    }
}
