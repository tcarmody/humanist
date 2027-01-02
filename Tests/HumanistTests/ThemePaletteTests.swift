import AppKit
import XCTest
@testable import Humanist

final class ThemePaletteTests: XCTestCase {
    private let areas: [HumanistTheme.Slot] = [.background, .bar, .sidebar, .page, .surface]

    func test_textIsReadableOnEveryArea() throws {
        for theme in HumanistThemeID.allCases where theme != .system {
            let palette = try XCTUnwrap(theme.palette)
            for area in areas {
                let back = try XCTUnwrap(palette[area])
                // Bars and sidebars have icons in the accent, not text.
                let accent = area == .bar || area == .sidebar ? 3 : 4.5
                for (ink, least) in [
                    (HumanistTheme.Slot.inkPrimary, 7.0), (.inkSecondary, 4.5), (.accent, accent),
                ] {
                    let front = try XCTUnwrap(palette[ink])
                    for (name, a, b) in [
                        ("light", front.light, back.light), ("dark", front.dark, back.dark),
                    ] {
                        XCTAssertGreaterThanOrEqual(
                            contrast(a, b), least, "\(theme) \(name): \(ink) on \(area)"
                        )
                    }
                }
            }
        }
    }

    func test_themesHaveEveryColorAndSystemHasNone() {
        XCTAssertNil(HumanistThemeID.system.palette)
        XCTAssertEqual(HumanistTheme.pageCSS(.system), "")
        XCTAssertEqual(Set(HumanistTheme.draftStyle(.system).values), [""])
        for theme in HumanistThemeID.allCases where theme != .system {
            for slot in HumanistTheme.Slot.allCases {
                XCTAssertNotNil(theme.palette?[slot], "\(theme) \(slot)")
            }
        }
    }

    func test_colorFollowsLightAndDark() throws {
        let page = HumanistTheme.nsColor(.page, in: .studio)
        func blue(_ name: NSAppearance.Name) throws -> CGFloat {
            var found: CGFloat = 0
            try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                found = page.usingColorSpace(.sRGB)?.blueComponent ?? 0
            }
            return found
        }
        XCTAssertGreaterThan(try blue(.aqua), 0.9)
        XCTAssertLessThan(try blue(.darkAqua), 0.2)
    }

    /// The contrast ratio of WCAG.
    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ hex: UInt32) -> Double {
            func linear(_ shift: UInt32) -> Double {
                let value = Double(hex >> shift & 0xFF) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
