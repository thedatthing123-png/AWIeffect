import Foundation
import Metal
import simd

/// Batch 18: edit essentials for AMV / manga edits — an AE-grade Shake Pro, Zoom Punch for beat hits,
/// Twitch-style glitch bursts and a manga negative / mono flash.
extension EffectRegistry {
    static let batch18: [EffectDefinition] = [shakePro18, recoilRig, zoomPunch18, twitch18, negativeFlash18,
                                              warpChroma18, scanTear18, waveGlitch18, blockShuffle18, channelSmear18, puppet18, grade, transformFX18, displacementMap18, setMatte18, particles18, LandmarkMorph.definition]

    /// Quantizes time to "hold" frames (choppy anime shake: the shake jumps every few frames).
    private static func held(_ t: Double, _ hold: Double) -> Double {
        guard hold >= 1 else { return t }
        let step = (hold + 1) / 30
        return (t / step).rounded(.down) * step
    }

    private static func hash18(_ x: Double) -> Double {
        let v = sin(x * 127.1 + 311.7) * 43758.5453
        return (v - floor(v)) * 2 - 1
    }

    static let recoilRig = EffectDefinition(
        id: "awi.recoilRig", name: "Directional Recoil", category: .motion, aeMatchNames: [],
        summary: "Place a single camera hit at a precise time. A weighted push, roll and lens kick ring out to a motionless landing.",
        params: [
            .number("hit", "Peak Time", 0.34, 0, 3600, step: 0.001, unit: "s", scrubTravel: 1),
            .angle("direction", "Push Direction", -28),
            .number("amount", "Travel", 42, 0, 800, unit: "px"),
            .number("rotation", "Roll", 3, -90, 90, unit: "°"),
            .number("zoom", "Lens Kick", 6, -75, 120, unit: "%"),
            .number("attack", "Attack", 0.065, 0.001, 1, step: 0.001, unit: "s"),
            .number("release", "Settle", 0.58, 0.02, 5, step: 0.01, unit: "s"),
            .number("frequency", "Rebound", 5.8, 0, 24, step: 0.1, unit: " Hz"),
            .number("damping", "Damping", 7, 0, 20, step: 0.1)
        ],
        stage: .transform { e, t in
            let age = t - e.number("hit", t)
            let response = MotionResponse.recoil(seconds: age, attack: e.number("attack", t),
                release: e.number("release", t), frequency: e.number("frequency", t), damping: e.number("damping", t))
            let direction = e.number("direction", t) * Double.pi / 180
            let d = e.number("amount", t) * response
            return (cos(direction) * d, sin(direction) * d, e.number("rotation", t) * response,
                    max(0.05, 1 + e.number("zoom", t) / 100 * response))
        })

    static let shakePro18 = EffectDefinition(
        id: "awi18.shakePro", name: "Shake Pro", category: .motion,
        aeMatchNames: [],
        summary: "Smooth wiggle, snap-and-hold Twitch, handheld drift, heavy rumble, impact, and vibration. Hold Frames, fade, and direction are independently adjustable.",
        params: [
            .choice("mode", "Shake Type", ["Smooth (Wiggle)", "Twitch (Jumps)", "Handheld Camera", "Earthquake", "Impact Hits", "Vibrate", "Flow Twitch", "Shoulder Drift"], 0),
            .number("amount", "Position Amount", 40, 0, 600, unit: "px"),
            .number("rotation", "Rotation Amount", 4, 0, 90, unit: "°"),
            .number("zoom", "Zoom Amount", 0, 0, 60, unit: "%"),
            .number("speed", "Speed", 10, 0.5, 40, step: 0.1, unit: "/s"),
            .toggle("continuousSpeed", "Continuous Speed", true),
            .number("hold", "Hold Frames (choppy)", 0, 0, 12, step: 1),
            .choice("direction", "Direction", ["Both", "Horizontal Only", "Vertical Only"], 0),
            .number("fade", "Fade Out", 0, 0, 10, step: 0.1, unit: "/s"),
            .number("seed", "Random Seed", 1, 0, 1000, step: 1),
            .number("fadeIn", "Ease In", 0, 0, 3, step: 0.01, unit: "s"),
        ],
        stage: .transform { e, raw in
            let t = held(raw, e.number("hold", raw))
            let f = e.number("speed", raw), seed = e.number("seed", raw)
            let mode = e.choice("mode")
            let continuous = e.bool("continuousSpeed") && mode != 4
            let phase = continuous ? EffectRate.phase(e, key: "speed", time: t, range: 0.5...40) : t
            let env = exp(-max(0, e.number("fade", raw)) * max(0, raw)) * easeIn26(raw, e.number("fadeIn", raw))
            var (x, y, r, z) = shake26(mode: mode, t: phase, f: continuous ? 1 : f, seed: seed, fineMotion: 0.5 * (1 - e.sceneSmoothing))
            switch e.choice("direction") {
            case 1: y = 0
            case 2: x = 0
            default: break
            }
            let a = e.number("amount", raw) * env
            return (x * a, y * a, r * e.number("rotation", raw) * env, 1 + z * e.number("zoom", raw) / 100 * env)
        })

