import AppKit
import SwiftUI

/// The color of a highlight.
///
/// Not an enum, so that a color added by a later version of Humanist is
/// kept, not taken for a damaged file. It's shown as yellow.
public struct HighlightColor: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let yellow = HighlightColor(rawValue: "yellow")
    static let green = HighlightColor(rawValue: "green")
    static let blue = HighlightColor(rawValue: "blue")
    static let pink = HighlightColor(rawValue: "pink")
    static let purple = HighlightColor(rawValue: "purple")

    /// In the order they're offered.
    static let all: [HighlightColor] = [.yellow, .green, .blue, .pink, .purple]

    // MARK: - The color for new highlights

    static let settingKey = "humanist.highlightColor"

    /// The color used last, in either reader.
    static var latest: HighlightColor {
        get {
            UserDefaults.standard.string(forKey: settingKey)
                .map(HighlightColor.init(rawValue:))?.known ?? .yellow
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: settingKey) }
    }

    // MARK: - Appearance

    /// This color, or yellow if this version doesn't know it.
    var known: HighlightColor {
        Self.all.contains(self) ? self : .yellow
    }

    var name: String {
        switch known {
        case .green: "Green"
        case .blue: "Blue"
        case .pink: "Pink"
        case .purple: "Purple"
        default: "Yellow"
        }
    }

    var nsColor: NSColor {
        switch known {
        case .green: .systemGreen
        case .blue: .systemBlue
        case .pink: .systemPink
        case .purple: .systemPurple
        default: .systemYellow
        }
    }

    /// Over the text of a PDF. The other colors are darker than yellow.
    var pdfColor: NSColor {
        nsColor.withAlphaComponent(known == .yellow ? 0.5 : 0.35)
    }

    /// Over the text of an EPUB, and the line under one with a note.
    var css: (background: String, underline: String) {
        switch known {
        case .green: ("rgba(102, 187, 106, 0.42)", "rgba(56, 142, 60, 0.8)")
        case .blue: ("rgba(66, 165, 245, 0.38)", "rgba(25, 118, 210, 0.8)")
        case .pink: ("rgba(240, 98, 146, 0.38)", "rgba(194, 24, 91, 0.8)")
        case .purple: ("rgba(171, 71, 188, 0.34)", "rgba(123, 31, 162, 0.8)")
        default: ("rgba(255, 235, 59, 0.45)", "rgba(255, 152, 0, 0.7)")
        }
    }

    /// A dot for menus, which draw symbols without their color.
    var swatch: NSImage {
        let color = nsColor
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        image.accessibilityDescription = name
        return image
    }
}

extension Annotation {
    /// The color to show. Highlights from before there were colors are
    /// yellow.
    var shownColor: HighlightColor { color?.known ?? .yellow }

    /// For lists of marks.
    var icon: String {
        switch kind {
        case .bookmark: "bookmark.fill"
        case .highlight: "highlighter"
        case .passage: "text.bubble.fill"
        }
    }

    var tint: Color {
        kind == .bookmark ? .blue : Color(nsColor: shownColor.nsColor)
    }
}

/// A choice of color. In a context menu it's a submenu.
struct HighlightColorPicker: View {
    @Binding var selection: HighlightColor

    init(selection: Binding<HighlightColor>) {
        _selection = selection
    }

    /// For the color of `mark`.
    init(mark: Annotation, choose: @escaping @MainActor (HighlightColor) -> Void) {
        // Not `set: choose`: converting the closure crashes Swift 6.3.3.
        _selection = Binding(get: { mark.shownColor }, set: { choose($0) })
    }

    var body: some View {
        Picker("Highlight Color", selection: $selection) {
            ForEach(HighlightColor.all, id: \.self) { color in
                Label { Text(color.name) } icon: { Image(nsImage: color.swatch) }
                    .tag(color)
            }
        }
    }
}

/// The toolbar menu for the color of new highlights.
struct HighlightColorMenu: View {
    @Binding var selection: HighlightColor

    var body: some View {
        Menu {
            HighlightColorPicker(selection: $selection)
                .pickerStyle(.inline)
        } label: {
            Label {
                Text("Highlight Color")
            } icon: {
                Image(nsImage: selection.swatch)
            }
        }
        .help("Color for new highlights: \(selection.name)")
    }
}

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(perform(_:)), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Not used") }

    @objc private func perform(_ sender: Any?) { run() }

    /// A submenu of colors, with a check mark at `selected`.
    static func colors(
        selected: HighlightColor?, choose: @escaping (HighlightColor) -> Void
    ) -> NSMenuItem {
        let item = NSMenuItem(title: "Highlight Color", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for color in HighlightColor.all {
            let choice = ActionMenuItem(color.name) { choose(color) }
            choice.image = color.swatch
            choice.state = color == selected ? .on : .off
            submenu.addItem(choice)
        }
        item.submenu = submenu
        return item
    }
}
