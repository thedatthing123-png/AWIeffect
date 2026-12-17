import Foundation
import simd

// MARK: - Interpolatable values

protocol Interpolatable: Codable, Equatable {
    static func lerp(_ a: Self, _ b: Self, _ t: Double) -> Self
}

extension Double: Interpolatable {
    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
}

struct Vec2: Interpolatable, Hashable {
    var x: Double
    var y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    static let zero = Vec2(0, 0)
    static func lerp(_ a: Vec2, _ b: Vec2, _ t: Double) -> Vec2 {
        Vec2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
    }
    static func + (l: Vec2, r: Vec2) -> Vec2 { Vec2(l.x + r.x, l.y + r.y) }
    static func - (l: Vec2, r: Vec2) -> Vec2 { Vec2(l.x - r.x, l.y - r.y) }
    static func * (l: Vec2, r: Double) -> Vec2 { Vec2(l.x * r, l.y * r) }
}

/// Straight (non-premultiplied) sRGB color, components 0...1.
struct RGBA: Interpolatable, Hashable {
    var r: Double, g: Double, b: Double, a: Double
    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    init(hex: UInt32, alpha: Double = 1) {
        self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255, alpha)
    }
    static func lerp(_ a: RGBA, _ b: RGBA, _ t: Double) -> RGBA {
        RGBA(Double.lerp(a.r, b.r, t), Double.lerp(a.g, b.g, t), Double.lerp(a.b, b.b, t), Double.lerp(a.a, b.a, t))
    }
    static let black = RGBA(0, 0, 0)
    static let white = RGBA(1, 1, 1)
    var simd: SIMD4<Float> { SIMD4(Float(r), Float(g), Float(b), Float(a)) }
}

// MARK: - Keyframes

enum Interpolation: String, Codable, CaseIterable {
    case linear, bezier, hold
}

/// Temporal ease handle in normalized segment space (x = time fraction, y = value fraction).
struct EaseHandle: Codable, Equatable {
    var x: Double
    var y: Double
    /// AE "Easy Ease" ≈ 33.33% influence, zero speed.
    static let easyOut = EaseHandle(x: 1.0 / 3.0, y: 0)
    static let easyIn = EaseHandle(x: 2.0 / 3.0, y: 1)
    static let linearOut = EaseHandle(x: 1.0 / 3.0, y: 1.0 / 3.0)
    static let linearIn = EaseHandle(x: 2.0 / 3.0, y: 2.0 / 3.0)
}

/// Split AE position and scale channels can use different clocks. Only
/// segments that actually need two clocks carry this immutable payload.
final class AxisTiming: Codable, Equatable {
    enum Span: Codable, Equatable {
        case linear, hold, incomingHold
        case cubic(EaseHandle, EaseHandle)
        case window(EaseHandle, EaseHandle, Double, Double, Double, Double, Double)

        func sample(_ t: Double, from a: Double, to b: Double) -> Double {
            if t == 0 { return a }
            if t == 1 { return b }
            switch self {
            case .linear: return Double.lerp(a, b, t)
            case .hold: return a
            case .incomingHold: return b
            case .cubic(let p, let q):
                return Double.lerp(a, b, BezierTiming.progress(x: t, p1: p, p2: q))
            case let .window(p, q, left, right, low, high, extent):
                let u = BezierTiming.progress(x: Double.lerp(left, right, t), p1: p, p2: q)
                // A loop can return to the same coordinate inside an overshoot.
                if abs(high - low) < 1e-8 {
                    return Double.lerp(a, b, t) + extent * (u - Double.lerp(low, high, t))
                }
                return Double.lerp(a, b, (u - low) / (high - low))
            }
        }
    }

    let x: Span, y: Span
    init(_ x: Span, _ y: Span) { self.x = x; self.y = y }
    static func == (lhs: AxisTiming, rhs: AxisTiming) -> Bool {
        lhs === rhs || (lhs.x == rhs.x && lhs.y == rhs.y)
    }
    func sample(_ t: Double, from a: Vec2, to b: Vec2) -> Vec2 {
        Vec2(x.sample(t, from: a.x, to: b.x), y.sample(t, from: a.y, to: b.y))
    }
}

