import Foundation

extension TextEngine {
    /// Scratch space lasts one sample. A shuffled range used to recreate its
    /// entire permutation for each glyph, including in the letter-effects pass.
    static func selectionWeights(_ animator: TextAnimator, layout: TextLayout,
                                 time: Double, beats: [Double]) -> [Double] {
        var weights = [Double](repeating: 0, count: layout.glyphs.count)
        guard !weights.isEmpty else { return weights }
        for (k, selector) in animator.allSelectors.enumerated() {
            let count: Int
            let index: KeyPath<LaidGlyph, Int>
            switch selector.basedOn {
            case .characters: count = layout.charCount; index = \.charIndex
            case .charactersExcludingSpaces: count = layout.charExSpaceCount; index = \.charExSpaceIndex
            case .words: count = layout.wordCount; index = \.wordIndex
            case .lines: count = layout.lineCount; index = \.lineIndex
            }
            let ids = selector.targetIDs.map { Set($0) }
            let mode = selector.mode ?? .add
            let amount = selector.amount.value(at: time) / 100
            let random = ids == nil && selector.kind == .range && selector.randomize && count > 0
            let ranks = random ? SelectorMath.randomOrder(count: count, seed: selector.seedValue(at: time)) : []
            let beat = selector.kind == .beat && ids == nil
                ? SelectorMath.amount(selector, index: 0, count: count, time: time, beats: beats) : nil
            for (i, glyph) in layout.glyphs.enumerated() {
                let x: Double
                if let ids {
                    x = ids.contains(glyph.charID) ? amount : 0
                } else if let beat {
                    x = beat
                } else {
                    let unit = glyph[keyPath: index]
                    if !ranks.isEmpty {
                        let rank = ranks[min(max(0, unit), count - 1)]
                        x = SelectorMath.rangeCoverage(selector, unit: rank, count: count, time: time) * amount
                    } else {
                        x = SelectorMath.amount(selector, index: unit, count: count, time: time, beats: beats)
                    }
                }
                weights[i] = k == 0 ? x : mode.combine(weights[i], x)
            }
        }
        for i in weights.indices where !weights[i].isFinite { weights[i] = 0 }
        return weights
    }
}
