
enum AssistantCutReview {
    /// Frame-aligned pairs on either side, plus enough travel to judge spacing.
    static func times(at time: Double, duration: Double, fps: Double) -> [Double] {
        guard time.isFinite, duration.isFinite, fps.isFinite, fps > 0, duration > 0,
              time >= 0, time <= duration, (duration * fps).isFinite else { return [] }
        let last = max(0, duration - 1 / fps)
        let center = (time * fps).rounded()
        let offsets: [Double] = [-8, -3, -2, -1, 0, 1, 2, 8]
        return Set(offsets.map { min(last, max(0, (center + $0) / fps)) }).sorted()
    }
}