struct Keyframe<Value: Interpolatable>: Codable, Equatable, Identifiable {
    var id = UUID()
    var time: Double
    var value: Value
    /// Interpolation used for the segment leaving this keyframe.
    var interpolation: Interpolation = .linear
    /// Outgoing handle (used when interpolation == .bezier).
    var easeOut: EaseHandle = .easyOut
    /// Incoming handle for the segment arriving at this keyframe.
    var easeIn: EaseHandle = .easyIn
    /// Flow-style math curve for the segment leaving this keyframe (bounce, elastic, back, expo…). When set it
    /// replaces the bezier handles; nil = use the handles.
    var curve: EaseCurve? = nil
    var reversedSegment: Bool? = nil
    /// Spatial (motion path) bezier handles for position keys, relative to the key's value (R2). nil = straight path.
    var spatialIn: Vec2? = nil
    var spatialOut: Vec2? = nil
    /// Imported AE position keys pace spatial motion by distance along the curve.
    var spatialDistancePacing: Bool? = nil
    var axisTiming: AxisTiming? = nil
    var spatialArc: SpatialArc? = nil
    /// Two control offsets in value units for an imported scalar excursion
    /// with coincident endpoints. Relative easing alone loses all travel.
    var returnControls: [Double]? = nil
}

/// Easing curves that a single bezier can't draw (Flow-style): real bounces, elastic wobbles, Penner families.
struct EaseCurve: Codable, Equatable, Hashable {
    struct Window: Codable, Equatable, Hashable { var start: Double; var end: Double }
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case sineIn, sineOut, sineInOut, quadIn, quadOut, quadInOut, cubicIn, cubicOut, cubicInOut
        case quartIn, quartOut, quartInOut, quintIn, quintOut, quintInOut, expoIn, expoOut, expoInOut
        case circIn, circOut, circInOut, backIn, backOut, backInOut, bounceOut, bounceIn, elasticOut, elasticIn
        case overshoot, smoothStop, snap, cycleRepeat, cyclePingPong
        case steps, spring, swing, smoothStart, smoothInOut
        var id: String { rawValue }

        var title: String {
            switch self {
            case .sineIn: return "Sine In"
            case .sineOut: return "Sine Out"
            case .sineInOut: return "Sine In-Out"
            case .quadIn: return "Quad In"
            case .quadOut: return "Quad Out"
            case .quadInOut: return "Quad In-Out"
            case .cubicIn: return "Cubic In"
            case .cubicOut: return "Cubic Out"
            case .cubicInOut: return "Cubic In-Out"
            case .quartIn: return "Quart In"
            case .quartOut: return "Quart Out"
            case .quartInOut: return "Quart In-Out"
            case .quintIn: return "Quint In"
            case .quintOut: return "Quint Out"
            case .quintInOut: return "Quint In-Out"
            case .expoIn: return "Expo In"
            case .expoOut: return "Expo Out"
            case .expoInOut: return "Expo In-Out"
            case .circIn: return "Circ In"
            case .circOut: return "Circ Out"
            case .circInOut: return "Circ In-Out"
            case .backIn: return "Back In"
            case .backOut: return "Back Out"
            case .backInOut: return "Back In-Out"
            case .bounceOut: return "Bounce"
            case .bounceIn: return "Bounce In"
            case .elasticOut: return "Elastic"
            case .elasticIn: return "Elastic In"
            case .overshoot: return "Overshoot"
            case .smoothStop: return "Smooth Stop"
            case .snap: return "Snap"
            case .steps: return "Steps"
            case .spring: return "Spring Settle"
            case .swing: return "Swing"
            case .smoothStart: return "Smooth Start"
            case .smoothInOut: return "Smooth In-Out"
            case .cycleRepeat: return "Repeat"
            case .cyclePingPong: return "Back & Forth"
            }
        }

