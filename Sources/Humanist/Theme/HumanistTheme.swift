import SwiftUI
import AppKit

/// Theme identity — each is a distinct palette + typography pairing
/// the user can switch between in Settings → Appearance. Stored
/// under `humanist.theme` in UserDefaults; default is `.system`.
enum HumanistThemeID: String, CaseIterable, Identifiable {
    case system
    case parchment
    case scholarly
    case studio

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system:    return "System"
        case .parchment: return "Parchment"
        case .scholarly: return "Scholarly"
        case .studio:    return "Studio"
        }
    }

    var blurb: String {
        switch self {
        case .system:    return "Default macOS appearance with the system accent color."
        case .parchment: return "Cream paper in a frame of clay, with a terracotta accent. Warm and unhurried."
        case .scholarly: return "Cream paper in a frame of navy, which turns to gold on navy in the dark. Serif titles."
        case .studio:    return "A bright page in a frame of rose, with a vivid accent. Modern and crisp."
        }
    }

    /// Whether this theme prefers serif titles in display contexts
    /// (drop-zone hero, library row title, window subtitles, etc.).
    var usesSerifTitles: Bool {
        switch self {
        case .parchment, .scholarly: return true
        case .system, .studio:       return false
        }
    }
}

/// Single source of truth for the user's chosen theme. SwiftUI's
/// `@AppStorage` propagates within one window's view hierarchy
/// reliably but is *not* reliable across multi-window scenes on
/// macOS — switching the theme in Settings would update some
/// windows immediately and leave others on the previous palette
/// until they redrew for unrelated reasons.
///
/// Exposed as a shared singleton so the chrome modifier and the
/// settings picker both observe the same instance via
/// `@ObservedObject`. We deliberately avoided `@EnvironmentObject`
/// here: the chrome modifier sits at the top of every window's
/// view chain, where the env propagated *up* from inner
/// `.environmentObject` calls isn't visible — the env would have
/// to be set as the outermost modifier on every scene, easy to
/// get wrong, and the lookup failure crashes at runtime.
@MainActor
final class HumanistThemeStore: ObservableObject {
    static let shared = HumanistThemeStore()
    /// `nonisolated` so `HumanistTheme.current` (a free helper) can
    /// read it from any context. Truly immutable — String literal.
    nonisolated static let storageKey = "humanist.theme"

    @Published var themeID: HumanistThemeID {
        didSet {
            UserDefaults.standard.set(themeID.rawValue, forKey: Self.storageKey)
        }
    }

    private var sheets: Task<Void, Never>?

    init() {
        let raw = UserDefaults.standard.string(forKey: Self.storageKey) ?? ""
        self.themeID = HumanistThemeID(rawValue: raw) ?? .system
        sheets = Task { [weak self] in
            for await parent in NotificationCenter.default
                .notifications(named: NSWindow.willBeginSheetNotification)
                .compactMap({ $0.object as? NSWindow }) {
                // The sheet is attached right after this is posted.
                await Task.yield()
                self?.color(parent.attachedSheet)
            }
        }
    }

    /// A sheet is a window of its own, which SwiftUI draws in gray. Alerts
    /// and the panels for opening and saving are left as the Mac has them.
    private func color(_ sheet: NSWindow?) {
        guard themeID != .system, let sheet, !(sheet is NSPanel) else { return }
        sheet.backgroundColor = HumanistTheme.nsColor(.background, in: themeID)
    }
}

extension EnvironmentValues {
    /// The theme of the window, from `humanistChrome()`. Views that hand
    /// colors to a web page or an AppKit view read it, so that they are
    /// updated when the theme changes.
    @Entry var humanistTheme: HumanistThemeID = HumanistTheme.current
}

/// The colors of the current theme.
///
/// Areas (`background`, `bar`, `sidebar`, `page`, `surface`, `desk`) are
/// shape styles that look the theme up in the environment. Under System
/// they are what macOS draws there anyway. `accent`, `divider` and the
/// inks are `Color`s, for places that need one.
enum HumanistTheme {
    static var current: HumanistThemeID {
        let raw = UserDefaults.standard.string(forKey: HumanistThemeStore.storageKey) ?? ""
        return HumanistThemeID(rawValue: raw) ?? .system
    }