    static let zoomPunch18 = EffectDefinition(
        id: "awi18.zoomPunch", name: "Zoom Punch", category: .motion,
        aeMatchNames: [],
        summary: "A punchy zoom hit that repeats on a beat, with a fast attack and an eased settle. Great on beat drops.",
        params: [
            .number("amount", "Punch Amount", 18, 0, 150, unit: "%"),
            .number("bpm", "Beats Per Minute", 150, 20, 300, step: 1),
            .number("decay", "Settle Speed", 5, 1, 30, step: 0.1),
            .number("spin", "Spin Kick", 0, 0, 45, unit: "°"),
            .number("offset", "Beat Offset", 0.05, 0, 2, step: 0.01, unit: "s"),
        ],
        stage: .transform { e, t in
            let period = 60 / max(e.number("bpm", t), 1)
            let ph = (t - e.number("offset", t)).truncatingRemainder(dividingBy: period)
            let p = ph < 0 ? ph + period : ph
            let env = exp(-p * e.number("decay", t))
            let beat = ((t - e.number("offset", t)) / period).rounded(.down)
            let dir = beat.truncatingRemainder(dividingBy: 2) == 0 ? 1.0 : -1.0
            return (0, 0, e.number("spin", t) * env * dir, 1 + e.number("amount", t) / 100 * env)
        })

    private static func run18(_ ctx: EffectContext, _ mode: UInt32, _ fill: (inout EffectParams) -> Void) -> MTLTexture {
        let out = ctx.temp()
        var p = EffectParams()
        fill(&p)
        p.i.x = mode
        p.d.x = Float(ctx.time)
        ctx.gpu.run("fx18", ctx.cb, textures: [ctx.input, out, ctx.input], params: p, grid: out)
        return out
    }

    static let twitch18 = EffectDefinition(
        id: "awi18.twitch", name: "Twitch Glitch", category: .stylize,
        aeMatchNames: [],
        summary: "Eased bursts with a shared attack, delayed color separation and motion smear. Choose Hard Cuts for the original stepped rhythm.",
        params: [
            .number("intensity", "Intensity", 80, 0, 100, unit: "%"),
            .number("rate", "Bursts Per Second", 3.25, 0.2, 20, step: 0.05),
            .number("length", "Burst Length", 45, 2, 100, unit: "%"),
            .number("rgb", "RGB Split", 18, 0, 120, unit: "px"),
            .number("slice", "Slice Offset", 40, 0, 300, unit: "px"),
            .number("flash", "Flash", 25, 0, 100, unit: "%"),
            .number("blur", "Jitter Blur", 10, 0, 80, unit: "px"),
            .number("seed", "Random Seed", 3, 0, 1000, step: 1),
            .choice("response", "Pulse", ["Hard Cuts", "Continuous"], 1),
            .number("attack", "Attack Share", 28, 5, 95, unit: "%"),
            .number("lag", "Color & Blur Delay", 10, 0, 90, unit: "%"),
        ],
        margin: { e, t in e.number("slice", t) + e.number("rgb", t) + (e.choice("response") == 1 ? e.number("blur", t) : 0) },
        stage: .pixels { ctx in run18(ctx, 0) { p in
            p.a = SIMD4(Float(ctx.num("intensity") / 100), Float(ctx.num("rate")), Float(ctx.num("length") / 100), Float(ctx.num("seed")))
            if ctx.effect.choice("response") == 1 {
                let phase = EffectRate.phase(ctx.effect, key: "rate", time: ctx.time, range: 0.2...20)
                let width = ctx.num("length") / 100
                let lag = ctx.num("lag") / 100 * width
                func pulse(_ at: Double) -> Float {
                    Float(MotionResponse.pulse(phase: at - floor(at), width: width, attackShare: ctx.num("attack") / 100))
                }
                p.i.y = 1
                p.c = SIMD4(Float(floor(phase)), pulse(phase), pulse(phase - lag), Float(floor(phase - lag)))
            }
            p.b = SIMD4(Float(ctx.num("rgb") * ctx.unit), Float(ctx.num("slice") * ctx.unit), Float(ctx.num("flash") / 100), Float(ctx.num("blur") * ctx.unit))
        } })