        static let additionalTiming: [Self] = [.steps, .smoothStart, .smoothStop, .smoothInOut]
        static let additionalMotion: [Self] = [.bounceOut, .bounceIn, .elasticOut, .elasticIn,
                                                .backOut, .backIn, .spring, .swing]

        var hasIntegerCount: Bool {
            [.steps, .cycleRepeat, .cyclePingPong, .bounceIn, .bounceOut].contains(self)
        }

        /// Settings the curve has (labels for a and b); nil = none.
        var paramA: (String, ClosedRange<Double>, Double)? {
            switch self {
            case .steps: return ("Steps", 2...32, 4)
            case .spring: return ("Damping", 0.25...1, 0.55)
            case .swing: return ("Swing", 0...0.24, 0.12)
            case .cycleRepeat, .cyclePingPong: return ("Cycles", 1...1000, 3)
            case .bounceOut, .bounceIn: return ("Bounces", 1...8, 3)
            case .elasticOut, .elasticIn: return ("Wobbles", 1...10, 3)
            case .backIn, .backOut, .backInOut, .overshoot: return ("Overshoot", 0...4, 1.7)
            default: return nil
            }
        }
        var paramB: (String, ClosedRange<Double>, Double)? {
            switch self {
            case .steps: return ("Timing", -0.9...0.9, 0)
            case .spring: return ("Frequency", 1...4, 2)
            case .cycleRepeat, .cyclePingPong: return ("Smoothness", 0...1, 1)
            case .bounceOut, .bounceIn: return ("Bounciness", 0.15...0.8, 0.45)
            case .elasticOut, .elasticIn: return ("Settle", 1...14, 6)
            default: return nil
            }
        }
    }

    var kind: Kind
    var a: Double
    var b: Double
    var window: Window? = nil

    init(_ kind: Kind) {
        self.kind = kind
        a = kind.paramA?.2 ?? 0
        b = kind.paramB?.2 ?? 0
    }

    /// Progress 0…1 (may overshoot) at time fraction x 0…1.
    func progress(_ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        if let window {
            var base = self; base.window = nil
            let a = base.progress(window.start), b = base.progress(window.end)
            guard abs(b - a) > 1e-9 else { return x }
            return (base.progress(window.start + (window.end - window.start) * x) - a) / (b - a)
        }
        func inOut(_ f: (Double) -> Double) -> Double { x < 0.5 ? f(x * 2) / 2 : 1 - f((1 - x) * 2) / 2 }
        func pow_(_ n: Double) -> (Double) -> Double { { pow($0, n) } }
        switch kind {
        case .sineIn: return 1 - cos(x * .pi / 2)
        case .sineOut: return sin(x * .pi / 2)
        case .sineInOut: return -(cos(.pi * x) - 1) / 2
        case .quadIn: return x * x
        case .quadOut: return 1 - (1 - x) * (1 - x)
        case .quadInOut: return inOut(pow_(2))
        case .cubicIn: return x * x * x
        case .cubicOut: return 1 - pow(1 - x, 3)
        case .cubicInOut: return inOut(pow_(3))
        case .quartIn: return pow(x, 4)
        case .quartOut: return 1 - pow(1 - x, 4)
        case .quartInOut: return inOut(pow_(4))
        case .quintIn: return pow(x, 5)
        case .quintOut: return 1 - pow(1 - x, 5)
        case .quintInOut: return inOut(pow_(5))
        case .expoIn: return x <= 0 ? 0 : pow(2, 10 * x - 10)
        case .expoOut: return x >= 1 ? 1 : 1 - pow(2, -10 * x)
        case .expoInOut: return inOut { $0 <= 0 ? 0 : pow(2, 10 * $0 - 10) }
        case .circIn: return 1 - sqrt(max(0, 1 - x * x))
        case .circOut: return sqrt(max(0, 1 - (x - 1) * (x - 1)))
        case .circInOut: return inOut { 1 - sqrt(max(0, 1 - $0 * $0)) }
        case .backIn: return (a + 1) * x * x * x - a * x * x
        case .backOut, .overshoot:
            let u = x - 1
            return 1 + (a + 1) * u * u * u + a * u * u
        case .backInOut:
            let s = a * 1.525
            return inOut { ($0 * $0) * ((s + 1) * $0 - s) }
        case .bounceOut: return Self.bounce(x, count: Int(a.rounded()), r: b)
        case .bounceIn: return 1 - Self.bounce(1 - x, count: Int(a.rounded()), r: b)
        case .elasticOut: return Self.elastic(x, wobbles: a, settle: b)
        case .elasticIn: return 1 - Self.elastic(1 - x, wobbles: a, settle: b)
        case .steps:
            let count = min(32, max(2, (a.isFinite ? a : 4).rounded()))
            let offset = min(0.9, max(-0.9, b.isFinite ? b : 0))
            if x == 0 || x == 1 { return x }
            return min(count - 1, max(0, floor(x * count + offset))) / count
        case .spring:
            if x == 0 || x == 1 { return x }
            let damping = min(1, max(0.25, a.isFinite ? a : 0.55))
            let omega = 2 * Double.pi * min(4, max(1, b.isFinite ? b : 2))
            let envelope = exp(-damping * omega * x)
            let response: Double
            if damping == 1 {
                response = 1 - envelope * (1 + omega * x)
            } else {
                let ratio = sqrt(1 - damping * damping)
                let phase = omega * ratio * x
                response = 1 - envelope * (cos(phase) + damping / ratio * sin(phase))
            }
            let landing = pow(x, 6)
            return response * (1 - landing) + landing
        case .swing:
            let amount = min(0.24, max(0, a.isFinite ? a : 0.12))
            return x + amount * sin(2 * .pi * x)
        case .smoothStart: return pow(x, 6)
        case .smoothInOut: return x * x * x * (10 + x * (-15 + 6 * x))
        case .smoothStop: return 1 - pow(1 - x, 6)
        case .snap: return x < 0.5 ? 16 * pow(x, 5) : 1 - pow(-2 * x + 2, 5) / 2
        case .cycleRepeat, .cyclePingPong:
            // Integer counts keep the last keyed value exact. A back/forth cycle adds two legs,
            // so N cycles = N forward passes and N-1 returns, ending at the second key.
            let count = max(1, min(1000, Int(min(1000, max(1, a.isFinite ? a : 3)).rounded())))
            if x >= 1 { return 1 }
            let legs = kind == .cycleRepeat ? count : 2 * count - 1
            let phase = x * Double(legs), leg = Int(phase), fraction = phase - Double(leg)
            let ramp = kind == .cyclePingPong && leg % 2 == 1 ? 1 - fraction : fraction
            let smooth = min(1, max(0, b.isFinite ? b : 1))
            return ramp * (1 - smooth) + (0.5 - 0.5 * cos(.pi * ramp)) * smooth
        }
    }

    /// A ball dropped onto 1: falls, then `count` bounces, each `r` times as long as the one before (real
    /// gravity: heights scale with duration squared).
    static func bounce(_ x: Double, count: Int, r: Double) -> Double {
        let n = max(1, min(12, count)), r = min(max(r, 0.05), 0.95)
        var total = 1.0
        for k in 1...n { total += 2 * pow(r, Double(k)) }
        let t0 = 1 / total
        if x < t0 { let u = x / t0; return u * u }
        var start = t0
        for k in 1...n {
            let d = 2 * t0 * pow(r, Double(k))
            if x < start + d || k == n {
                let u = min(1, (x - start) / d) * 2 - 1      // -1…1 across the bounce
                let h = pow(r, Double(2 * k))
                return 1 - h * (1 - u * u)
            }
            start += d
        }
        return 1
    }

    /// Spring that overshoots and wobbles into place; always lands exactly on 1.
    static func elastic(_ x: Double, wobbles: Double, settle: Double) -> Double {
        let raw = 1 - exp(-settle * x) * cos(2 * .pi * wobbles * x)
        let land = pow(x, 6)
        return raw * (1 - land) + land
    }
}

