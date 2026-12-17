/// Per-estimation history, never shared with playback, imported passes, or another clip.
/// The previous normalized map is also the confidence guide for the next frame.
struct RelightDepthSequence {
    private var previous: [Float] = []
    private var previousWidth = 0
    private var far: Float = 0
    private var near: Float = 0

    mutating func normalize(_ values: inout [Float], width: Int) -> Bool {
        guard width > 0, !values.isEmpty, values.count.isMultiple(of: width) else { return false }
        // Prime steps cover every column when coprime to the crop width. Both
        // 17 and 13 lock to stripes on a 221 or 442 pixel crop, so check each.
        let step = width < 17 ? 1 : ([17, 13, 19].first { !width.isMultiple(of: $0) } ?? 1)
        let indices = stride(from: 0, to: values.count, by: step)
        let sorted = indices.compactMap { values[$0].isFinite ? values[$0] : nil }.sorted()
        guard !sorted.isEmpty else { return false }
        let trim = sorted.count / 100
        let low = sorted[trim], high = sorted[sorted.count - 1 - trim]
        let span = max(0.0001, high - low)
        guard span.isFinite else { return false }

        // Relative depth has no common zero or gain across shots. Discard history on
        // abrupt range shifts and on cuts that have similar histograms but new shapes.
        var continuous = width == previousWidth && previous.count == values.count
        if continuous {
            let oldSpan = max(0.0001, near - far)
            let shift = max(abs(low - far), abs(high - near))
            continuous = shift < 0.35 * max(oldSpan, span)
            if continuous {
                var changed = 0
                for i in indices where values[i].isFinite {
                    let sample = min(1, max(0, (values[i] - low) / span))
                    if abs(sample - previous[i]) > 0.16 { changed += 1 }
                }
                continuous = changed * 3 < sorted.count
            }
        }
        far = continuous ? far * 0.86 + low * 0.14 : low
        near = continuous ? near * 0.86 + high * 0.14 : high
        let scale = max(0.0001, near - far)
        for i in values.indices {
            guard values[i].isFinite else { values[i] = 0; continue }
            let current = min(1, max(0, (values[i] - far) / scale))
            // Suppress small stationary fluctuations before deriving normals. Moving
            // contours and disocclusions take the current depth without a trailing edge.
            if continuous {
                let delta = previous[i] - current
                let confidence = max(0, 1 - abs(delta) / 0.05)
                values[i] = current + delta * (0.65 * confidence)
            } else {
                values[i] = current
            }
        }
        previous = values
        previousWidth = width
        return true
    }
}
