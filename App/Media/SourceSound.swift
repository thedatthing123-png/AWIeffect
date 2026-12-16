import Foundation

extension ImportedEffectRenderers {
    // Descriptor slots and defaults from the AEP parade. Sound stages are
    // consumed by AudioPreview.buildComposition for playback and export.
    static let sourceTone = EffectDefinition(
        id: afterEffectsTypeID("ADBE Aud BT"), name: "Bass & Treble", category: .color, aeMatchNames: [],
        summary: "Adjust low and high frequencies on this clip's audio.",
        params: [.number("bass", "Bass", 0, -100, 100, step: 0.05, unit: "%", ae: 1),
                 .number("treble", "Treble", 0, -100, 100, step: 0.05, unit: "%", ae: 2)],
        stage: .pixels { $0.input })
    static let sourceRoom = EffectDefinition(
        id: afterEffectsTypeID("ADBE Aud Reverb"), name: "Reverb", category: .color, aeMatchNames: [],
        summary: "Add stereo reflections. Adjust their arrival, spread, tail, brightness and mix.",
        params: [.number("time", "Reverb Time", 100, 0, 300, step: 0.1, unit: "ms", ae: 1),
                 .number("diffusion", "Diffusion", 75, 0, 100, step: 0.1, unit: "%", ae: 2),
                 .number("decay", "Decay", 25, 0, 100, step: 0.1, unit: "%", ae: 3),
                 .number("brightness", "Brightness", 10, 0, 100, step: 0.1, unit: "%", ae: 4),
                 .number("dry", "Dry Out", 90, 0, 100, step: 0.1, unit: "%", ae: 5),
                 .number("wet", "Wet Out", 10, 0, 100, step: 0.1, unit: "%", ae: 6)],
        stage: .pixels { $0.input })
}

struct SourceSoundPlan: Codable, Equatable {
    let effects: [EffectInstance]
    let clipStart: Double
    let sourceStart: Double
    let speed: Double

    static func handles(_ id: String) -> Bool {
        id == ImportedEffectRenderers.sourceTone.id || id == ImportedEffectRenderers.sourceRoom.id
    }

    static func active(_ layer: Layer) -> [EffectInstance] {
        layer.effects.filter {
            $0.isEnabled && handles($0.typeID) && $0.imported?.support != .unavailable &&
            !$0.params.isEmpty && !EffectStackR4.isMuted($0)
        }
    }
}

/// State is per decode, never shared across projects or cache entries. The
/// decoder supplies interleaved stereo at 48 kHz. Process directly in that
/// buffer so a stack of effects never creates one file per effect.
final class SourceSoundProcessor {
    private let plan: SourceSoundPlan
    private let units: [Unit]
    private var cursor = 0
    init(_ plan: SourceSoundPlan) {
        self.plan = plan
        units = plan.effects.map(Unit.init)
    }

    func process(_ samples: UnsafeMutablePointer<Float>, frames: Int) {
        let end = cursor + frames
        defer { cursor = end }
        // No reverb from material trimmed off the front.
        let start = min(Double(end), max(0, plan.sourceStart * 48000))
        var i = max(cursor, Int(start.rounded(.up)))
        while i < end {
            let n = min(end - i, 64)
            let time = plan.clipStart + (Double(i) / 48000 - plan.sourceStart) / plan.speed
            for unit in units {
                unit.process(samples + (i-cursor)*2, n, time, step: 1 / (48000 * plan.speed))
            }
            i += n
        }
    }

    private final class Unit {
        let e: EffectInstance
        let tone: Bool
        var low = SIMD2<Float>.zero
        var body = SIMD2<Float>.zero
        var space: Room?
        let constant: SIMD8<Float>?

        init(_ effect: EffectInstance) {
            e = effect
            tone = effect.typeID == ImportedEffectRenderers.sourceTone.id
            constant = effect.keyframeTimes.isEmpty ? Self.controls(effect, tone, 0) : nil
            if !tone { space = Room() }
        }

        static func controls(_ e: EffectInstance, _ tone: Bool, _ t: Double) -> SIMD8<Float> {
            func value(_ k: String) -> Float { Float(min(100, max(0, e.number(k, t)))) * 0.01 }
            let mix = Float(EffectStackR4.mix(e, t)) * 0.01
            if tone {
                func gain(_ k: String) -> Float {
                    let amount = Float(min(100, max(-100, e.number(k, t)))) / 100
                    return amount > 0 ? amount * (1 + 2 * amount) : amount
                }
                return SIMD8(gain("bass") * mix, gain("treble") * mix, 0, 0, 0, 0, 0, 0)
            }
            let ms = Float(min(300, max(0, e.number("time", t))))
            return SIMD8(max(2, ms*48), value("diffusion"), 0.95 * value("decay"),
                         0.12 + 0.88 * value("brightness"), 1 - mix + mix * value("dry"), mix * value("wet"), 0, 0)
        }

        func process(_ p: UnsafeMutablePointer<Float>, _ frames: Int, _ time: Double, step: Double) {
            var control = constant ?? Self.controls(e, tone, time)
            let next = constant ?? Self.controls(e, tone, time + step * Double(frames))
            let delta = (next - control) / Float(frames)
            for i in 0..<frames {
                let a = 2*i
                let input = SIMD2(p[a], p[a+1])
                let output: SIMD2<Float>
                if let space {
                    output = space.sample(input, control)
                } else {
                    // Complementary low and high components, unity at zero.
                    low += (input - low) * 0.02329
                    body += (input - body) * 0.48030
                    output = input + low * control[0] + (input - body) * control[1]
                }
                p[a] = min(8, max(-8, output.x))
                p[a+1] = min(8, max(-8, output.y))
                control += delta
            }
        }
    }

    // Four fractional delay lines. At full diffusion the normalized Hadamard
    // feedback matrix redistributes energy without increasing its norm.
    private final class Room {
        var lines = [SIMD4<Float>](repeating: .zero, count: 16384)
        var index = 0
        var filtered = SIMD4<Float>.zero
        func sample(_ input: SIMD2<Float>, _ controls: SIMD8<Float>) -> SIMD2<Float> {
            let spread = controls[1]
            let offsets = SIMD4<Float>(-0.117, -0.043, 0.052, 0.108) * spread
            let times = (offsets + SIMD4<Float>(repeating: 1)) * controls[0]
            var taps = SIMD4<Float>.zero
            for lane in 0..<4 {
                let delay = min(16381, max(1, times[lane]))
                let n = Int(delay)
                let v = lines[(index-n) & 16383][lane]
                let w = lines[(index-n-1) & 16383][lane]
                taps[lane] = v + (w-v) * (delay-Float(n))
            }
            filtered += (taps-filtered) * controls[3]
            let a = filtered.x + filtered.y, b = filtered.x - filtered.y
            let c = filtered.z + filtered.w, d = filtered.z - filtered.w
            let scatter = SIMD4(a+c, b+d, a-c, b-d) * 0.5
            let echo = filtered + (scatter-filtered) * spread
            lines[index] = SIMD4(input.x, input.y, input.x, input.y) + echo * controls[2]
            index = (index+1) & 16383
            let wet = SIMD2(filtered.x + filtered.z, filtered.y + filtered.w) * 0.5
            return input * controls[4] + wet * controls[5]
        }
    }
}