/// Solves a CSS/AE-style timing curve: cubic bezier from (0,0) to (1,1) with control points p1, p2.
enum BezierTiming {
    static func progress(x: Double, p1: EaseHandle, p2: EaseHandle) -> Double {
        let x = min(max(x, 0), 1)
        func bx(_ t: Double) -> Double { bezier(t, 0, p1.x, p2.x, 1) }
        func by(_ t: Double) -> Double { bezier(t, 0, p1.y, p2.y, 1) }
        func dbx(_ t: Double) -> Double { derivative(t, 0, p1.x, p2.x, 1) }
        // Newton-Raphson, fall back to bisection.
        var t = x
        for _ in 0..<8 {
            let err = bx(t) - x
            if abs(err) < 1e-7 { return by(t) }
            let d = dbx(t)
            if abs(d) < 1e-6 { break }
            t -= err / d
        }
        var lo = 0.0, hi = 1.0
        t = x
        for _ in 0..<40 {
            let v = bx(t)
            if abs(v - x) < 1e-7 { break }
            if v < x { lo = t } else { hi = t }
            t = (lo + hi) / 2
        }
        return by(t)
    }

    static func bezier(_ t: Double, _ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
        let u = 1 - t
        return u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d
    }

    static func derivative(_ t: Double, _ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * (b - a) + 6 * u * t * (c - b) + 3 * t * t * (d - c)
    }
}