    static let negativeFlash18 = EffectDefinition(
        id: "awi18.negativeFlash", name: "Negative Flash", category: .stylize,
        aeMatchNames: [],
        summary: "Manga-edit flicker: frames flash to negative, black & white ink, or alternate both.",
        params: [
            .choice("style", "Flash Style", ["Negative", "Mono Ink", "Alternate"], 0),
            .number("rate", "Flashes Per Second", 8, 0.5, 30, step: 0.1),
            .number("mix", "Strength", 100, 0, 100, unit: "%"),
            .number("threshold", "Ink Threshold", 50, 0, 100, unit: "%"),
        ],
        stage: .pixels { ctx in run18(ctx, 1) { p in
            p.a = SIMD4(Float(ctx.num("rate")), Float(ctx.num("mix") / 100), Float(ctx.effect.choice("style")), Float(ctx.num("threshold") / 100))
        } })

    static let warpChroma18 = EffectDefinition(
        id: "awi18.warpChroma", name: "Warp Chroma", category: .distort,
        aeMatchNames: [],
        summary: "Sapphire-style rainbow warp: edges push outward with the color channels split apart.",
        params: [
            .number("amount", "Warp Amount", 25, 0, 200, unit: "px"),
            .number("spread", "Chroma Spread", 60, 0, 100, unit: "%"),
            .angle("angle", "Warp Angle", 0),
        ],
        margin: { e, t in e.number("amount", t) * 2 },
        stage: .pixels { ctx in run18(ctx, 2) { p in
            p.a = SIMD4(Float(ctx.num("amount") * ctx.unit), Float(ctx.num("spread") / 100), Float(ctx.num("angle") * .pi / 180), 0)
        } })

    static let scanTear18 = EffectDefinition(
        id: "awi18.scanTear", name: "Scanline Tear", category: .stylize,
        aeMatchNames: [],
        summary: "A band of torn, jittering scanlines that rolls through the frame.",
        params: [
            .number("amount", "Tear Amount", 60, 0, 400, unit: "px"),
            .number("band", "Band Height", 30, 1, 100, unit: "%"),
            .number("speed", "Roll Speed", 1, 0, 10, step: 0.05),
            .number("jagged", "Line Size", 4, 1, 40, step: 1, unit: "px"),
            .choice("timing", "Timing", ["Legacy", "Flow", "Hold Rows"], 1),
            .number("evolution", "Row Changes per Cycle", 6, 0, 30, step: 0.1),
            .number("seed", "Random Seed", 1, 0, 100, step: 1),
        ],
        margin: { e, t in e.number("amount", t) },
        stage: .pixels { ctx in run18(ctx, 3) { p in
            p.a = SIMD4(Float(ctx.num("amount") * ctx.unit), Float(ctx.num("band") / 100), Float(ctx.num("speed")), Float(ctx.num("jagged") * ctx.unit))
            p.i.y = UInt32(clamping: ctx.effect.choice("timing"))
            if p.i.y > 0 {
                let phase = EffectRate.phase(ctx.effect, key: "speed", time: ctx.time, range: 0...10)
                let rows = phase * ctx.num("evolution")
                let roll = phase * 0.3 + 0.37
                let progress = p.i.y == 1 ? MotionResponse.ease(rows - floor(rows)) : 0
                p.b = SIMD4(Float(roll - floor(roll)), Float(floor(rows)), Float(progress), Float(ctx.num("seed")))
                p.c = layerRect(ctx)
            }
        } })

