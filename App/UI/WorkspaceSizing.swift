import Foundation

/// The grip controls one budget including both the ruler and the inspector.
/// The document, transport and render resolution never participate in this state.
struct WorkspaceSizing {
    let available: CGFloat
    let inspecting: Bool
    let focused: Bool
    let text: Bool
    let defaultShare: Double

    var minimum: CGFloat { inspecting ? 200 : 88 }
    var maximum: CGFloat {
        let reserve: CGFloat = text ? 214 : 286
        return max(minimum, min(available - reserve, available * (inspecting ? 0.73 : 0.62)))
    }
    var normal: CGFloat {
        let share = defaultShare.isFinite ? min(0.5, max(0.18, defaultShare)) : 0.3
        return clamp(inspecting ? min(360, max(168, available * 0.38)) + (focused ? 88 : min(132, max(88, available * 0.15))) : available * CGFloat(share))
    }
    func clamp(_ value: CGFloat) -> CGFloat {
        max(minimum, min(maximum, value.isFinite ? value : minimum))
    }
    func height(saved: Double?, translation: CGFloat = 0) -> CGFloat {
        let rest = saved.map { clamp(CGFloat($0) * available) } ?? normal
        return clamp(rest - translation)
    }
    func end(saved: Double?, delta: CGFloat, projected: CGFloat) -> CGFloat {
        let here = height(saved: saved, translation: delta)
        guard projected.isFinite, abs(projected - delta) > 65 else { return here }
        let stops = [minimum, normal, maximum]
        if projected > delta { return stops.last(where: { $0 < here - 8 }) ?? minimum }
        return stops.first(where: { $0 > here + 8 }) ?? maximum
    }
    func lanes(_ total: CGFloat) -> CGFloat {
        if !inspecting { return total }
        return focused ? 88 : min(132, max(88, min(total - 112, total * 0.28)))
    }
}
