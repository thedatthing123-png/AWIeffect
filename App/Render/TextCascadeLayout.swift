import Foundation

extension TextCascade {
    /// Build ranks once per sample. Ligature fragments at one character index
    /// share a pose. Unselected text doesn't consume part of the delay.
    func rankedUnits(_ animator: TextAnimator, layout: TextLayout) -> (glyphs: [Int], last: Int) {
        let targets = animator.selectors?.isEmpty != false ? animator.selector.targetIDs.map { Set($0) } : nil
        let indices = layout.glyphs.map { g -> Int in
            if let targets, !targets.contains(g.charID) { return -1 }
            if g.isSpace && unit != .characters { return -1 }
            switch unit {
            case .characters: return g.charIndex
            case .charactersExcludingSpaces: return g.charExSpaceIndex
            case .words: return g.wordIndex
            case .lines: return g.lineIndex
            }
        }
        var seen = Set<Int>()
        var units = indices.filter { $0 >= 0 && seen.insert($0).inserted }
        // Core Text enumerates runs in visual order. Logical order remains the legacy default.
        if timing?.visualOrder != true { units.sort() }
        let ranks = TextStagger(order: order, seed: seed).ranks(for: units)
        return (indices.map { ranks[$0] ?? -1 }, ranks.values.max() ?? 0)
    }

    func poses(_ animator: TextAnimator, layout: TextLayout, time: Double) -> [Pose] {
        let (indices, last) = rankedUnits(animator, layout: layout)
        let p = progress.value(at: time)
        let samples = (0...last).map { pose(progress: p, rank: $0, last: last) }
        return indices.map { index in index >= 0 ? samples[index] : .rest }
    }
}
