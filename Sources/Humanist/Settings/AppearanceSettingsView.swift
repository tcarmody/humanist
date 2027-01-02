import LibraryIndexing
import SwiftUI

/// Settings → Appearance. Lets the user pick among the bundled
/// themes (System / Parchment / Scholarly / Studio). Selection
/// writes to `humanist.theme`; every window's `humanistChrome()`
/// re-renders on the change.
struct AppearanceSettingsView: View {
    @ObservedObject private var store = HumanistThemeStore.shared
    @AppStorage(CitationStyle.userDefaultsKey) private var citationStyle = CitationStyle.chicago

    var body: some View {
        Form {
            Section("Theme") {
                ForEach(HumanistThemeID.allCases) { theme in
                    ThemeRow(theme: theme, selection: $store.themeID)
                }
            }
            Section("Citations") {
                Picker("Style", selection: $citationStyle) {
                    ForEach(CitationStyle.allCases) { Text($0.name).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
        // Match Editor / Conversion / AI panes:
        // `.padding(.vertical)` + explicit width + minHeight so
        // switching tabs doesn't shift content position or jump
        // the window's vertical bounds.
        .padding(.vertical)
        .frame(width: 520)
        .frame(minHeight: 460)
    }
}

private struct ThemeRow: View {
    let theme: HumanistThemeID
    @Binding var selection: HumanistThemeID

    var body: some View {
        Button {
            selection = theme
        } label: {
            HStack(spacing: 14) {
                ThemeSwatch(theme: theme)
                    .frame(width: 56, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(theme.displayName)
                            .font(.headline)
                        if selection == theme {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                    Text(theme.blurb)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A small window in the theme's colors: sidebar, toolbar, page and accent.
private struct ThemeSwatch: View {
    let theme: HumanistThemeID

    var body: some View {
        HStack(spacing: 0) {
            color(.sidebar).frame(width: 16)
            VStack(spacing: 0) {
                color(.bar).frame(height: 11)
                color(.page).overlay {
                    Capsule().fill(color(.accent)).frame(width: 20, height: 5)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }

    private func color(_ slot: HumanistTheme.Slot) -> Color {
        Color(nsColor: HumanistTheme.nsColor(slot, in: theme))
    }
}