    static let waveGlitch18 = EffectDefinition(
        id: "awi18.waveGlitch", name: "Wave Glitch", category: .stylize,
        aeMatchNames: [],
        summary: "Flowing sideways wave distortion. Use Hold Frames for a stepped digital wobble.",
        params: [
            .number("amount", "Wave Amount", 24, 0, 300, unit: "px"),
            .number("waves", "Waves", 4, 0.2, 40, step: 0.1),
            .number("speed", "Speed", 1.5, 0, 10, step: 0.05),
            .toggle("continuousSpeed", "Continuous Speed", true),
            .toggle("holdFrames", "Hold Frames", false),
            .number("steps", "Steps Per Second", 12, 1, 120, step: 1),
        ],
        margin: { e, t in e.number("amount", t) },
        stage: .pixels { ctx in run18(ctx, 4) { p in
            p.a = SIMD4(Float(ctx.num("amount") * ctx.unit), Float(ctx.num("waves")), Float(ctx.num("speed")), Float(ctx.num("steps")))
            p.i.y = ctx.effect.bool("holdFrames") ? 1 : 0
            if ctx.effect.bool("continuousSpeed") {
                let steps = max(ctx.num("steps"), 0.5)
                let time = p.i.y == 1 ? floor(ctx.time * steps) / steps : ctx.time
                p.b.x = Float(EffectRate.phase(ctx.effect, key: "speed", time: time, range: 0...10).truncatingRemainder(dividingBy: 1))
                p.i.z = 1
            }
        } })

    static let blockShuffle18 = EffectDefinition(
        id: "awi18.blockShuffle", name: "Block Shuffle", category: .stylize,
        aeMatchNames: [],
        summary: "Datamosh-style glitch: random blocks of the image swap places every few frames.",
        params: [
            .number("block", "Block Size", 24, 4, 200, unit: "px"),
            .number("chance", "Amount", 25, 0, 100, unit: "%"),
            .number("rate", "Changes Per Second", 12, 1, 30, step: 1),
            continuousGlitchRate,
            .number("seed", "Random Seed", 1, 0, 1000, step: 1),
        ],
        stage: .pixels { ctx in gx(ctx, 8, rate: ctx.num("rate"), seed: ctx.num("seed")) { p in
            p.a = SIMD4(Float(ctx.num("block") * ctx.unit), Float(ctx.num("chance") / 100), 0, 0)
        } })

    static let channelSmear18 = EffectDefinition(
        id: "awi18.channelSmear", name: "Channel Smear", category: .stylize,
        aeMatchNames: [],
        summary: "Red, green and blue streak behind the image at different lengths (speed smear with color split).",
        params: [
            .number("length", "Smear Length", 40, 0, 300, unit: "px"),
            .angle("angle", "Direction", 0),
            .number("spread", "Color Split", 60, 0, 100, unit: "%"),
            .choice("shutter", "Sampling", ["Legacy", "Weighted", "Fine"], 1),
            .number("taper", "Tail Fade", 70, 0, 100, unit: "%"),
        ],
        margin: { e, t in e.number("length", t) },
        stage: .pixels { ctx in run18(ctx, 6) { p in
            p.a = SIMD4(Float(ctx.num("length") * ctx.unit), Float(ctx.num("angle") * .pi / 180), Float(ctx.num("spread") / 100), Float(ctx.num("taper") / 100))
            p.i.y = UInt32(clamping: ctx.effect.choice("shutter"))
        } })

