import Foundation

extension TextEngine {
    struct RepeatInstance {
        let source: Int
        let copy: Int
        var state: Renderer.GlyphState
    }

    /// Only the additional draws. Each draw reuses its source glyph, letter
    /// effects and raster key. Far copies go first so the source stays legible.
    static func repeats(_ text: TextData, layout: TextLayout, states: [Renderer.GlyphState],
                        time: Double, beats: [Double] = []) -> [RepeatInstance] {
        guard let r = text.letterRepeat, r.enabled, time.isFinite,
              layout.glyphs.count == states.count else { return [] }
        let rawCount = r.count.value(at: time)
        guard rawCount.isFinite, rawCount > 0 else { return [] }
        let requested = min(48, rawCount)
        let ids = Set(r.targets)
        let indices = layout.glyphs.indices.filter { i in
            let g = layout.glyphs[i]
            return !g.isSpace && (ids.isEmpty || ids.contains(g.charID))
        }
        guard !indices.isEmpty else { return [] }
        // Bound additional draws, always in whole selections. A long paste
        // must not allocate thousands of duplicate glyphs or partial words.
        let count = min(Int(ceil(requested)), 1024 / indices.count)
        guard count > 0 else { return [] }
        var list: [RepeatInstance] = []
        let delay = min(2000, max(-2000, r.delay.value(at: time))) * 0.001
        let lag = min(2000, max(-2000, r.sourceLag?.value(at: time) ?? 0)) * 0.001
        for n in stride(from: count, through: 1, by: -1) {
            let step = Double(n)
            let t = time - delay * (step-1)
            let spread = max(0, min(1, r.spread.value(at: t) * 0.01))
            guard spread > 0 else { continue }
            let fractional = min(1, max(0, requested - step + 1))
            let loss = min(1, max(0, r.falloff.value(at: t) / 100))
            let adjust = r.adjustments[n]
            let intensity = min(1, max(0, (adjust?.opacity.value(at: time) ?? 100) / 100))
            let opacity = fractional * pow(1 - loss,step) * intensity * min(1, spread * 10)
            guard opacity > 0.0005 else { continue }
            let d = (step * r.spacing.value(at: t) + r.travel.value(at: t)) * spread
            let theta = r.direction.value(at: t) * .pi / 180
            let x = d * cos(theta) + (adjust?.x.value(at: time) ?? 0)
            let y = d * sin(theta) + (adjust?.y.value(at: time) ?? 0)
            let z = step * r.depth.value(at: t) * spread + (adjust?.z.value(at: time) ?? 0)
            let turn = (r.sharedTurn == true ? 1 : step) * r.rotation.value(at: t) * spread + (adjust?.turn.value(at: time) ?? 0)
            let scale = min(16, pow(min(4, max(0.01, r.scale.value(at: t)/100)), step * spread))
            guard abs(x) <= 100000, abs(y) <= 100000, abs(z) <= 100000, turn.isFinite else { continue }
            let angleStep = (r.sharedTurn == true ? 1.0 : step) * spread
            let base = r.hinge, local = adjust?.hinge
            let tiltX = (base?.tiltX.value(at: t) ?? 0) * angleStep + (local?.tiltX.value(at: time) ?? 0)
            let tiltY = (base?.tiltY.value(at: t) ?? 0) * angleStep + (local?.tiltY.value(at: time) ?? 0)
            // Each pivot is relative to its own glyph. Only the angles build up along the train.
            let pivotX = (base?.pivotX.value(at: t) ?? 0) + (local?.pivotX.value(at: time) ?? 0)
            let pivotY = (base?.pivotY.value(at: t) ?? 0) + (local?.pivotY.value(at: time) ?? 0)
            guard tiltX.isFinite, tiltY.isFinite, pivotX.isFinite, pivotY.isFinite else { continue }
            let poses = lag == 0 ? states : glyphStates(text, layout: layout, time: time - lag*step, beats: beats)
            for i in indices {
                var st = poses[i]
                st.offset = st.offset + Vec2(x,y)
                st.z += z
                st.scale = st.scale * scale
                st.rotation += turn
                st.rotX += tiltX
                st.rotY += tiltY
                st.anchor = st.anchor + Vec2(pivotX, pivotY)
                st.opacity *= opacity
                list.append(RepeatInstance(source: i, copy: n, state: st))
            }
        }
        return list
    }
}
