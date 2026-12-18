import Foundation

/// One editable train of copies. The original text, selection and shaped runs
/// stay intact. Empty targets follow the whole string, including later edits.
struct LetterRepeat: Codable, Equatable {
    var targets: [UInt32] = []
    var enabled = true
    var count = Animated(4.0)
    var spread = Animated(100.0)
    var direction = Animated(0.0)
    var spacing = Animated(72.0)
    var travel = Animated(0.0)
    var delay = Animated(0.0)
    var depth = Animated(0.0)
    var scale = Animated(100.0)
    var rotation = Animated(0.0)
    var falloff = Animated(12.0)
    // Optional so existing titles keep their original baseline-centered pose.
    var sourceLag: Animated<Double>?
    var sharedTurn: Bool?
    var hinge: Hinge?
    struct Hinge: Codable, Equatable {
        var tiltX = Animated(0.0)
        var tiltY = Animated(0.0)
        var pivotX = Animated(0.0)
        var pivotY = Animated(0.0)

        mutating func traverse(_ v: inout AnimationTraversal) {
            v.apply(&tiltX); v.apply(&tiltY)
            v.apply(&pivotX); v.apply(&pivotY)
        }
    }

    var adjustments: [Int: Adjustment] = [:]

    struct Adjustment: Codable, Equatable {
        var x = Animated(0.0)
        var y = Animated(0.0)
        var z = Animated(0.0)
        var hinge: Hinge?
        var turn = Animated(0.0)
        var opacity = Animated(100.0)
    }

    mutating func traverse(_ v: inout AnimationTraversal) {
        if sourceLag != nil { v.apply(&sourceLag!) }
        v.apply(&count); v.apply(&spread); v.apply(&direction); v.apply(&spacing)
        v.apply(&travel); v.apply(&delay); v.apply(&depth); v.apply(&scale)
        hinge?.traverse(&v)
        v.apply(&rotation); v.apply(&falloff)
        for key in adjustments.keys.sorted() {
            guard var value = adjustments[key] else { continue }
            v.apply(&value.x); v.apply(&value.y); v.apply(&value.z)
            value.hinge?.traverse(&v)
            v.apply(&value.turn); v.apply(&value.opacity)
            adjustments[key] = value
        }
    }
}
