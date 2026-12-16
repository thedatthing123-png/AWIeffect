import Foundation

/// ldta stores the start in comp seconds, but the trim and property times
/// are in layer seconds. Remap values are already in source seconds.
struct AELayerClock {
    let origin: Double
    let stretch: Double
    let first: Double
    let last: Double

    init(_ data: RIFXChunk) {
        let divisor = Double(data.u32(0x6C))
        let ratio = divisor == 0 ? 1 : Double(data.s32(8)) / divisor
        // An absent stretch record and malformed ratios must not create a
        // zero-length clock, infinite speed or an unbounded comp duration.
        let factor = (0.009...100).contains(abs(ratio)) ? ratio : 1
        let zero = data.ratio(12) + (factor < 0 ? factor / 3000 : 0)
        let a = zero + data.ratio(20) * factor
        let b = zero + data.ratio(28) * factor
        origin = zero
        stretch = factor
        first = min(a,b)
        last = max(a,b)
    }

    func apply(to layer: inout Layer, tree: [AEProp], timebase: Double) {
        // Even unresolved footage needs its trim and rate when it is relinked.
        if layer.importedFootage != nil || layer.isPrecompSource {
            layer.speed = 1 / stretch
            layer.sourceStart = (layer.inPoint - origin) / stretch
        }
        if case .value(let stream)? = tree.first(where: { $0.matchName == "ADBE Time Remapping" })?.kind {
            let switches = stream.child("tdsb")
            let inactive = (switches?.u32(0) ?? 0) & 2 != 0
            if !inactive {
                let track = AEPImporter.readValue(stream, timebase: timebase, layerStart: origin)
                if !track.keys.isEmpty || (track.expressionEnabled && !(track.expression ?? "").isEmpty) {
                    layer.timeRemap = AEPImporter.animated(track, fallback: layer.sourceStart)
                }
            }
        }
        // Retime once, after AE speed/influence has been converted in the
        // original time domain. The same traversal handles masks, transform,
        // letter selectors, effect controls and the source animation clock.
        if abs(stretch) != 1 {
            var scale = AnimationTraversal(operation: .scaleTime(origin, abs(stretch)))
            layer.traverseAnimations(&scale)
        }
        if stretch < 0 {
            var reverse = AnimationTraversal(operation: .reverse(origin * 2))
            layer.traverseAnimations(&reverse)
        }
    }
}

private extension Layer {
    var isPrecompSource: Bool {
        if case .precomp = content { return true }
        return false
    }
}
