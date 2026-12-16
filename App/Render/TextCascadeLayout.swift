import Foundation

extension TextCascade {
    /// Build ranks once per sample. Ligature fragments at one character index
    /// share a pose. Unselected text doesn't consume part of the delay.
    func poses(_ animator: TextAnimator, layout: TextLayout, time: Double) -> [Pose] {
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
        let p = progress.value(at: time)
        let units = Set(indices.filter { $0 >= 0 }).sorted()
        let ranks = TextStagger(order: order, seed: seed).ranks(for: units)
        let last = ranks.values.max() ?? 0
        let samples = (0...last).map { pose(progress: p, rank: $0, last: last) }
        return indices.map { index in ranks[index].map { samples[$0] } ?? .rest }
    }
}
