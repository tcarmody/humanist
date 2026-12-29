import CoreGraphics
import Document
import Foundation

/// A book's extracted pictures with their asset ids, which number them
/// in page order. An id is both the manifest item id and the filename
/// stem.
struct FigureAssets {
    private(set) var assets: [FigureAsset] = []
    private var blocksByPage: [Int: [(block: Block, box: CGRect)]] = [:]

    init(extractions: [Int: [FigureExtractor.ExtractedFigure]]) {
        for (pageIndex, figures) in extractions.sorted(by: { $0.key < $1.key }) {
            for figure in figures {
                let id = String(format: "fig-%05d", assets.count)
                assets.append(FigureAsset(
                    id: id, data: figure.data, mediaType: figure.mediaType,
                    intrinsicSize: figure.intrinsicSize, isCover: false
                ))
                blocksByPage[pageIndex, default: []].append((
                    .figure(assetId: id, alt: "figure", caption: []),
                    figure.regionBox
                ))
            }
        }
    }

    func blocks(onPage pageIndex: Int) -> [(block: Block, box: CGRect)] {
        blocksByPage[pageIndex] ?? []
    }
}
