import Pipeline
import SwiftUI

/// Shows each doubtful word on the scan and in the text, one at a time.
struct ProofreadingSheet: View {
    @ObservedObject var session: ProofreadingSession
    let onDone: () -> Void
    @State private var replacement = ""
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScanView(
                image: session.image, box: session.current?.box, wordHeight: session.wordHeight
            )
                .frame(minHeight: 240, maxHeight: .infinity)
                .overlay { if session.phase == .reading { ProgressView("Reading the page…") } }
            Divider()
            detail
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: 165, alignment: .topLeading)
                .padding(16)
            Divider()
            footer
        }
        .frame(minWidth: 760, idealWidth: 860, minHeight: 600, idealHeight: 700)
        .onAppear { session.start() }
        .onChange(of: session.current?.id, initial: true) { _, _ in
            replacement = session.current?.text ?? ""
            isFieldFocused = session.current?.canReplace == true
        }
    }

    // MARK: - pieces

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Proofread Against Scan").font(.title2.bold())
                Text(progress).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Include words not in the dictionary", isOn: $session.includesDictionaryWords)
                .toggleStyle(.checkbox)
                .help("Also stop at names and unusual words that every reading agrees on")
            Button("Done", action: onDone).keyboardShortcut(.cancelAction)
        }
        .padding(16)
    }

    private var progress: String {
        var text = "Page \(session.pdfPageNumber)"
        if session.phase == .word {
            text += ", word \(session.itemIndex + 1) of \(session.items.count)"
        }
        text += " · \(session.checkedCount) of \(session.pages.count) pages checked"
        if session.replacedCount > 0 {
            text += " · \(session.replacedCount) changed"
        }
        return text
    }

    @ViewBuilder
    private var detail: some View {
        switch session.phase {
        case .reading:
            EmptyView()
        case .word:
            if let word = session.current { wordDetail(word) }
        case .pageIsClean:
            message(
                "checkmark.circle", "Nothing doubtful on this page",
                "The readings of the scan agree with the text."
            )
        case .finished:
            message(
                "checkmark.seal", "Every page has been checked",
                "Save the book to keep your changes and the list of checked pages."
            )
        case .failed(let reason):
            message("exclamationmark.triangle", "Couldn't check this page", reason)
        }
    }

    private func wordDetail(_ word: DoubtfulWord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            let context = session.context
            (
                Text(context.before)
                    + Text(word.text).bold().foregroundColor(.red).underline()
                    + Text(context.after)
            )
            .font(.system(size: 15, design: .serif))
            .lineLimit(3)
            .textSelection(.enabled)

            Text(explanation(word)).font(.callout).foregroundStyle(.secondary)

            HStack(spacing: 8) {
                ForEach(Array(session.suggestions.enumerated()), id: \.element) { index, suggestion in
                    Button(suggestion) { session.replace(with: suggestion) }
                        .keyboardShortcut(
                            KeyEquivalent(Character("\(index + 1)")), modifiers: .option
                        )
                        .help("Replace with “\(suggestion)” (⌥\(index + 1))")
                }
            }
            .disabled(!word.canReplace)

            TextField("Correct word", text: $replacement)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 15))
                .frame(maxWidth: 360)
                .focused($isFieldFocused)
                .disabled(!word.canReplace)
        }
    }

    private func explanation(_ word: DoubtfulWord) -> String {
        if !word.canReplace {
            return "Formatting changes inside this word, so correct it in the Source pane."
        }
        switch word.reason {
        case .readDifferently: return "Another reading of the scan has a different word here."
        case .likelyMisread: return "This isn't a word, but it would be with letters that scans often confuse."
        case .notInDictionary: return "Every reading agrees, but this isn't in the dictionary."
        }
    }

    private func message(_ symbol: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack {
            Button("Back") { session.back() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!session.canGoBack)
                .help("Go back a word (⌘[)")
            Button("Next Page") { session.nextPage() }
                .disabled(session.phase == .finished || session.phase == .reading)
                .help("Go to the next page that hasn't been checked, without marking this one")
            Spacer()
            if let word = session.current {
                Button("Keep Everywhere") { session.keepEverywhere() }
                    .help("Don't stop at “\(word.text)” again until this window closes")
                Button(isChanged(word) ? "Replace" : "Keep") {
                    session.replace(with: replacement)
                }
                .keyboardShortcut(.defaultAction)
            } else {
                Button("Continue") { session.nextPage() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.phase != .pageIsClean)
            }
        }
        .padding(16)
    }

    private func isChanged(_ word: DoubtfulWord) -> Bool {
        let typed = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        return word.canReplace && !typed.isEmpty && typed != word.text
    }
}

/// The scan, enlarged around one word.
private struct ScanView: View {
    let image: CGImage?
    let box: CGRect?
    let wordHeight: CGFloat?

    var body: some View {
        GeometryReader { space in
            if let image {
                let view = ScanCrop(
                    page: CGSize(width: image.width, height: image.height),
                    box: box, wordHeight: wordHeight, view: space.size
                )
                ZStack(alignment: .topLeading) {
                    if let part = image.cropping(to: view.crop) {
                        Image(decorative: part, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: view.shown.width, height: view.shown.height)
                    }
                    if let mark = view.mark {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.yellow.opacity(0.3))
                            .stroke(.orange, lineWidth: 2)
                            .frame(width: mark.width, height: mark.height)
                            .offset(x: mark.minX, y: mark.minY)
                    }
                }
                .frame(width: space.size.width, height: space.size.height)
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .clipped()
        .accessibilityLabel("Scan of the page")
    }
}

/// Which part of the page to show and how large.
struct ScanCrop: Equatable {
    /// In image pixels, from the top left.
    let crop: CGRect
    /// Size on screen.
    let shown: CGSize
    /// The word on screen, inside `shown`.
    let mark: CGRect?

    /// An ordinary word comes out about this tall.
    private static let lineHeight: CGFloat = 30

    init(page: CGSize, box: CGRect?, wordHeight: CGFloat? = nil, view: CGSize) {
        let whole = min(view.width / page.width, view.height / page.height)
        guard let box, box.height > 0, view.width > 0, view.height > 0 else {
            crop = CGRect(origin: .zero, size: page)
            shown = CGSize(width: page.width * whole, height: page.height * whole)
            mark = nil
            return
        }
        let word = CGRect(
            x: box.minX * page.width, y: (1 - box.maxY) * page.height,
            width: box.width * page.width, height: box.height * page.height
        )
        let scale = max(whole, min(3, Self.lineHeight / ((wordHeight ?? box.height) * page.height)))
        let size = CGSize(
            width: min(page.width, view.width / scale),
            height: min(page.height, view.height / scale)
        )
        func start(_ middle: CGFloat, _ length: CGFloat, _ total: CGFloat) -> CGFloat {
            max(0, min(total - length, middle - length / 2)).rounded(.down)
        }
        crop = CGRect(
            x: start(word.midX, size.width, page.width),
            y: start(word.midY, size.height, page.height),
            width: size.width.rounded(.down), height: size.height.rounded(.down)
        )
        shown = CGSize(width: crop.width * scale, height: crop.height * scale)
        mark = CGRect(
            x: (word.minX - crop.minX) * scale - 3, y: (word.minY - crop.minY) * scale - 3,
            width: word.width * scale + 6, height: word.height * scale + 6
        )
    }
}
