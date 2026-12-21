
/// Live preview only. Use the actual frame interval for lower-rate projects.
enum PlaybackBudget {
    static func adjusted(_ quality: Double, cost: Double, fps: Double, hot: Bool,
                         heavy: inout Int) -> Double {
        let interval = 1 / min(60, max(24, fps))
        let ceiling = hot ? 0.35 : 1.0
        guard cost.isFinite, cost > 0 else { return min(ceiling, quality) }
        heavy = cost > interval * 1.08 ? heavy + 1 : 0
        guard heavy >= 3 || cost > interval * 3 else { return min(quality, ceiling) }
        heavy = 0
        // Raster cost roughly follows area. Bound a single adjustment to avoid a sudden collapse.
        let ratio = max(0.65, min(0.9, (interval * 0.9 / cost).squareRoot()))
        return min(ceiling, max(0.25, quality * ratio))
    }
}
