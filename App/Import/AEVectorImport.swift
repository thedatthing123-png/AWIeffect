import Foundation

extension AEPImporter {
    /// Walk paint operators from bottom to top, keeping separate scopes
    /// for sibling groups. Use a work list to avoid recursive import frames.
    private struct VectorWork {
        var node: AEProp
        var spaces: [VectorSpace] = []
        var fill: AEProp?
        var stroke: AEProp?
        var trim: AEProp?
        var visible = true
        var title: String?
    }

    static func vectorContents(_ tree: [AEProp], timebase: Double, start: Double) -> [ShapeContent] {
        guard let root = tree.first(where: { $0.matchName == "ADBE Root Vectors Group" }) else { return [] }
        func value(_ node: AEProp?, _ field: String) -> AEValue? {
            guard case .value(let stream)? = node?.find("ADBE Vector " + field)?.kind else { return nil }
            return readValue(stream, timebase: timebase, layerStart: start)
        }
        func scalar(_ node: AEProp?, _ field: String, _ fallback: Double = 0) -> Animated<Double> {
            guard let v = value(node, field) else { return Animated(fallback) }
            return animated(v, fallback: fallback)
        }
        func point(_ node: AEProp?, _ field: String, _ fallback: Vec2 = .zero) -> Animated<Vec2> {
            guard let v = value(node, field) else { return Animated(fallback) }
            if field == "Scale" || field.hasSuffix(" Size") {
                return vectorTrack(v, fallback: fallback)
            }
            return animated(v, fallback: fallback) { Array($0.prefix(2)) }
        }
        func paint(_ node: AEProp, _ field: String, _ fallback: RGBA) -> Animated<RGBA> {
            guard let v = value(node, field + " Color") else { return Animated(fallback) }
            return animated(v, fallback: fallback)
        }
        func enabled(_ node: AEProp) -> Bool {
            guard let flags = node.sourceChunk?.child("tdsb"), flags.data.count >= 4 else { return true }
            return flags.u32(0) & 1 != 0
        }
        func name(_ node: AEProp) -> String? {
            guard let text = node.sourceChunk?.child("tdsn")?.child("Utf8")?.string,
                  !text.isEmpty, text != "-_0_/-" else { return nil }
            return text
        }
        var items: [ShapeContent] = []
        var pending = [VectorWork(node: root)]
        while let job = pending.popLast() {
            let p = job.node
            if p.matchName == "ADBE Root Vectors Group" || p.matchName == "ADBE Vector Group" {
                var context = job
                context.visible = context.visible && enabled(p)
                if p.matchName == "ADBE Vector Group" {
                    let tr = p.find("ADBE Vector Transform Group")
                    var space = VectorSpace()
                    space.anchor = point(tr, "Anchor")
                    space.position = point(tr, "Position")
                    space.scale = point(tr, "Scale", Vec2(100, 100))
                    space.rotation = scalar(tr, "Rotation")
                    space.skew = scalar(tr, "Skew")
                    space.axis = scalar(tr, "Skew Axis")
                    space.opacity = scalar(tr, "Group Opacity", 100)
                    context.spaces.insert(space, at: 0)
                    context.title = name(p)
                }
                let children = p.find("ADBE Vectors Group")?.children ?? p.children
                for child in children.reversed() {
                    switch child.matchName {
                    case "ADBE Vector Graphic - Fill": if enabled(child) { context.fill = child }
                    case "ADBE Vector Graphic - Stroke": if enabled(child) { context.stroke = child }
                    case "ADBE Vector Filter - Trim": if enabled(child) { context.trim = child }
                    case "ADBE Vector Group", "ADBE Vector Shape - Rect", "ADBE Vector Shape - Ellipse",
                         "ADBE Vector Shape - Star", "ADBE Vector Shape - Group":
                        var childJob = context
                        childJob.node = child
                        pending.append(childJob)
                    default: break
                    }
                }
                continue
            }

            var c = ShapeComponent()
            var spaces = job.spaces
            var inner = spaces.first ?? VectorSpace()
            c.position = inner.position
            c.rotation = inner.rotation
            c.scale = inner.scale
            c.opacity = inner.opacity
            // Move the editable group's channels onto the component exactly once.
            inner.position = Animated(.zero)
            inner.rotation = Animated(0)
            inner.scale = Animated(Vec2(100, 100))
            inner.opacity = Animated(100)
            switch p.matchName {
            case "ADBE Vector Shape - Rect":
                c.kind = .rectangle
                c.size = point(p, "Rect Size", Vec2(100, 100))
                c.roundness = scalar(p, "Rect Roundness")
                inner.pathOffset = point(p, "Rect Position")
            case "ADBE Vector Shape - Ellipse":
                c.kind = .ellipse
                c.size = point(p, "Ellipse Size", Vec2(100, 100))
                inner.pathOffset = point(p, "Ellipse Position")
            case "ADBE Vector Shape - Star":
                c.kind = scalar(p, "Star Type", 1).staticValue == 2 ? .polygon : .star
                // "Roundess" is AE's binary match name, including the typo.
                c.radial = RadialProfile(outer: scalar(p, "Star Outer Radius", 100),
                                         inner: scalar(p, "Star Inner Radius", 50),
                                         innerRoundness: scalar(p, "Star Inner Roundess"))
                c.roundness = scalar(p, "Star Outer Roundess")
                c.sides = scalar(p, "Star Points", 5)
                inner.pathRotation = scalar(p, "Star Rotation")
                inner.pathOffset = point(p, "Star Position")
            case "ADBE Vector Shape - Group":
                guard case .other(let chunk)? = p.find("ADBE Vector Shape")?.kind,
                      let path = pathTrack(chunk, timebase: timebase, start: start) else { continue }
                c.kind = .path
                c.path = path
            default: continue
            }
            if spaces.isEmpty { spaces.append(inner) } else { spaces[0] = inner }
            c.vectorSpaces = spaces
            c.fillOn = job.fill != nil
            if let fill = job.fill { c.fill = paint(fill, "Fill", RGBA(1, 0, 0, 1)) }
            if let stroke = job.stroke {
                c.stroke.enabled = true
                c.stroke.color = paint(stroke, "Stroke", .white)
                c.stroke.width = scalar(stroke, "Stroke Width", 2)
                if let trim = job.trim {
                    c.stroke.trimStart = scalar(trim, "Trim Start")
                    c.stroke.trimEnd = scalar(trim, "Trim End", 100)
                    c.stroke.trimOffset = scalar(trim, "Trim Offset")
                }
            }
            items.append(ShapeContent(name: job.title ?? name(p) ?? c.kind.title,
                                      visible: job.visible && enabled(p), component: c))
        }
        return items
    }
}
