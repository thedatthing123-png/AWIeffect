import SwiftUI

struct FollowMotionControls: View {
    let settings: FollowMotion?
    var unit = "px"
    let update: (FollowMotion?) -> Void
    var bake: (() -> Void)? = nil
    var begin: () -> Void = {}
    var end: () -> Void = {}
    var groupForces = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            TSToggleRow(title: "Spring Follow", isOn: settings != nil) { enabled in
                update(enabled ? FollowMotion(limit: unit == "°" ? 45 : 100) : nil)
            }
            if let settings {
                row("Strength", settings.mix * 100, 0...100, "%") { $0.mix = $1 / 100 }
                row("Frequency", settings.frequency, 0.75...8, "Hz") { $0.frequency = $1 }
                row("Damping", settings.damping * 100, 10...200, "%") { $0.damping = $1 / 100 }
                row("Max Offset", settings.limit, unit == "°" ? 0...180 : 0...1000, unit) { $0.limit = $1 }
                TSToggleRow(title: "Continuous Sway", isOn: settings.hasSway) { on in
                    var next = settings
                    next.sway = on ? (unit == "°" ? 8 : 12) : nil
                    update(next)
                }
                if settings.hasSway {
                    row("Sway Amount", settings.sway ?? 0, unit == "°" ? 0.1...45 : 0.1...200, unit) { $0.sway = $1 }
                    row("Sway Rate", settings.swayFrequency ?? 0.75, 0.1...4, "Hz") { $0.swayFrequency = $1 }
                }
                if groupForces {
                    if settings.hasSway {
                        row("Sway Direction", settings.swayDirection ?? 90, -180...180, "°") { $0.swayDirection = $1 }
                    }
                    row("Wind Drift", settings.bias?.x ?? 0, -200...200, "px") { $0.bias = Vec2($1, $0.bias?.y ?? 0) }
                    row("Gravity Drift", settings.bias?.y ?? 0, -200...200, "px") { $0.bias = Vec2($0.bias?.x ?? 0, $1) }
                }
                if let bake { TSButton(title: "Bake to Keys", icon: "square.stack", action: bake) }
            }
        }
        .padding(10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
    }

    private func row(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ unit: String,
                     _ apply: @escaping (inout FollowMotion, Double) -> Void) -> some View {
        TSNumberRow(title: title, value: value, range: range, step: 0.1, unit: unit, onBegin: begin, onChange: { value in
            var next = settings ?? FollowMotion()
            apply(&next, value)
            update(next)
        }, onEnd: end)
    }
}