/// Two keyframe times closer than this are the same keyframe.
let keyframeTimeEpsilon = 1e-4

/// A property that is either static or keyframed (AE stopwatch semantics).
struct Animated<Value: Interpolatable>: Codable, Equatable {
    var staticValue: Value
    var keyframes: [Keyframe<Value>] = []
    /// AE-style expression (JavaScript). Evaluated by ExpressionEngine before rendering; nil = none.
    var expression: String? = nil
    var expressionEnabled = true
    /// Transient render scope. CodingKeys deliberately excludes it.
    var sceneSmoothing = 0.0

    init(_ value: Value) { staticValue = value }

    private enum CodingKeys: String, CodingKey { case staticValue, keyframes, expression, expressionEnabled }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        staticValue = try c.decode(Value.self, forKey: .staticValue)
        keyframes = try c.decodeIfPresent([Keyframe<Value>].self, forKey: .keyframes) ?? []
        expression = try c.decodeIfPresent(String.self, forKey: .expression)
        expressionEnabled = try c.decodeIfPresent(Bool.self, forKey: .expressionEnabled) ?? true
    }

    var hasActiveExpression: Bool { expressionEnabled && !(expression ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var isAnimated: Bool { !keyframes.isEmpty }

    func value(at time: Double) -> Value {
        guard let first = keyframes.first else { return staticValue }
        if keyframes.count == 1 || time <= first.time { return first.value }
        let last = keyframes[keyframes.count - 1]
        if time >= last.time { return last.value }
        // Binary search for the segment.
        var lo = 0, hi = keyframes.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if keyframes[mid].time <= time { lo = mid } else { hi = mid }
        }
        let a = keyframes[lo], b = keyframes[hi]
        let span = b.time - a.time
        guard span > 0 else { return b.value }
        let x = (time - a.time) / span
        switch a.interpolation {
        case .hold: return a.reversedSegment == true && time > a.time ? b.value : a.value
        case .linear:
            guard sceneSmoothing > 0, x > 0, a.reversedSegment != true,
                  a.spatialOut == nil, b.spatialIn == nil, a.axisTiming == nil, a.spatialArc == nil else { return Self.blend(a, b, x) }
            let ease = sceneSmoothProgress(index: lo, fraction: x)
            return Self.blend(a, b, Double.lerp(x, ease, sceneSmoothing))
        case .bezier:
            if let c = a.curve { return Self.blend(a, b, (a.reversedSegment == true ? 1 - c.progress(1 - x) : c.progress(x))) }
            if let offsets = a.returnControls, offsets.count == 2, a.value == b.value,
               let base = a.value as? Double, a.easeOut.y == 0, b.easeIn.y == 1 {
                // Recover the path parameter from the actual time handles.
                // The y controls 1/3 and 2/3 make this timing curve return t.
                let h1 = EaseHandle(x: a.easeOut.x, y: 1.0 / 3.0)
                let h2 = EaseHandle(x: b.easeIn.x, y: 2.0 / 3.0)
                let t = BezierTiming.progress(x: x, p1: h1, p2: h2)
                let value = base + BezierTiming.bezier(t, 0, offsets[0], offsets[1], 0)
                if value.isFinite, let typed = value as? Value { return typed }
            }
            return Self.blend(a, b, BezierTiming.progress(x: x, p1: a.easeOut, p2: b.easeIn))
        }
    }

    /// Hermite pace along the existing segment. Use a common harmonic slope on straight
    /// runs and come to rest at channel reversals, corners, holds and custom curves.
    private func sceneSmoothProgress(index: Int, fraction x: Double) -> Double {
        let a = keyframes[index], b = keyframes[index + 1]
        let duration = b.time - a.time
        func matchingSlope(from first: Keyframe<Value>, to last: Keyframe<Value>) -> Double {
            let span = last.time - first.time
            guard span > 0, first.interpolation == .linear, first.reversedSegment != true,
                  first.spatialOut == nil, last.spatialIn == nil else { return 0 }
            let ratio: Double
            if let v0 = a.value as? Double, let v1 = b.value as? Double,
               let u0 = first.value as? Double, let u1 = last.value as? Double, abs(v1 - v0) > 1e-9 {
                ratio = ((u1 - u0) / (v1 - v0)) * (duration / span)
            } else if let v0 = a.value as? Vec2, let v1 = b.value as? Vec2,
                      let u0 = first.value as? Vec2, let u1 = last.value as? Vec2 {
                let v = v1 - v0, u = u1 - u0
                let vv = v.x * v.x + v.y * v.y
                let uu = u.x * u.x + u.y * u.y
                let dot = v.x * u.x + v.y * u.y
                guard vv > 1e-12, uu > 1e-12, dot > 0, dot > 0.9999 * sqrt(vv * uu) else { return 0 }
                ratio = (dot / vv) * (duration / span)
            } else {
                return 0
            }
            return ratio.isFinite && ratio > 0 ? 2 / (1 + 1 / ratio) : 0
        }
        let entry = index > 0 ? matchingSlope(from: keyframes[index - 1], to: a) : 0
        let exit = index + 2 < keyframes.count ? matchingSlope(from: b, to: keyframes[index + 2]) : 0
        let u = 1 - x
        return min(1, max(0, x * x * (3 - 2 * x) + entry * x * u * u - exit * x * x * u))
    }

    /// Value between two keys at progress f: along the spatial bezier when the keys have motion path handles.
    static func blend(_ a: Keyframe<Value>, _ b: Keyframe<Value>, _ f: Double) -> Value {
        if let arc = a.spatialArc, let start = a.value as? Double, let end = b.value as? Double {
            let backwards = a.reversedSegment == true
            let t = arc.parameter(f, reversed: backwards)
            let u = 1 - t
            let first = start + (backwards ? arc.incoming.z : arc.outgoing.z)
            let second = end + (backwards ? arc.outgoing.z : arc.incoming.z)
            let z = start*u*u*u + 3*first*u*u*t + 3*second*u*t*t + end*t*t*t
            if let result = z as? Value { return result }
        }
        if a.spatialOut != nil || b.spatialIn != nil || a.spatialArc != nil, let pa = a.value as? Vec2, let pb = b.value as? Vec2 {
            let c1 = pa + (a.spatialOut ?? .zero), c2 = pb + (b.spatialIn ?? .zero)
            func point(_ t: Double) -> Vec2 {
                let u = 1 - t
                return pa * (u * u * u) + c1 * (3 * u * u * t) + c2 * (3 * u * t * t) + pb * (t * t * t)
            }
            var t = f
            if let arc = a.spatialArc {
                t = arc.parameter(f, reversed: a.reversedSegment == true)
            } else if a.spatialDistancePacing == true, b.spatialDistancePacing == true, f > 0, f < 1 {
                let steps = 48
                var lengths = [0.0]
                lengths.reserveCapacity(steps + 1)
                var previous = pa
                for i in 1...steps {
                    let next = point(Double(i) / Double(steps))
                    let delta = next - previous
                    lengths.append(lengths[i - 1] + hypot(delta.x, delta.y))
                    previous = next
                }
                let target = lengths[steps] * f
                if let upper = lengths.firstIndex(where: { $0 >= target }), upper > 0 {
                    let lower = upper - 1
                    let width = lengths[upper] - lengths[lower]
                    if width > 0 { t = (Double(lower) + (target - lengths[lower]) / width) / Double(steps) }
                }
            }
            if let v = point(t) as? Value { return v }
        }
        if let timing = a.axisTiming, let pa = a.value as? Vec2, let pb = b.value as? Vec2 {
            let point = a.reversedSegment == true
                ? timing.sample(1 - f, from: pb, to: pa)
                : timing.sample(f, from: pa, to: pb)
            if let v = point as? Value { return v }
        }
        return Value.lerp(a.value, b.value, f)
    }

    func keyframeIndex(at time: Double) -> Int? {
        keyframes.firstIndex { abs($0.time - time) < keyframeTimeEpsilon }
    }

    func hasKeyframe(at time: Double) -> Bool { keyframeIndex(at: time) != nil }

    /// Sets the value at `time`: updates/inserts a keyframe when animated, else sets the static value.
    mutating func set(_ value: Value, at time: Double) {
        if isAnimated {
            if let i = keyframeIndex(at: time) {
                keyframes[i].value = value
            } else {
                insertKeyframe(Keyframe(time: time, value: value, interpolation: defaultInterpolation))
            }
        } else {
            staticValue = value
        }
    }

    private var defaultInterpolation: Interpolation { keyframes.last?.interpolation ?? .linear }

    mutating func insertKeyframe(_ kf: Keyframe<Value>) {
        if let i = keyframeIndex(at: kf.time) { keyframes[i] = kf; return }
        let idx = keyframes.firstIndex { $0.time > kf.time } ?? keyframes.count
        // Inserting a point splits the source segment. Its original 3D
        // distance table no longer describes the new pair of endpoints.
        if idx > 0 { keyframes[idx - 1].spatialArc = nil }
        keyframes.insert(kf, at: idx)
    }

    /// Stopwatch-style toggle at `time`: adds a keyframe with the current value, or removes it.
    mutating func toggleKeyframe(at time: Double) {
        if let i = keyframeIndex(at: time) {
            let v = keyframes[i].value
            if i > 0 { keyframes[i - 1].spatialArc = nil }
            keyframes.remove(at: i)
            if keyframes.isEmpty { staticValue = v }
        } else {
            insertKeyframe(Keyframe(time: time, value: value(at: time), interpolation: defaultInterpolation))
        }
    }

    mutating func setInterpolation(_ interp: Interpolation) {
        for i in keyframes.indices { keyframes[i].interpolation = interp }
    }

    var keyframeTimes: [Double] { keyframes.map(\.time) }
}


extension Animated {
    mutating func reverseKeys(around sum: Double) {
        let original = keyframes
        guard !original.isEmpty else { return }
        func mirrored(_ handle: EaseHandle) -> EaseHandle { EaseHandle(x: 1 - handle.x, y: 1 - handle.y) }
        keyframes = original.indices.reversed().map { i in
            var key = original[i]
            let segment = original[(i + original.count - 1) % original.count]
            key.time = sum - key.time
            key.easeOut = mirrored(original[i].easeIn)
            key.easeIn = mirrored(original[i].easeOut)
            key.interpolation = segment.interpolation
            key.curve = segment.curve
            key.axisTiming = segment.axisTiming
            key.spatialArc = i > 0 ? segment.spatialArc : nil
            key.returnControls = i > 0 ? segment.returnControls.map { Array($0.reversed()) } : nil
            key.spatialIn = original[i].spatialOut
            key.spatialOut = original[i].spatialIn
            key.reversedSegment = segment.reversedSegment == true ? nil : true
            return key
        }
    }
}