    enum PuppetPinKind: Int, CaseIterable {
        case position, starch, bend, advanced
        var title: String {
            switch self {
            case .position: "Position"
            case .starch: "Starch"
            case .bend: "Bend"
            case .advanced: "Advanced"
            }
        }
        var moves: Bool { self == .position || self == .advanced }
        var turns: Bool { self == .bend || self == .advanced }
    }

    static func puppetKind(_ effect: EffectInstance, _ index: Int, _ time: Double) -> PuppetPinKind {
        if effect.bool("localDeform"), effect.puppetGroups?.contains(where: { $0.root == index && $0.pins.contains(index) }) == true {
            return .starch
        }
        if let kind = effect.params["pinK\(index)"]?.number(at: time),
           let value = PuppetPinKind.allCases.first(where: { Double($0.rawValue) == kind }) { return value }
        return (effect.params["pinS\(index)"]?.number(at: time) ?? 0) > 0.5 ? .starch : .position
    }

    /// Pins stored in the instance: "pinR<i>" rest point and "pinD<i>" (animatable) dragged point, layer px.
    static func puppetFollow(_ effect: EffectInstance, _ index: Int, at time: Double) -> FollowMotion? {
        guard let strengthAndFrequency = effect.params["pinSpring\(index)"]?.point(at: time),
              let dampingAndLimit = effect.params["pinSpringShape\(index)"]?.point(at: time) else { return nil }
        let sway = effect.params["pinSpringSway\(index)"]?.point(at: time)
        return FollowMotion(mix: strengthAndFrequency.x, frequency: strengthAndFrequency.y,
                            damping: dampingAndLimit.x, limit: dampingAndLimit.y, sway: sway?.x, swayFrequency: sway?.y)
    }

    static func puppetPins(_ e: EffectInstance, _ t: Double, useFollow: Bool = true) -> [SIMD4<Float>] {
        var out: [SIMD4<Float>] = []
        var groupOffsets: [Int: Vec2] = [:]
        let groups = e.bool("localDeform") ? (e.puppetGroups ?? []) : []
        if useFollow {
            for group in groups {
                guard let motion = group.motion else { continue }
                let driver: Animated<Vec2>?
                if let source = group.driver, group.pins.contains(source),
                   case .point(let track)? = e.params["pinD\(source)"] {
                    driver = track
                } else {
                    driver = nil
                }
                let shift = group.bypassed == true ? .zero :
                    motion.groupOffset(at: t, from: group.origin ?? 0, driver: driver,
                                       phase: (group.phase ?? 0) * .pi / 180)
                for pin in group.pins where pin != group.driver && pin != group.root {
                    if groupOffsets[pin] == nil { groupOffsets[pin] = shift * group.influence(of: pin) }
                }
            }
        }
        var i = 0
        while let r = e.params["pinR\(i)"], out.count < 32 {
            let rest = r.point(at: t)
            var def = e.params["pinD\(i)"]?.point(at: t) ?? rest
            if groups.contains(where: { $0.root == i && $0.pins.contains(i) }) {
                def = rest
            } else if let shift = groupOffsets[i] {
                def = def + shift
            } else if useFollow, case .point(let track)? = e.params["pinD\(i)"],
                      let follow = puppetFollow(e, i, at: t) {
                def = follow.position(track, at: t)
            }
            out.append(SIMD4(Float(rest.x), Float(rest.y), Float(def.x), Float(def.y)))
            i += 1
        }
        return out
    }