    /// Behind everything else in a window.
    static let background = ThemeArea(slot: .background)
    /// Toolbars, pane headers and the strips above and below a page.
    static let bar = ThemeArea(slot: .bar)
    static let sidebar = ThemeArea(slot: .sidebar)
    /// Where text is read or written, and lists of books and papers.
    static let page = ThemeArea(slot: .page)
    /// Cards, fields and quoted text on top of the others.
    static let surface = ThemeArea(slot: .surface)
    /// Around the pages of a PDF.
    static let desk = ThemeArea(slot: .desk)

    // Computed (not stored) so each access returns a fresh
    // `Color` whose identity reflects the current theme. SwiftUI's
    // environment diffing for `.tint` keys on value identity, so a
    // stored-let `Color` (same identity whose underlying NSColor
    // closure resolves at draw time) wouldn't propagate to
    // descendant Toggles / Buttons / etc. when the user picks a new
    // theme.
    static var accent: Color       { Color(nsColor: nsColor(.accent, in: current)) }
    static var accentMuted: Color  { accent.opacity(0.14) }
    static var inkSecondary: Color { Color(nsColor: nsColor(.inkSecondary, in: current)) }
    static var inkTertiary: Color  { Color(nsColor: nsColor(.inkTertiary, in: current)) }
    static var divider: Color      { Color(nsColor: nsColor(.divider, in: current)) }

    enum Slot: CaseIterable {
        case accent
        case background, bar, sidebar, page, surface, desk
        case inkPrimary, inkSecondary, inkTertiary, divider
    }

    /// Follows light and dark by itself.
    static func nsColor(_ slot: Slot, in theme: HumanistThemeID) -> NSColor {
        guard let shade = theme.palette?[slot] else { return systemColor(slot) }
        return NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: dark ? shade.dark : shade.light)
        }
    }

    private static func systemColor(_ slot: Slot) -> NSColor {
        switch slot {
        case .accent:           .controlAccentColor
        case .background, .bar, .sidebar: .windowBackgroundColor
        case .page:             .textBackgroundColor
        case .surface:          .controlBackgroundColor
        case .desk:             .underPageBackgroundColor
        case .inkPrimary:       .labelColor
        case .inkSecondary:     .secondaryLabelColor
        case .inkTertiary:      .tertiaryLabelColor
        case .divider:          .separatorColor
        }
    }

    // MARK: Web pages

    /// The theme for the draft editor's page, by the names of its CSS
    /// variables. Empty values leave the page's own colors.
    static func draftStyle(_ theme: HumanistThemeID) -> [String: String] {
        let slots: [String: Slot] = [
            "paper": .page, "raised": .surface, "ink": .inkPrimary, "quiet": .inkSecondary,
            "faint": .inkTertiary, "line": .divider, "accent": .accent,
        ]
        return slots.mapValues { css($0, in: theme) ?? "" }
    }

    /// Style rules that give a web page the theme's paper, ink and links.
    /// Empty under System, which leaves pages as they are.
    static func pageCSS(_ theme: HumanistThemeID, also selectors: [String] = []) -> String {
        guard let paper = css(.page, in: theme), let ink = css(.inkPrimary, in: theme),
              let accent = css(.accent, in: theme) else { return "" }
        let painted = (["body"] + selectors).joined(separator: ", ")
        // One line, as it is also put into scripts.
        return ":root { color-scheme: light dark; } "
            + "\(painted) { background-color: \(paper) !important; color: \(ink) !important; } "
            + "a[href] { color: \(accent) !important; }"
    }

    /// Nil under System. Needs a page whose `color-scheme` is both.
    static func css(_ slot: Slot, in theme: HumanistThemeID) -> String? {
        theme.palette?[slot].map {
            String(format: "light-dark(#%06x, #%06x)", $0.light, $0.dark)
        }
    }
}

/// One of the theme's areas as a fill or background.
struct ThemeArea: ShapeStyle {
    let slot: HumanistTheme.Slot

    func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        let theme = environment.humanistTheme
        if theme == .system {
            switch slot {
            case .bar: return AnyShapeStyle(.bar)
            // Painting these would cover the window's own materials.
            case .background, .sidebar: return AnyShapeStyle(.clear)
            default: break
            }
        }
        return AnyShapeStyle(Color(nsColor: HumanistTheme.nsColor(slot, in: theme)))
    }
}

// MARK: - palettes

struct ThemePalette {
    struct Shade { let light: UInt32, dark: UInt32 }

    private let shades: [HumanistTheme.Slot: Shade]

    fileprivate init(_ shades: [HumanistTheme.Slot: (UInt32, UInt32)]) {
        self.shades = shades.mapValues { Shade(light: $0.0, dark: $0.1) }
    }

