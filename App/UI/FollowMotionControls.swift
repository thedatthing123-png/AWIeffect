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
                if groupForces || unit == "°" { responsePreview(settings) }
                if let bake { TSButton(title: "Bake to Keys", icon: "square.stack", action: bake) }
            }
        }
        .padding(10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
    }

    private func responsePreview(_ motion: FollowMotion) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Spring response").font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
            Canvas { context, size in
                let lead = 0.12
                let duration = 0.8
                let amplitude = unit == "°" ? 25.0 : 45.0
                let samples = (0...40).map { sample -> CGPoint in
                    let fraction = Double(sample) / 40
                    let time = fraction * duration
                    let target = time < lead ? 0 : amplitude
                    let lag = motion.offset(at: time, from: 0) { Vec2($0 < lead ? 0 : amplitude, 0) }.x
                    let level = min(1.35, max(-0.1, (target + lag) / amplitude))
                    return CGPoint(x: 8 + CGFloat(fraction) * (size.width - 16), y: size.height * CGFloat(0.89 - level * 0.58))
                }
                let base = size.height * 0.89, top = size.height * 0.31
                let step = 8 + CGFloat(lead / duration) * (size.width - 16)
                var target = Path()
                target.addLines([CGPoint(x: 8, y: base), CGPoint(x: step, y: base), CGPoint(x: step, y: top),
                                 CGPoint(x: size.width - 8, y: top)])
                context.stroke(target, with: .color(Theme.textDim.opacity(0.7)),
                               style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                var response = Path()
                response.addLines(samples)
                context.stroke(response, with: .color(Theme.playhead), lineWidth: 1.5)
            }
            .frame(height: 48)
            .background(Theme.stage.opacity(0.58), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue("Response to a step in the motion driver")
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