    static func localPuppetData(_ effect: EffectInstance, _ time: Double, _ pins: [SIMD4<Float>]) -> [SIMD4<Float>] {
        let kinds = pins.indices.map { puppetKind(effect, $0, time) }
        let radii = pins.indices.map { Float(min(20_000, max(1, effect.params["pinF\($0)"]?.number(at: time) ?? 80))) }
        let anchors = pins.indices.filter { kinds[$0].moves }
        return pins.indices.flatMap { i -> [SIMD4<Float>] in
            var pin = pins[i]
            let kind = kinds[i]
            if kind == .bend {
                var delta = SIMD2<Float>.zero
                var total: Float = 0
                for j in anchors {
                    let q = pins[j]
                    let distance = hypot(pin.x - q.x, pin.y - q.y) / radii[j]
                    let f = max(0, 1 - distance)
                    let w = f * f * (3 - 2 * f)
                    total += w
                    delta += SIMD2(q.z - q.x, q.w - q.y) * w
                }
                pin.z = pin.x + delta.x / max(1, total)
                pin.w = pin.y + delta.y / max(1, total)
            } else if !kind.moves {
                pin.z = pin.x
                pin.w = pin.y
            }
            let angle = Float((effect.params["pinA\(i)"]?.number(at: time) ?? 0) * .pi / 180)
            let scale = Float(min(4, max(0.25, (effect.params["pinZ\(i)"]?.number(at: time) ?? 100) / 100)))
            let root = effect.puppetGroups?.contains { $0.root == i && $0.pins.contains(i) } ?? false
            return [pin, SIMD4(radii[i], root ? 4 : Float(kind.rawValue), angle, scale)]
        }
    }

