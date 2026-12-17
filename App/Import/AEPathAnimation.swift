import Foundation

extension AEPImporter {
    /// om-s stores the timing stream separately from the ordered path snapshots.
    /// Pair before deduplicating times so a skipped record cannot shift later shapes.
    static func pathTrack(_ block: RIFXChunk, timebase: Double, start: Double,
                          scale: Vec2? = nil, offset: Vec2 = .zero) -> Animated<BezierPath>? {
        func decode(_ chunk: RIFXChunk) -> BezierPath? {
            guard var path = parseShapePath(chunk, scale: scale) else { return nil }
            for i in path.vertices.indices {
                path.vertices[i].point = path.vertices[i].point - offset
            }
            return path
        }
        let samples = block.child("omks")?.children("shap") ?? []
        guard let stream = block.child("tdbs"), let list = stream.child("list") else {
            guard samples.count <= 1, let path = decode(block) else { return nil }
            return Animated(path)
        }
        guard let header = list.child("lhd3"), let bytes = list.child("ldat") else { return nil }
        let count = Int(header.u32(8)), stride = Int(header.u32(16))
        let stored = Double(stream.child("tdb4")?.u32(12) ?? 0)
        let rate = stored > 0 ? stored : timebase
        guard rate.isFinite, rate > 0, count > 0, count == samples.count,
              stride == 64, count <= bytes.data.count / stride else { return nil }

        var paths: [BezierPath] = []
        var timing = AEValue(staticValue: [0], keys: [], expression: nil, isColor: false)
        var remainingVertices = 1_000_000
        for i in samples.indices {
            let o = i * stride
            let tick = bytes.s32(o)
            if tick == Int32.min { continue }
            let time = start + Double(tick) / rate
            guard time.isFinite, time >= (timing.keys.last?.time ?? -Double.infinity),
                  let path = decode(samples[i]), path.vertices.count <= remainingVertices else { return nil }
            remainingVertices -= path.vertices.count
            let ease = [24, 32, 40, 48].map { bytes.f64(o + $0) }
            guard ease.allSatisfy(\.isFinite) else { return nil }
            timing.keys.append(.init(time: time, value: [Double(paths.count)],
                                     interpolationOut: Int(bytes.u8(o + 5)),
                                     inSpeed: ease[0], inInfluence: ease[1],
                                     outSpeed: ease[2], outInfluence: ease[3],
                                     interpolationIn: Int(bytes.u8(o + 4))))
            paths.append(path)
        }
        guard let first = paths.first else { return nil }
        let progress: Animated<Double> = animated(timing, fallback: 0)
        var track = Animated(first)
        track.keyframes = progress.keyframes.map { k in
            var key = Keyframe(time: k.time, value: paths[Int(k.value)])
            key.interpolation = k.interpolation
            key.easeIn = k.easeIn
            key.easeOut = k.easeOut
            key.reversedSegment = k.reversedSegment
            return key
        }
        return track
    }
}
