import AppKit
import SwiftUI
import XCTest
@testable import Humanist

/// Presses real keys in the chat field.
@MainActor
final class ChatInputRowTests: XCTestCase {
    private final class Chat: ObservableObject {
        @Published var text = ""
        @Published var isThinking = false
        var sent: [String] = []
    }

    private struct Row: View {
        @ObservedObject var chat: Chat
        let window: NSWindow

        var body: some View {
            var row = ChatInputRow(text: $chat.text, placeholder: "Ask", isThinking: chat.isThinking) {
                chat.sent.append(chat.text)
                chat.text = ""
            }
            row.window = { [weak window] in window }
            return row
        }
    }

    private var window: NSWindow!
    private var chat: Chat!

    override func setUp() async throws {
        _ = NSApplication.shared
        chat = Chat()
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 160), styleMask: [.titled],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Row(chat: chat, window: window))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        settle()
        let field = try XCTUnwrap(field(in: host))
        XCTAssertTrue(window.makeFirstResponder(field))
        settle()
    }

    override func tearDown() async throws {
        window.close()
        window = nil
        chat = nil
    }

    private func field(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { self.field(in: $0) }.first
    }

    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    private var editor: NSTextView {
        get throws { try XCTUnwrap(window.firstResponder as? NSTextView) }
    }

    private func type(_ text: String) throws {
        try editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        settle()
    }

    private func pressReturn(
        _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false, keypad: Bool = false
    ) throws {
        let key = keypad ? "\u{3}" : "\r"
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: isRepeat, keyCode: keypad ? 76 : 36
        ))
        window.sendEvent(event)
        settle()
    }

    func testReturnSendsAndTheFieldKeepsTheKeyboard() throws {
        try type("What is virtue?")
        try pressReturn()
        XCTAssertEqual(chat.sent, ["What is virtue?"])
        // Held a little too long.
        try pressReturn(isRepeat: true)
        XCTAssertEqual(chat.text, "")
        try type("And vice?")
        try pressReturn(keypad: true)
        XCTAssertEqual(chat.sent, ["What is virtue?", "And vice?"])
    }

    func testShiftReturnStartsANewLineAtTheCursor() throws {
        try type("onetwo")
        try editor.setSelectedRange(NSRange(location: 3, length: 0))
        try pressReturn(.shift)
        XCTAssertEqual(chat.text, "one\ntwo")
        XCTAssertEqual(chat.sent, [])
        try pressReturn()
        XCTAssertEqual(chat.sent, ["one\ntwo"])
    }

    func testReturnKeepsTheTextDuringAnAnswer() throws {
        chat.isThinking = true
        settle()
        try type("Next question")
        try pressReturn()
        XCTAssertEqual(chat.text, "Next question")
        XCTAssertEqual(chat.sent, [])
    }

    func testReturnDoesNotSendAWordStillBeingComposed() throws {
        try editor.setMarkedText(
            "にほん", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        settle()
        try pressReturn()
        XCTAssertEqual(chat.sent, [])
    }
}
