import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import Writing

/// The cover of the EPUBs made from a project.
struct ProjectCover: SharedRecord {
    static let folder = ReadingStore.Folder.covers

    enum Design: String, Codable, CaseIterable, Sendable {
        case plain, label, arches, picture, none

        var name: String {
            switch self {
            case .plain: "Plain"
            case .label: "Label"
            case .arches: "Arches"
            case .picture: "Picture"
            case .none: "None"
            }
        }
    }

    enum Tone: String, Codable, CaseIterable, Sendable {
        case ink, moss, brick, plum, ochre, paper

        var name: String { rawValue.capitalized }

        var back: Color {
            switch self {
            case .ink: Color(red: 0.13, green: 0.20, blue: 0.33)
            case .moss: Color(red: 0.18, green: 0.31, blue: 0.25)
            case .brick: Color(red: 0.58, green: 0.22, blue: 0.17)
            case .plum: Color(red: 0.33, green: 0.18, blue: 0.32)
            case .ochre: Color(red: 0.83, green: 0.61, blue: 0.24)
            case .paper: Color(red: 0.95, green: 0.92, blue: 0.85)
            }
        }

        /// For words on `back`.
        var front: Color {
            self == .paper || self == .ochre ? Color(red: 0.12, green: 0.11, blue: 0.10) : Color(red: 0.97, green: 0.95, blue: 0.90)
        }
    }

    let project: UUID
    var design = Design.plain
    var tone: Tone
    /// A JPEG of the user's own.
    var picture: Data?
    var updatedAt = Date()

    var key: String { project.uuidString }

    /// Each project starts with a color of its own.
    init(project: UUID) {
        self.project = project
        tone = [.ink, .moss, .brick, .plum][Int(project.uuid.0) % 4]
    }

    static func stored(for project: WritingProject, in store: ReadingStore = .shared) -> ProjectCover {
        store.record(ProjectCover.self, for: project.id.uuidString) ?? ProjectCover(project: project.id)
    }

    func keep(in store: ReadingStore = .shared, sync: ReadingSync? = .shared) {
        let old = store.record(ProjectCover.self, for: key)
        guard old?.design != design || old?.tone != tone || old?.picture != picture else { return }
        if store.save(self) { sync?.changed(key) }
    }

    // MARK: - The picture

    /// The size that bookshops and reading apps ask for.
    static let size = CGSize(width: 1600, height: 2400)

    /// Nil when there is to be no cover.
    @MainActor
    func jpeg(title: String, author: String) -> Data? {
        switch design {
        case .none: return nil
        case .picture where picture != nil: return picture
        default:
            let renderer = ImageRenderer(content: CoverArt(cover: self, title: title, author: author)
                .frame(width: Self.size.width / 4, height: Self.size.height / 4))
            renderer.scale = 4
            renderer.isOpaque = true
            return renderer.cgImage.flatMap(Self.jpeg(of:))
        }
    }

    /// Takes in a picture, no larger than a cover has to be. Nil for a file
    /// that isn't a picture.
    mutating func usePicture(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: Self.size.height,
              ] as CFDictionary), let jpeg = Self.jpeg(of: image) else { return false }
        picture = jpeg
        design = .picture
        return true
    }

    private static func jpeg(of image: CGImage) -> Data? {
        // A JPEG can't be transparent, and would be black there.
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(.white)
        context.fill(all)
        context.draw(image, in: all)
        return context.makeImage().flatMap {
            NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        }
    }
}

/// A cover, two wide to three high, for 400 points of width.
struct CoverArt: View {
    let cover: ProjectCover
    let title: String
    let author: String

    private var name: String { title.isEmpty ? "Untitled" : title }

    var body: some View {
        GeometryReader { space in
            let unit = space.size.width / 400
            ZStack {
                cover.tone.back
                switch cover.design {
                case .label: label(unit)
                case .arches: arches(unit)
                case .plain, .picture, .none: plain(unit)
                }
            }
        }
        .environment(\.colorScheme, .light)
    }

    private func words(
        _ text: String, _ size: CGFloat, lines: Int, _ side: TextAlignment = .center
    ) -> some View {
        Text(text)
            .font(.system(size: size, weight: .medium, design: .serif))
            .multilineTextAlignment(side)
            .lineLimit(lines)
            .minimumScaleFactor(0.35)
    }

    private func plain(_ unit: CGFloat) -> some View {
        VStack(spacing: 0) {
            words(name, 48 * unit, lines: 6)
                .frame(maxHeight: 300 * unit, alignment: .bottom)
                .padding(.top, 70 * unit)
            Rectangle().frame(width: 60 * unit, height: 2 * unit).padding(.vertical, 28 * unit)
            Spacer(minLength: 0)
            words(author, 22 * unit, lines: 2)
        }
        .padding(.horizontal, 40 * unit)
        .padding(.bottom, 52 * unit)
        .frame(maxWidth: .infinity)
        .foregroundStyle(cover.tone.front)
    }

