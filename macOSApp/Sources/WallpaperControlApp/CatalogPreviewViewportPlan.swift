import Foundation

/// Build once when catalog data changes, rather than on every scroll update.
struct CatalogPreviewViewportIndex: Sendable {
    let wallpaperIDs: [String]
    let indicesByID: [String: Int]

    init(wallpaperIDs: [String]) {
        var indices: [String: Int] = [:]
        var ids: [String] = []
        ids.reserveCapacity(wallpaperIDs.count)
        for id in wallpaperIDs where indices[id] == nil {
            indices[id] = ids.count
            ids.append(id)
        }
        self.wallpaperIDs = ids
        indicesByID = indices
    }
}

/// A bounded, directional preview working set for the lazy catalog grid.
/// Keeping this calculation independent from SwiftUI makes fast-scroll
/// behavior deterministic and cheap to test.
struct CatalogPreviewViewportPlan: Equatable, Sendable {
    let visibleIDs: [String]
    let lookaheadIDs: [String]
    let protectedIDs: Set<String>
    let centerIndex: Int

    static func make(
        wallpaperIDs: [String],
        visibleIDs: Set<String>,
        previousCenterIndex: Int?
    ) -> CatalogPreviewViewportPlan? {
        make(index: CatalogPreviewViewportIndex(wallpaperIDs: wallpaperIDs),
             visibleIDs: visibleIDs, previousCenterIndex: previousCenterIndex)
    }

    static func make(
        index: CatalogPreviewViewportIndex,
        visibleIDs: Set<String>,
        previousCenterIndex: Int?
    ) -> CatalogPreviewViewportPlan? {
        let wallpaperIDs = index.wallpaperIDs
        guard !wallpaperIDs.isEmpty, !visibleIDs.isEmpty else { return nil }

        let visibleIndices = visibleIDs.compactMap { index.indicesByID[$0] }.sorted()
        guard let firstVisible = visibleIndices.first,
              let lastVisible = visibleIndices.last else { return nil }

        let orderedVisibleIDs = visibleIndices.map { wallpaperIDs[$0] }
        let centerIndex = (firstVisible + lastVisible) / 2
        let isMovingForward = previousCenterIndex.map { centerIndex >= $0 } ?? true

        // At wide window sizes a single row can contain many cards. Use the
        // current visible count to cover roughly one full row ahead, while
        // bounding the amount of background network work.
        let directionalCount = min(18, max(8, visibleIndices.count))
        let reverseCount = min(4, max(2, visibleIndices.count / 3))

        let directionalRange: Range<Int>
        let reverseRange: Range<Int>
        if isMovingForward {
            directionalRange = boundedRange(
                from: lastVisible + 1,
                to: lastVisible + 1 + directionalCount,
                count: wallpaperIDs.count
            )
            reverseRange = boundedRange(
                from: firstVisible - reverseCount,
                to: firstVisible,
                count: wallpaperIDs.count
            )
        } else {
            directionalRange = boundedRange(
                from: firstVisible - directionalCount,
                to: firstVisible,
                count: wallpaperIDs.count
            )
            reverseRange = boundedRange(
                from: lastVisible + 1,
                to: lastVisible + 1 + reverseCount,
                count: wallpaperIDs.count
            )
        }

        var seen = Set(orderedVisibleIDs)
        let orderedLookaheadIndices = isMovingForward
            ? Array(directionalRange) + Array(reverseRange.reversed())
            : Array(directionalRange.reversed()) + Array(reverseRange)
        let lookaheadIDs = orderedLookaheadIndices.compactMap { index -> String? in
            let id = wallpaperIDs[index]
            return seen.insert(id).inserted ? id : nil
        }

        return CatalogPreviewViewportPlan(
            visibleIDs: orderedVisibleIDs,
            lookaheadIDs: lookaheadIDs,
            protectedIDs: Set(orderedVisibleIDs + lookaheadIDs),
            centerIndex: centerIndex
        )
    }

    private static func boundedRange(from lowerBound: Int, to upperBound: Int, count: Int) -> Range<Int> {
        let lower = min(count, max(0, lowerBound))
        let upper = min(count, max(lower, upperBound))
        return lower..<upper
    }
}