    subscript(slot: HumanistTheme.Slot) -> Shade? { shades[slot] }

    /// Clay and terracotta around cream paper.
    fileprivate static let parchment = ThemePalette([
        .accent:       (0xA94A2A, 0xE08E70),
        .background:   (0xF4E6D6, 0x2A1F19),
        .bar:          (0xEFD5C1, 0x472D20),
        .sidebar:      (0xEACDB7, 0x3B271D),
        .page:         (0xFCF5EA, 0x221A15),
        .surface:      (0xF8EBDB, 0x35281F),
        .desk:         (0xD9C2AC, 0x1A130F),
        .inkPrimary:   (0x2E2620, 0xEDE3D6),
        .inkSecondary: (0x62513F, 0xB9A694),
        .inkTertiary:  (0x8C7A67, 0x877665),
        .divider:      (0xDDC3AD, 0x543D30),
    ])

    /// Navy around cream paper, with gold for navy's part in the dark.
    fileprivate static let scholarly = ThemePalette([
        .accent:       (0x1F3468, 0xD4B36A),
        .background:   (0xF1E7CD, 0x211B14),
        .bar:          (0xCBD4E6, 0x23325F),
        .sidebar:      (0xD5DCEA, 0x1C2849),
        .page:         (0xFBF6E6, 0x1C1711),
        .surface:      (0xF5ECD5, 0x2F271C),
        .desk:         (0xBFC4CC, 0x11151F),
        .inkPrimary:   (0x241F16, 0xEFE8D6),
        .inkSecondary: (0x544B3A, 0xB5AB96),
        .inkTertiary:  (0x857B66, 0x827864),
        .divider:      (0xC6C3B8, 0x3E4253),
    ])

    /// Rose around a page that is almost white, or almost black.
    fileprivate static let studio = ThemePalette([
        .accent:       (0xC81E6E, 0xF472B6),
        .background:   (0xFDEFF6, 0x1E1420),
        .bar:          (0xFAD1E4, 0x431C3C),
        .sidebar:      (0xFBDCEA, 0x331A31),
        .page:         (0xFFFAFC, 0x17111A),
        .surface:      (0xFCEAF3, 0x2D1E30),
        .desk:         (0xE6CFDB, 0x100B12),
        .inkPrimary:   (0x1F1720, 0xF6EEF4),
        .inkSecondary: (0x63505D, 0xB8A3B3),
        .inkTertiary:  (0x927D8B, 0x85717F),
        .divider:      (0xF0C3D8, 0x53304C),
    ])
}

extension HumanistThemeID {
    /// Nil for System, whose colors are the Mac's own.
    var palette: ThemePalette? {
        switch self {
        case .system:    nil
        case .parchment: .parchment
        case .scholarly: .scholarly
        case .studio:    .studio
        }
    }
}

private extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1
        )
    }
}

// MARK: - chrome modifier

extension View {
    /// Apply the Humanist theme to a window scene. Reads the current
    /// theme via `@AppStorage` so changing it in Settings forces a
    /// redraw across every chrome-wrapped surface.
    func humanistChrome() -> some View {
        modifier(HumanistChromeModifier())
    }
}

private struct HumanistChromeModifier: ViewModifier {
    func body(content: Content) -> some View {
        // ViewModifiers with `@ObservedObject` properties don't
        // reliably re-render when the observed object publishes.
        // Wrapping content in a real `View` (not a ViewModifier)
        // gives SwiftUI a stable subscription point — the View's
        // `body` re-evaluates on every store mutation, which
        // forces a redraw of `content` and AppKit re-resolves the
        // dynamic NSColors that back the palette.
        ChromedView(content: content)
    }
}

private struct ChromedView<Content: View>: View {
    @ObservedObject private var store = HumanistThemeStore.shared
    let content: Content

    var body: some View {
        let theme = store.themeID
        let isColored = theme != .system
        // No branch for System: the window's state would be lost when the
        // theme changes.
        content
            // Lists, tables and forms would paint their own white or gray.
            .scrollContentBackground(isColored ? .hidden : .automatic)
            .background(HumanistTheme.background)
            .toolbarBackground(HumanistTheme.bar, for: .windowToolbar)
            .toolbarBackgroundVisibility(isColored ? .visible : .automatic, for: .windowToolbar)
            .tint(HumanistTheme.accent)
            .environment(\.humanistTheme, theme)
    }
}
