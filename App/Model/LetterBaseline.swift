/// Slot order follows the editable text. A noncontiguous selection, composed
/// emoji or backwards drag never reassigns a style to a different character.
struct LetterBaselineSlot: Equatable {
    let id: UInt32
    let glyph: Character
    let lift: Double

    static func selection(in text: TextData, selected: Set<UInt32>) -> [Self] {
        zip(text.resolvedCharIDs, text.string).compactMap { id, glyph in
            guard selected.contains(id), !glyph.isNewline else { return nil }
            let lift = text.charStyles?[id]?.baselineShift ?? 0
            return Self(id: id, glyph: glyph, lift: lift.isFinite ? lift : 0)
        }
    }

    /// Resolve the live IDs once per pointer sample, rather than migrating
    /// the whole string and its animators once for every crossed letter.
    static func apply(_ changes: [UInt32: Double], to text: inout TextData) {
        guard !changes.isEmpty else { return }
        let valid = Set(text.resolvedCharIDs)
        var styles = text.charStyles ?? [:]
        var changed = false
        for (id, lift) in changes where valid.contains(id) && lift.isFinite {
            var style = styles[id] ?? TextCharStyle()
            let value: Double? = abs(lift) < 0.01 ? nil : lift
            guard value != style.baselineShift else { continue }
            style.baselineShift = value
            styles[id] = style.isEmpty ? nil : style
            changed = true
        }
        guard changed else { return }
        text.migrateToCharIDs()
        text.charStyles = styles.isEmpty ? nil : styles
    }
}

/// Samples a continuous stroke at letter centers, including the centers
/// skipped between touch events. A vertical pass edits just the nearest letter.
struct LetterBaselineStroke {
    private(set) var lifts: [Double]
    let ids: [UInt32]
    private(set) var previous: (position: Double, lift: Double)?
    // Follow vertical adjustments inside one letter's hit area. Once the
    // pointer leaves it, use the exact center crossing for a smooth curve.
    private var centerContact: Double?

    init(_ letters: [LetterBaselineSlot]) {
        ids = letters.map(\.id)
        lifts = letters.map(\.lift)
    }

    /// The first center is 0 and the last is 1. No frame-rate smoothing or
    /// resampling of untouched letters. Reverse strokes overwrite only their route.
    mutating func sample(x: Double, lift: Double) -> [UInt32: Double] {
        guard !ids.isEmpty, x.isFinite, lift.isFinite else { return [:] }
        let position = min(1, max(0, x)) * Double(ids.count - 1)
        let nearest = Int(position.rounded())
        let value = abs(lift) < 0.01 ? 0 : lift
        var changes: [UInt32: Double] = [:]
        let old = previous
        previous = (position, value)
        let oldIndex = Int((old?.position ?? position).rounded())
        let previousContact = centerContact
        if oldIndex != nearest { centerContact = nil }
        for i in min(oldIndex, nearest)...max(oldIndex, nearest) {
            var y = value
            if let old, abs(position - old.position) > 1e-8 {
                let t = (Double(i) - old.position) / (position - old.position)
                if (0...1).contains(t) {
                    y = old.lift + (value - old.lift) * t
                    if i == nearest { centerContact = y }
                } else if i == oldIndex, i != nearest {
                    y = previousContact ?? lifts[i]
                }
            } else {
                centerContact = value
            }
            if i == nearest { y = value }
            if abs(y) < 0.01 { y = 0 }
            if y.isFinite, lifts[i] != y {
                lifts[i] = y
                changes[ids[i]] = y
            }
        }
        return changes
    }
}