    static let puppet18 = EffectDefinition(
        id: "awi18.puppet", name: "Puppet Pins", category: .distort,
        aeMatchNames: [],
        summary: "AE Puppet tool: tap the layer to drop pins, drag a pin to bend the image around it (hair, capes, arms). Turn Animate on to keyframe each pose.",
        params: [
            .number("stiffness", "Stiffness", 1.2, 0.5, 3, step: 0.05),
        ],
        margin: { e, t in
            let pins = puppetPins(e, t)
            if e.bool("localDeform") {
                var reach = 0.0
                for i in pins.indices {
                    let pin = pins[i]
                    let movement = Double(max(abs(pin.z - pin.x), abs(pin.w - pin.y)))
                    let scale = min(4, max(0.25, (e.params["pinZ\(i)"]?.number(at: t) ?? 100) / 100))
                    let radius = min(20_000, max(1, e.params["pinF\(i)"]?.number(at: t) ?? 80))
                    let turnReach = puppetKind(e, i, t).turns ? radius * max(0, scale - 1) : 0
                    reach = max(reach, movement + turnReach)
                }
                return reach
            }
            return Double(pins.map { max(abs($0.z - $0.x), abs($0.w - $0.y)) }.max() ?? 0)
        },
        stage: .pixels { ctx in
            let pins = puppetPins(ctx.effect, ctx.time)
            guard !pins.isEmpty else { return ctx.input }
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.num("stiffness")), Float(ctx.unit), 0, 0)
            p.i.y = UInt32(pins.count)
            if ctx.effect.bool("localDeform") {
                let data = localPuppetData(ctx.effect, ctx.time, pins)
                guard pins.indices.contains(where: { i in
                    let pin = data[i * 2], info = data[i * 2 + 1]
                    return pin.x != pin.z || pin.y != pin.w || (info.y >= 2 && (info.z != 0 || info.w != 1))
                }) else { return ctx.input }
                let out = ctx.temp()
                let center = ctx.layerPixelOrigin.map {
                    $0 + (ctx.layerPixels ?? .zero) * 0.5
                } ?? SIMD2(Double(ctx.width) / 2, Double(ctx.height) / 2)
                p.a.z = Float(center.x); p.a.w = Float(center.y)
                ctx.gpu.run("fxPuppetLocal", ctx.cb, textures: [ctx.input, out], params: p,
                            extra: data, grid: out)
                return out
            }
            let out = ctx.temp()
            // Starch pins (bit k): weigh much more, so the area around them stays rigid like AE's Starch pin.
            var starch: UInt32 = 0
            for k in 0..<min(32, pins.count) where ctx.effect.params["pinS\(k)"]?.number(at: ctx.time) ?? 0 > 0.5 { starch |= 1 << UInt32(k) }
            p.i.z = starch
            ctx.gpu.run("fxPuppet", ctx.cb, textures: [ctx.input, out], params: p, extra: pins, grid: out)
            return out
        })

    static let transformFX18 = EffectDefinition(
        id: "awi18.transform", name: "Transform (Effect)", category: .motion,
        aeMatchNames: [],
        summary: "AE's Transform effect: offset, scale and rotate inside the effect stack, on top of the layer's own keyframes (stack velocity hits and shakes without touching them). Supports the scene’s automatic motion blur setting.",
        params: [
            .number("x", "Position X Offset", 0, -5000, 5000, unit: "px"),
            .number("y", "Position Y Offset", 0, -5000, 5000, unit: "px"),
            .number("scale", "Scale", 100, 0, 1000, unit: "%"),
            .number("rotation", "Rotation", 0, -360, 360, unit: "°"),
        ],
        stage: .transform { e, t in (e.number("x", t), e.number("y", t), e.number("rotation", t), max(0, e.number("scale", t)) / 100) })

    /// Effects that read another layer (chosen in the effect card; stored as text["layer"]).
    static let guideEffectIDs = compLabReferenceIDs.union(spatialBenchReferenceIDs).union(mapBenchReferenceIDs)
        .union(matteBenchReferenceIDs).union(lightBenchReferenceIDs).union(["awi10.volumetricBeam"])
    static let layerRefIDs: Set<String> = Set([LandmarkMorph.id, "awi.cleanPlateKey", "awi.shadowExtract", "awi.projectedLight", "awi.fogBank", "awi18.displacementMap", "awi18.setMatte"] + ReferenceFragmentCatalog.promoted.filter { $0.referenceBinding != nil }.map(\.id)).union(guideEffectIDs)
    /// The beam can fall back to the artwork itself. Keep it discoverable
    /// in the guide picker without requiring another layer for a trial.
    static let requiredLayerRefIDs = layerRefIDs.subtracting(["awi10.volumetricBeam"])
    /// Effects that can use another layer's picture as their sprite (the layer itself, uncropped by position).
    static let spriteRefIDs: Set<String> = ["awi18.particles"]

    static let displacementMap18 = EffectDefinition(
        id: "awi18.displacementMap", name: "Displacement Map", category: .distort,
        aeMatchNames: [],
        summary: "Pushes this layer's pixels using another layer: mid grey stays, dark and bright push in opposite directions (glitch, heat, liquid, shattered looks from your own layers).",
        params: [
            .number("h", "Max Horizontal", 30, -500, 500, unit: "px"),
            .number("v", "Max Vertical", 0, -500, 500, unit: "px"),
            .choice("source", "Map Channels", ["Brightness", "Red (H) / Green (V)"], 0),
            .choice("target", "Displace", ["This Layer", "Layers Below"], 0),
            .choice("edges", "Edges", ["Repeat", "Mirror", "Clear", "Tile"], 0),
        ],
        margin: { e, t in max(abs(e.number("h", t)), abs(e.number("v", t))) },
        stage: .pixels { ctx in
            guard let ref = ctx.reference else { return ctx.input }
            let out = ctx.temp()
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.num("h") * ctx.unit), Float(ctx.num("v") * ctx.unit), Float(ctx.effect.choice("source")), 0)
            p.i.x = 0; p.i.y = UInt32(max(0, min(3, ctx.effect.choice("edges"))))
            ctx.gpu.run("fxLayerRef", ctx.cb, textures: [ctx.input, out, ref], params: p, grid: out)
            return out
        })

    static let setMatte18 = EffectDefinition(
        id: "awi18.setMatte", name: "Set Matte", category: .keying,
        aeMatchNames: [],
        summary: "Uses another layer's alpha or brightness as this layer's transparency (any layer, anywhere in the stack — not just the one above).",
        params: [
            .choice("mode", "Use", ["Alpha", "Brightness"], 0),
            .toggle("invert", "Invert", false),
        ],
        stage: .pixels { ctx in
            guard let ref = ctx.reference else { return ctx.input }
            let out = ctx.temp()
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.effect.choice("mode")), ctx.effect.bool("invert") ? 1 : 0, 0, 0)
            p.i.x = 1
            ctx.gpu.run("fxLayerRef", ctx.cb, textures: [ctx.input, out, ref], params: p, grid: out)
            return out
        })
}
