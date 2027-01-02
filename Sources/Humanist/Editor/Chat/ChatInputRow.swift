import SwiftUI

/// Shared input row for both per-book and library chat panes.
///
/// Pulled out of the two pane views because they had identical input
/// row code with the *same bug*: `TextField(axis: .vertical)` paired
/// with `.textFieldStyle(.roundedBorder)` doesn't grow vertically on
/// macOS. The `.roundedBorder` style is backed by a single-line
/// `NSTextField` internally and silently ignores the vertical axis +
/// `lineLimit` modifiers — wrapping text scrolls horizontally inside
/// a one-line viewport, hiding everything but the tail.
///
/// The fix is to drop `.roundedBorder` and use `.plain` with a
/// custom rounded-rectangle background. SwiftUI's vertical-axis
/// growth behavior works correctly under `.plain`, so
/// `lineLimit(1...5)` actually grows the field as the user types.
struct ChatInputRow: View {
    @Binding var text: String
    let placeholder: String
    let isThinking: Bool
    /// External "send is unavailable" signal — e.g. the library
    /// vector index is being rebuilt and chat reads would race the
    /// writer. Kept separate from `isThinking` because the meaning
    /// is different (thinking = our in-flight LLM call vs blocked
    /// = a different system holding the resource), and only the
    /// library chat pane wires this; per-book chat leaves it false.
    let isBlocked: Bool
    let onSend: () -> Void
    /// Where the keys are pressed. Tests put their own window here.
    var window: () -> NSWindow? = { NSApp.keyWindow }

    init(
        text: Binding<String>,
        placeholder: String,
        isThinking: Bool,
        isBlocked: Bool = false,
        onSend: @escaping () -> Void
    ) {
        self._text = text
        self.placeholder = placeholder
        self.isThinking = isThinking
        self.isBlocked = isBlocked
        self.onSend = onSend
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(
                placeholder,
                text: $text,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .lineLimit(1...5)
            .onKeyPress(keys: [.return, Self.keypadEnter], phases: [.down, .repeat], action: press)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )
            // Return sends, see `press`. ⌘Return still does too.
            Button {
                onSend()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.borderless)
            .disabled(!canSend)
            .keyboardShortcut(.return, modifiers: [.command])
            .help("Send (Return). Shift-Return starts a new line.")
            .accessibilityLabel("Send message")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private static let keypadEnter = KeyEquivalent("\u{3}")

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isThinking && !isBlocked
    }

    /// Return sends, and with Shift or Option starts a new line. When nothing
    /// can be sent, for example during an answer, Return leaves the text alone.
    /// Both wait for the key press to be over: SwiftUI warns when the text
    /// changes during it.
    private func press(_ key: KeyPress) -> KeyPress.Result {
        let editor = window()?.firstResponder as? NSTextView
        // In Japanese, Chinese and the like, Return first accepts the word
        // being composed.
        if editor?.hasMarkedText() == true { return .ignored }
        if !key.modifiers.isDisjoint(with: [.shift, .option]) {
            guard let editor else { return .ignored }
            DispatchQueue.main.async { editor.insertNewlineIgnoringFieldEditor(nil) }
        } else if key.phase == .down, canSend {
            DispatchQueue.main.async { onSend() }
        }
        return .handled
    }
}
