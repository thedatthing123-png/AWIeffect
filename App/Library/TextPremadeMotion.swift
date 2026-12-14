import Foundation

/// Authored timing is in fractions of the premade length. Every track becomes ordinary Text Studio keys.
enum TextPremadeMotion {
    typealias Track = (inout TextAnimatorProperties, Double, Double) -> Void
    typealias FX = (Double, Double) -> [EffectInstance]
    typealias Font = (Double, Double) -> TextFontCue
    typealias Order = TextStagger.Order

    static let flat = arrivals + exits + kinetic + typography + accents + loops + signal
    static let dimensional = sculptedEntrances + sculptedMotion + sculptedExits

    static func clip(_ id: String, _ name: String, _ category: String,
                     unit: TextUnit = .charactersExcludingSpaces, span: Double = 0,
                     order: Order = .forward, effects: FX? = nil, font: Font? = nil,
                     material: Text3DOptions? = nil, _ tracks: [Track]) -> TextPreset {
        TextPreset(id: "premade.\(id)", name: name, category: category,
                   effects: effects, fontCue: font, material: material) { start, duration in
            var animator = TextAnimator(name: name)
            animator.selector.basedOn = unit
            if span > 0 {
                animator.stagger = TextStagger(unit: unit, order: order, seed: 23, span: span * duration, curve: .smooth)
            }
            for track in tracks { track(&animator.properties, start, duration * (1 - span)) }
            return [animator]
        }
    }

    static func number(_ property: WritableKeyPath<TextAnimatorProperties, Animated<Double>?>,
                       _ keys: [(Double, Double)], hold: Bool = false, curve: EaseCurve.Kind = .cubicOut) -> Track {
        { properties, start, length in
            let values = keys.map { (start + $0.0 * length, $0.1) }
            properties[keyPath: property] = hold ? TPB.hold(values) : TPB.kf(values, curve)
        }
    }

    static func vector(_ property: WritableKeyPath<TextAnimatorProperties, Animated<Vec2>?>,
                       _ keys: [(Double, Double, Double)], curve: EaseCurve.Kind = .cubicOut) -> Track {
        { properties, start, length in
            properties[keyPath: property] = TPB.kf(keys.map { (start + $0.0 * length, Vec2($0.1, $0.2)) }, curve)
        }
    }

    static func move(_ points: [(Double, Double, Double)]) -> Track { vector(\.position, points) }
    static func size(_ points: [(Double, Double, Double)]) -> Track { vector(\.scale, points) }
    static func opacity(_ keys: [(Double, Double)], hold: Bool = false) -> Track { number(\.opacity, keys, hold: hold) }
    static func turn(_ keys: [(Double, Double)]) -> Track { number(\.rotation, keys) }
    static func space(_ keys: [(Double, Double)]) -> Track { number(\.tracking, keys) }
    static func blur(_ keys: [(Double, Double)]) -> Track { number(\.blur, keys) }
    static func color(_ keys: [(Double, UInt32)], hold: Bool = false) -> Track {
        { p, s, d in
            let values = keys.map { (s + $0.0 * d, RGBA(hex: $0.1)) }
            p.fill = hold ? TPB.hold(values) : TPB.kf(values)
        }
    }

    static func fx(_ id: String, _ parameters: [String: ParamValue]) -> [EffectInstance] {
        guard var effect = EffectRegistry.definition(id)?.makeInstance() else { return [] }
        for (key, value) in parameters where effect.params[key] != nil { effect.params[key] = value }
        return [effect]
    }

    static func pulse(_ s: Double, _ d: Double, _ keys: [(Double, Double)], cut: Bool = false) -> ParamValue {
        let values = keys.map { (s + $0.0 * d, $0.1) }
        return .number(cut ? TPB.hold(values) : TPB.kf(values, .sineInOut))
    }

    static func sweep(_ width: Double, _ angle: Double, _ light: UInt32, peak: Double = 115) -> FX {
        { s, d in fx("awi.shapedLightSweep", [
            "center": .point(TPB.kf([(s, Vec2(-0.35, 0.5)), (s + d * 0.24, Vec2(0.17, 0.5)),
                                     (s + d, Vec2(1.35, 0.5))], .sineInOut)),
            "width": .number(Animated(width)), "angle": .number(Animated(angle)),
            "tint": .color(Animated(RGBA(hex: light))),
            "intensity": pulse(s, d, [(0, 0), (0.22, peak), (0.64, peak * 0.8), (1, 0)])
        ]) }
    }

    static func cuts(_ fonts: [String], _ slots: [(Double, Double)]) -> Font {
        { s, d in TextFontCue(fonts: fonts, slot: TPB.hold(slots.map { (s + $0.0 * d, $0.1) })) }
    }

    static func material(_ face: UInt32, _ side: UInt32, depth: Double, bevel: Double,
                         metal: Double, roughness: Double, profile: Text3DBevelProfile = .round,
                         coat: Double = 0, emission: Double = 0) -> Text3DOptions {
        let front = Text3DMaterial(color: RGBA(hex: face), metalness: metal, roughness: roughness,
                                   emission: emission, clearcoat: coat)
        var sculpture = Text3DOptions(material: front, extrusion: depth, bevelSize: bevel,
                                      bevelSegments: profile == .round ? 4 : 1, bevelProfile: profile)
        sculpture.side = Text3DMaterial(color: RGBA(hex: side), metalness: metal * 0.76,
                                        roughness: min(1, roughness + 0.20), clearcoat: coat * 0.42)
        sculpture.bevel.roughness = Animated(max(0.05, roughness * 0.7))
        return sculpture
    }
}