    private func label(_ unit: CGFloat) -> some View {
        ZStack {
            Rectangle().strokeBorder(cover.tone.front.opacity(0.55), lineWidth: 1.5 * unit).padding(18 * unit)
            VStack(spacing: 16 * unit) {
                words(name, 36 * unit, lines: 5)
                if !author.isEmpty {
                    Rectangle().frame(width: 40 * unit, height: 1.5 * unit)
                    words(author, 18 * unit, lines: 2)
                }
            }
            .foregroundStyle(ProjectCover.Tone.paper.front)
            .padding(24 * unit)
            .frame(width: 290 * unit)
            .frame(minHeight: 190 * unit)
            .background(cover.tone == .paper ? .white : ProjectCover.Tone.paper.back)
            .overlay(Rectangle().strokeBorder(ProjectCover.Tone.paper.front.opacity(0.7), lineWidth: unit).padding(7 * unit))
            .offset(y: -90 * unit)
        }
    }

    /// Rows of arches over the lower half, turned the same way each time for
    /// the same project.
    private func arches(_ unit: CGFloat) -> some View {
        let side = 100 * unit
        let bytes = withUnsafeBytes(of: cover.project.uuid) { Array($0) }
        return ZStack(alignment: .bottom) {
            Canvas { canvas, size in
                for row in 0..<3 {
                    for column in 0..<4 {
                        let way = Int(bytes[row * 4 + column]) % 4
                        let box = CGRect(
                            x: CGFloat(column) * side, y: size.height - CGFloat(row + 1) * side,
                            width: side, height: side
                        )
                        let corner = CGPoint(
                            x: way % 2 == 0 ? box.minX : box.maxX, y: way < 2 ? box.minY : box.maxY
                        )
                        canvas.drawLayer { layer in
                            layer.clip(to: Path(box))
                            for (step, strength) in [(1.0, 0.16), (0.72, 0.26), (0.44, 0.5)] {
                                let radius = side * step
                                layer.fill(
                                    Path(ellipseIn: CGRect(
                                        x: corner.x - radius, y: corner.y - radius,
                                        width: radius * 2, height: radius * 2
                                    )), with: .color(cover.tone.front.opacity(strength))
                                )
                            }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 14 * unit) {
                words(name, 42 * unit, lines: 4, .leading)
                words(author, 19 * unit, lines: 2, .leading)
                Spacer(minLength: 0)
            }
            .foregroundStyle(cover.tone.front)
            .padding(.horizontal, 32 * unit)
            .padding(.top, 44 * unit)
            .padding(.bottom, 310 * unit)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Chooses the cover, and shows it.
struct CoverPicker: View {
    @Binding var cover: ProjectCover
    let title: String
    let author: String
    @State private var problem: String?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            preview
                .frame(width: 100, height: 150)
                .clipShape(.rect(cornerRadius: 3))
                .shadow(radius: 2, y: 1)
                .dropDestination(for: URL.self) { files, _ in files.first.map(take) ?? false }
            VStack(alignment: .leading, spacing: 10) {
                Picker("Cover", selection: Binding(get: { cover.design }, set: { design in
                    if design == .picture, cover.picture == nil { choose() } else { cover.design = design }
                })) {
                    ForEach(ProjectCover.Design.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .fixedSize()
                if cover.design == .picture {
                    Button("Choose Picture\u{2026}", action: choose)
                } else if cover.design != .none {
                    HStack(spacing: 8) {
                        ForEach(ProjectCover.Tone.allCases, id: \.self) { tone in
                            Button { cover.tone = tone } label: {
                                Circle().fill(tone.back)
                                    .overlay(Circle().strokeBorder(.secondary.opacity(0.5), lineWidth: 1))
                                    .frame(width: 20, height: 20)
                                    .padding(3)
                                    .overlay(Circle().strokeBorder(cover.tone == tone ? Color.accentColor : .clear, lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                            .help(tone.name)
                            .accessibilityLabel(tone.name)
                            .accessibilityAddTraits(cover.tone == tone ? .isSelected : [])
                        }
                    }
                }
                if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var preview: some View {
        switch cover.design {
        case .none:
            Rectangle().fill(.quaternary).overlay { Text("No cover").font(.caption).foregroundStyle(.secondary) }
        case .picture:
            if let image = cover.picture.flatMap(NSImage.init(data:)) {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 100, height: 150)
                    .background(.quaternary)
            }
        default: CoverArt(cover: cover, title: title, author: author)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture for the cover. Two wide to three high fits best."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = take(url)
    }

    private func take(_ url: URL) -> Bool {
        let isTaken = (try? Data(contentsOf: url)).map { cover.usePicture($0) } ?? false
        problem = isTaken ? nil : "That file isn\u{2019}t a picture Humanist can read."
        return isTaken
    }
}
