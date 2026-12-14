import Foundation

/// Static typography treatments. Each recipe writes ordinary stack layers and named effect parameters.
enum TextPremadeLooks {
    typealias Pass = (String, [String: ParamValue])
    static let all = editorial + manga + print + signal + light + metal + ink + cinema + sticker + lyric

    static func look(_ id: String, _ name: String, _ family: String, _ face: [UInt32],
                     angle: Double = 90, radial: Bool = false, letter: Bool = false,
                     rim: [(UInt32, Double)] = [], cast: (UInt32, Double, Double, Double)? = nil,
                     inner: (UInt32, Double, Double)? = nil, glow: (UInt32, Double, Double)? = nil,
                     _ passes: [Pass]) -> TextLookPreset {
        var fill = TextFillLayer(kind: radial ? .radial : face.count == 1 ? .solid : .linear,
                                 colors: face.map { RGBA(hex: $0) }, angle: angle, space: letter ? .glyph : .text)
        fill.name = "Face"
        let strokes = rim.enumerated().map { i, edge in
            var stroke = TextStrokeLayer(color: RGBA(hex: edge.0), width: edge.1)
            stroke.name = i == 0 ? "Edge" : "Outer Contour"
            return stroke
        }
        var shadows: [TextShadowLayer] = []
        if let (color, distance, softness, direction) = cast {
            var shadow = TextShadowLayer(color: RGBA(hex: color), distance: distance, blur: softness)
            shadow.angle = Animated(direction)
            shadows.append(shadow)
        }
        if let (color, distance, softness) = inner {
            shadows.append(TextShadowLayer(kind: .inner, color: RGBA(hex: color), distance: distance, blur: softness))
        }
        let halo: TextGlowLayer? = glow.map { TextGlowLayer(color: Animated(RGBA(hex: $0.0)), radius: Animated($0.1), intensity: Animated($0.2)) }
        let stack = TextStyleStack(fills: [fill], strokes: strokes, shadows: shadows, glow: halo)
        return TextLookPreset(id: "look.studio.\(id)", name: name, category: family, style: stack, effects: passes)
    }

    static func n(_ value: Double) -> ParamValue { .number(Animated(value)) }
    static func c(_ hex: UInt32) -> ParamValue { .color(Animated(RGBA(hex: hex))) }
    static func p(_ x: Double, _ y: Double) -> ParamValue { .point(Animated(Vec2(x, y))) }

    static func lamp(_ color: UInt32, radius: Double, gain: Double, threshold: Double = 25) -> Pass {
        ("ae.glow", ["basedOn": .choice(0), "threshold": n(threshold), "radius": n(radius), "intensity": n(gain),
                     "colors": .choice(1), "colorA": c(0xFFFDF5), "colorB": c(color), "burn": n(17)])
    }

    static func bloom(_ color: UInt32, radius: Double, strength: Double, threshold: Double) -> Pass {
        ("awi10.filmBloom", ["threshold": n(threshold), "radius": n(radius), "intensity": n(strength),
                            "tintAmount": n(29), "tint": c(color)])
    }

    static func inkPass(_ ink: UInt32, _ mid: UInt32, _ paper: UInt32, pitch: Double,
                        offset: Double, angle: Double = 32, amount: Double = 100) -> Pass {
        ("awi.inkOverprint", ["ink": c(ink), "midtone": c(mid), "paper": c(paper), "pitch": n(pitch),
                              "angle": n(angle), "offsetX": n(offset), "offsetY": n(offset * 0.31), "mix": n(amount)])
    }

    static func shine(_ color: UInt32, _ width: Double, _ angle: Double, _ center: Vec2, _ gain: Double) -> Pass {
        ("awi.shapedLightSweep", ["tint": c(color), "angle": n(angle), "width": n(width), "center": .point(Animated(center)),
                                  "intensity": n(gain), "response": n(80), "core": n(16)])
    }

    static func seam(_ source: Double, _ band: Double, _ height: Double, _ skew: Double, _ mix: Double) -> Pass {
        ("awi.lineHold", ["source": n(source), "position": n(band), "height": n(height), "skew": n(skew), "mix": n(mix)])
    }

    static func split(_ amount: Double, _ angle: Double) -> Pass {
        ("awi.rgbSplit", ["amount": n(amount), "angle": n(angle)])
    }

    static func echo(_ amount: Double, _ size: Double, _ invert: Double, _ angle: Double = 0) -> Pass {
        ("awi.ghost", ["opacity": n(amount), "scale": n(size), "invert": n(invert), "rotation": n(angle), "blend": .choice(1)])
    }

    static func repeatEdge(_ count: Int, _ spacing: Double, _ direction: Double, _ fade: Double, _ turn: Double = 0) -> Pass {
        ("awi11.repeatLine", ["count": n(Double(count)), "spacing": n(spacing), "direction": n(direction),
                             "opacityFall": n(fade), "rotation": n(turn)])
    }

    static func ripple(_ height: Double, _ width: Double, _ direction: Double, _ phase: Double) -> Pass {
        ("ae.waveWarp", ["height": n(height), "width": n(width), "direction": n(direction), "phase": n(phase), "speed": n(0)])
    }

    static func exposure(_ stops: Double, gamma: Double = 1) -> Pass {
        ("ae.exposure", ["exposure": n(stops), "gamma": n(gamma)])
    }

    static func edgeLight(_ color: UInt32, thickness: Double, radius: Double, gain: Double) -> Pass {
        ("awi.outlineGlow", ["color": c(color), "coreWidth": n(thickness), "glow": n(radius), "intensity": n(gain),
                             "speed": n(0), "flicker": n(0)])
    }

    static func tube(_ strength: Double, _ line: Double, _ curve: Double) -> Pass {
        ("awi.crt", ["strength": n(strength), "line": n(max(1, line / 20)), "curve": n(curve)])
    }

    static func photoNegative(_ dark: UInt32, _ light: UInt32, _ size: Double, angle: Double = 0, amount: Double = 100) -> Pass {
        ("awi.panelFlash", ["dark": c(dark), "light": c(light), "width": n(size), "angle": n(angle), "mix": n(amount)])
    }
}
