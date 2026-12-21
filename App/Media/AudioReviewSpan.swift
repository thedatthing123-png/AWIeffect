
struct AudioReviewSpan {
    let end: Double
    init?(start: Double, end: Double?, duration: Double) {
        let stop = end ?? duration
        guard duration.isFinite, start.isFinite, stop.isFinite, start >= 0,
              start < min(stop, duration), stop <= duration + 0.001, start + 45 > start else { return nil }
        self.end = min(stop, duration)
    }

    func next(after time: Double) -> Double {
        // Share a tiny final sliver with the preceding window.
        let remaining = end - time
        return remaining <= 45 ? end : time + (remaining < 46 ? remaining / 2 : 45)
    }
}
