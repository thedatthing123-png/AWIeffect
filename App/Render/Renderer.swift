import Foundation
import Metal
import MetalKit
import simd
import UIKit

/// Must match `LayerParams` in Shaders.metal.
struct LayerParams {
    var invRow0: SIMD4<Float>
    var invRow1: SIMD4<Float>
    var invRow2: SIMD4<Float>
    var color: SIMD4<Float>
    var geom: SIMD4<Float>
    var geom2: SIMD4<Float>
    var modes: SIMD4<UInt32>
    var region: SIMD4<UInt32>
}

enum RenderError: Error {
    case noDevice, pipeline(String), texture
}

/// The single compositor used by preview, thumbnails and export, so they always match.
final class Renderer {
    static let shared: Renderer? = try? Renderer()

    let device: MTLDevice
    let queue: MTLCommandQueue
    let fx: EffectGPU
    private let clearPSO: MTLComputePipelineState
    let drawPSO: MTLComputePipelineState
    /// Text Studio glyph pass (fills / gradients / strokes / shadows / glow, color emoji).
    let glyphPSO: MTLComputePipelineState
    private let lightPSO: MTLComputePipelineState
    private let toBGRAPSO: MTLComputePipelineState
    let displayPSO: MTLRenderPipelineState
    let motionTrailPSO: MTLRenderPipelineState
    private let loader: MTKTextureLoader
    let dummy: MTLTexture
    private var imageCache: [String: MTLTexture] = [:]
    private var imageOrder: [String] = []
    private var imageCacheBytes = 0
    private var gifSources: [(path: String, source: GIFPlaybackSource)] = []
    private static let imageCacheBudget = 128 * 1024 * 1024
    private let cacheLock = NSLock()
    private let encodeLock = NSRecursiveLock()
    private var previewBlurSampleCap: Int?
    private var effectiveBlurSampleCap: Int? { previewBlurSampleCap ?? Self.blurSampleCap }
    private static let previewStack = RenderStackExecutor(name: "AWIeffect Preview Renderer")
    private static let inspectorStack = RenderStackExecutor(name: "AWIeffect Inspector Renderer")

    static let compFormat: MTLPixelFormat = .rgba16Float
    /// Nested comps available while encoding (root project's library), the pool and nesting depth in use.
    private var precompLibrary: [Project] = []
    private(set) var currentPool: TexturePool?
    /// Beat / marker times of the project being encoded (text beat selectors).
    var textBeats: [Double] = []
    private var currentDepth = 0
    /// 3D layers casting shadows this frame (only filled when a light casts shadows).
    private var aeBins: [UUID: Int]?
    private var shadowCasters: [(id: UUID, gpu: ShadowCasterGPU, tex: MTLTexture)] = []
    /// 1x1 opaque white: stands in for solid / shape casters and unused caster slots.
    private lazy var whiteTexture: MTLTexture = {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        let t = device.makeTexture(descriptor: d)!
        var px: [UInt8] = [255, 255, 255, 255]
        t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
        return t
    }()
    /// Parts of each group in the comp being encoded (group id -> parts, in stacking order).
    private var groupParts: [UUID: [Layer]] = [:]
    private var groupCameras: [Layer] = []
    private var groupSource: Project?

    /// The importer preserves a flat library even for very deep graphs. Keep
    /// GPU evaluation bounded separately, including on small worker stacks.
    @inline(never) private static func hasNestedRenderStackRoom() -> Bool {
        let thread = pthread_self()
        let top = UInt(bitPattern: pthread_get_stackaddr_np(thread))
        let bytes = UInt(pthread_get_stacksize_np(thread))
        var marker: UInt8 = 0
        return withUnsafePointer(to: &marker) { pointer in
            let here = UInt(bitPattern: pointer)
            guard top >= here, top - here <= bytes else { return false }
            return bytes - (top - here) > 256 * 1024
        }
    }

    /// Renders a nested comp at `time` (layer time -> comp time via the layer's timing), transparent background.
    private func renderPrecomp(_ id: UUID, layer: Layer, time: Double, density: Double, cb: MTLCommandBuffer,
                               mediaURL: (String) -> URL) -> MTLTexture? {
        guard let pool = currentPool, !pool.allocationFailed,
              var comp = precompLibrary.first(where: { $0.id == id }) else { return nil }
        let library = precompLibrary, depth = currentDepth
        if Self.allowPrecompProxy, let proxy = comp.preRenderProxy,
           proxy.signature == PrecompRenderCache.signature(comp, library: library),
           let frame = VideoSources.shared.texture(url: mediaURL(proxy.file), time: layer.sourceTime(at: time), device: device, channel: layer.id.hashValue) {
            let output = pool.acquire(width: frame.width, height: frame.height)
            fx.run("fxProxyPremultiply", cb, textures: [frame, output], grid: output)
            return output
        }
        let scale = min(2, max(0.05, density))
        let maxSide = Double(max(comp.width, comp.height)) * scale
        let s = maxSide > 4096 ? scale * 4096 / maxSide : scale
        let w = max(1, Int((Double(comp.width) * s).rounded())), h = max(1, Int((Double(comp.height) * s).rounded()))
        guard depth < 12, Self.hasNestedRenderStackRoom() else {
            fx.recordFailure("Nested render limit in \(comp.name). Pre-render the inner composition.", for: cb)
            return nil
        }
        let tex = pool.acquire(width: w, height: h)
        guard !pool.allocationFailed else { return nil }
        comp.background.a = 0
        comp.precompList = library
        comp.precompDepth = depth + 1
        encode(project: comp, time: layer.sourceTime(at: time), renderScale: s, into: tex, commandBuffer: cb, pool: pool, mediaURL: mediaURL)
        // Restore the parent's encode context.
        precompLibrary = library
        currentPool = pool
        currentDepth = depth
        return tex
    }
    // Set Matte reads the source plate, before its layer transform and effects.
    // Render directly into the target footprint, avoiding a full-composition pass
    // and recursion through an effect that references its own layer.
    private func assignSourceMatte(_ ctx: inout EffectContext, project: Project, time: Double,
                                   mediaURL: (String) -> URL) {
        guard currentDepth < 6, ctx.effect.imported?.support != .unavailable,
              let id = ctx.effect.text?["layer"].flatMap(UUID.init(uuidString:)),
              let ref = project.layers.first(where: { $0.id == id }),
              !ref.isAudioOnly, ref.content != .camera, ref.content != .light else { return }
        let target = ctx.temp()
        fx.run("fxClear", ctx.cb, textures: [target], grid: target)
        ctx.reference = target
        let half = Self.layerHalfSize(ref, time: time)
        guard half.x > 0, half.y > 0 else { return }
        let buffer = SIMD2(Double(ctx.width), Double(ctx.height))
        let size = ctx.layerPixels ?? buffer
        let center = ctx.layerPixelOrigin.map { $0 + size * 0.5 } ?? buffer * 0.5
        let fit = ctx.effect.bool("stretch")
        let x = fit ? size.x / (2 * half.x) : ctx.unit
        let y = fit ? size.y / (2 * half.y) : ctx.unit
        let density = max(x, y)
        guard x > 0, y > 0, density.isFinite else { return }
        let matrix = simd_double3x3(columns: (SIMD3(x, 0, 0), SIMD3(0, y, 0), SIMD3(center.x, center.y, 1)))
        if let path = Self.shapePath(ref, time: time) {
            drawShapePath(cb: ctx.cb, target: target, matrix: matrix, layer: ref, path: path, time: time,
                          opacity: 1, blend: .normal, aa: 1 / density)
        } else if case .text = ref.content {
            drawText(cb: ctx.cb, target: target, matrix: matrix, density: density, layer: ref, time: time,
                     opacity: 1, blend: .normal)
        } else if let texture = sourceTexture(ref, sourceTime: ref.sourceTime(at: time), time: time,
                                              density: density, cb: ctx.cb, mediaURL: mediaURL) {
            drawQuad(cb: ctx.cb, target: target, matrix: matrix, halfSize: half, aa: 1 / density, opacity: 1,
                     layer: ref, time: time, source: texture, premultipliedImage: false, blendOverride: .normal)
        } else {
            ctx.reference = nil
        }
    }

    /// Renders `ref` alone (comp space) and resamples it into another layer's effect buffer, so an effect can read
    /// it pixel-for-pixel where the two overlap on screen.
    private func layerInBuffer(_ ref: Layer, project: Project, time: Double, renderScale: Double, comp: MTLTexture,
                               placement M: simd_double3x3, toLocal: simd_double3x3, size: (Int, Int),
                               cb: MTLCommandBuffer, pool: TexturePool, mediaURL: (String) -> URL) -> MTLTexture? {
        guard currentDepth < 8 else { return nil }
        let full = fullLayer(ref, project: project, time: time, renderScale: renderScale,
                             comp: comp, cb: cb, pool: pool, mediaURL: mediaURL)
        return mappedComposition(full, placement: M, toLocal: toLocal, size: size, cb: cb, pool: pool, time: time)
    }

    /// Sample the already composited lower layers in the exact coordinate
    /// system of the current effect. Never recurse through the active layer.
    private func mappedComposition(_ comp: MTLTexture, placement M: simd_double3x3, toLocal: simd_double3x3,
                                   size: (Int,Int), cb: MTLCommandBuffer, pool: TexturePool, time: Double) -> MTLTexture {
        let out = pool.acquire(width: size.0, height: size.1)
        fx.run("fxClear", cb, textures: [out], grid: out)
        // comp-image local (centered) -> comp px -> layer local -> buffer px.
        let center = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(Double(comp.width) / 2, Double(comp.height) / 2, 1)))
        let place = toLocal.inverse * M.inverse * center
        let carrier = Layer(name: "ref", content: .solid, outPoint: 1, transform: LayerTransform(position: Animated(.zero)), size: Animated(Vec2(1, 1)))
        drawQuad(cb: cb, target: out, matrix: place, halfSize: Vec2(Double(comp.width) / 2, Double(comp.height) / 2), aa: 0.5,
                 opacity: 1, layer: carrier, time: time, source: .image(comp), premultipliedImage: true, blendOverride: .normal)
        return out
    }

    /// Isolated comp-space coverage/reference, retaining group descendants and external parent transforms.
    private func fullLayer(_ layer: Layer, project: Project, time: Double, renderScale: Double, comp: MTLTexture,
                           cb: MTLCommandBuffer, pool: TexturePool, mediaURL: (String) -> URL) -> MTLTexture {
        let out = pool.acquire(width: comp.width, height: comp.height)
        fx.run("fxClear", cb, textures: [out], grid: out)
        guard currentDepth < 8, Self.hasNestedRenderStackRoom(), !pool.allocationFailed else { return out }
        let library = precompLibrary, depth = currentDepth, savedPool = currentPool
        let savedParts = groupParts, savedCameras = groupCameras
        var sub = project, one = layer
        one.maskBelow = .none; one.trackMatte = .none; one.clipToBelow = false; one.isSolo = false; one.isVisible = true; one.groupID = nil
        one.effects.removeAll { $0.typeID == MotionTrail.id }
        let descendants = layer.isGroup ? EditorState.descendantIDs(of: layer.id, in: project) : []
        sub.layers = project.layers.filter { $0.content == .camera && $0.id != one.id && !descendants.contains($0.id) } + [one] + project.layers.filter { descendants.contains($0.id) }
        sub.parentContext = project.layers + (project.parentContext ?? [])
        sub.background = RGBA(0, 0, 0, 0); sub.precompDepth = currentDepth + 1
        encode(project: sub, time: time, renderScale: renderScale, into: out, commandBuffer: cb, pool: pool, mediaURL: mediaURL)
        precompLibrary = library; currentDepth = depth; currentPool = savedPool
        groupParts = savedParts; groupCameras = savedCameras
        return out
    }

    private func encodeBackdropDisplacement(_ layer: Layer, matte: Layer?, project: Project, time: Double, renderScale: Double,
                                           opacity: Double, comp: MTLTexture, cb: MTLCommandBuffer, pool: TexturePool,
                                           mediaURL: (String) -> URL) {
        let effects = layer.effects.filter { $0.isEnabled && !(EffectRegistry.definition($0.typeID)?.isTransformEffect ?? false) }
        guard let index = effects.firstIndex(where: { $0.typeID == "awi18.displacementMap" && $0.choice("target") == 1 }) else { return }
        var carrier = layer
        carrier.effects = Array(effects.prefix(index)) + layer.effects.filter { $0.isEnabled && (EffectRegistry.definition($0.typeID)?.isTransformEffect ?? false) }
        carrier.transform.opacity = Animated(100)
        carrier.blendMode = .normal
        if carrier.content == .adjustment { carrier.content = .solid; carrier.fill = Animated(.white) }
        var coverage = fullLayer(carrier, project: project, time: time, renderScale: renderScale, comp: comp, cb: cb, pool: pool, mediaURL: mediaURL)
        if let matte {
            let mask = fullLayer(matte, project: project, time: time, renderScale: renderScale, comp: comp, cb: cb, pool: pool, mediaURL: mediaURL)
            let mixed = pool.acquire(width: comp.width, height: comp.height)
            var params = EffectParams(); params.i.x = 6
            params.i.y = UInt32(TrackMatte.allCases.firstIndex(of: layer.trackMatte == .none ? .alpha : layer.trackMatte) ?? 1) - 1
            fx.run("fxGlow4", cb, textures: [coverage, mixed, mask], params: params, grid: mixed)
            coverage = mixed
        }
        let copy = pool.acquire(width: comp.width, height: comp.height)
        fx.run("fxCopy", cb, textures: [comp, copy], grid: copy)
        var current = copy
        var keySource: MTLTexture?
        for effect in effects.dropFirst(index) {
            guard let definition = EffectRegistry.definition(effect.typeID), case .pixels(let run) = definition.stage else { continue }
            var context = EffectContext(gpu: fx, cb: cb, input: current, effect: effect, time: time, unit: renderScale, pool: pool)
            context.trackKeySource(&keySource)
            if ImportedEffectRenderers.backdropTypes.contains(effect.typeID) { context.reference = copy }
            context.layerPixels = SIMD2(Double(comp.width), Double(comp.height))
            if effect.typeID == LandmarkMorph.id { context.cleanMorphText = LandmarkMorph.usesText(effect, source: layer, project: project, time: time) }
            if effect.typeID == LandmarkMorph.id && (context.num("progress") <= 0 ||
                LandmarkMorph.destination(effect, source: layer, project: project, time: time) == nil) { continue }
            if effect.typeID == ImportedEffectRenderers.setMatteID {
                assignSourceMatte(&context, project: project, time: time, mediaURL: mediaURL)
            } else if let id = effect.text?["layer"].flatMap(UUID.init(uuidString:)), id != layer.id,
               let reference = project.layers.first(where: { $0.id == id }) {
                context.reference = fullLayer(reference, project: project, time: time, renderScale: renderScale, comp: comp, cb: cb, pool: pool, mediaURL: mediaURL)
            } else if effect.typeID == "awi18.displacementMap" { context.reference = coverage }
            current = run(context)
        }
        var params = EffectParams(); params.a.x = Float(opacity)
        if layer.blendMode == .normal {
            fx.run("fxBackdropMix", cb, textures: [comp, current, coverage], params: params, grid: comp)
        } else {
            let masked = pool.acquire(width: comp.width, height: comp.height)
            fx.run("fxBackdropMask", cb, textures: [current, masked, coverage], params: params, grid: masked)
            let matrix = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(Double(comp.width) / 2, Double(comp.height) / 2, 1)))
            drawQuad(cb: cb, target: comp, matrix: matrix, halfSize: Vec2(Double(comp.width) / 2, Double(comp.height) / 2), aa: 0.5,
                     opacity: 1, layer: layer, time: time, source: .image(masked), premultipliedImage: true, blendOverride: layer.blendMode)
        }
    }

    /// Renders a group's parts (comp space, transparent) at the layer's density; the group layer then places
    /// this picture with its own transform, masks and effects. The group layer is comp-sized and centered,
    /// so with an untouched group transform the parts land exactly where they are.
    private func renderGroup(_ group: Layer, time: Double, density: Double, cb: MTLCommandBuffer, mediaURL: (String) -> URL) -> MTLTexture? {
        guard currentDepth < 8, Self.hasNestedRenderStackRoom(), let pool = currentPool, !pool.allocationFailed else { return nil }
        // Parenting is already baked into the parts this frame: drop links so it is not applied twice.
        var members = (groupParts[group.id] ?? []).map { l -> Layer in var c = l; c.parentID = nil; c.groupID = nil; return c }
        var visited = Set([group.id]), frontier = members.filter(\.isGroup).map(\.id)
        while let id = frontier.popLast() {
            guard visited.insert(id).inserted else { continue }
            let descendants = (groupParts[id] ?? []).filter { !visited.contains($0.id) }
            members.append(contentsOf: descendants)
            frontier.append(contentsOf: descendants.filter(\.isGroup).map(\.id))
        }
        let hs = Self.layerHalfSize(group, time: time)
        let width = group.groupCanvasSize?.x ?? hs.x * 2
        let height = group.groupCanvasSize?.y ?? hs.y * 2
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              width < Double(Int.max), height < Double(Int.max) else { return nil }
        let w0 = max(1, Int(width.rounded())), h0 = max(1, Int(height.rounded()))
        let scale = min(2, max(0.05, density))
        let maxSide = Double(max(w0, h0)) * scale
        let s = maxSide > 4096 ? scale * 4096 / maxSide : scale
        let tex = pool.acquire(width: max(1, Int((Double(w0) * s).rounded())), height: max(1, Int((Double(h0) * s).rounded())))
        guard !pool.allocationFailed else { return nil }
        var sub = Project.new(name: "group", width: w0, height: h0, fps: 30, duration: 1, background: RGBA(0, 0, 0, 0))
        let memberIDs = Set(members.map(\.id))
        sub.layers = groupCameras.filter { !memberIDs.contains($0.id) } + members
        if let source = groupSource {
            let ids = EditorState.descendantIDs(of: group.id, in: source)
            sub.layers = source.layers.filter { $0.content == .camera && !ids.contains($0.id) } + source.layers.filter { ids.contains($0.id) }.map { member in
                var child = member
                if child.groupID == group.id { child.groupID = nil }
                return child
            }
            sub.parentContext = source.layers + (source.parentContext ?? [])
            sub.fps = source.fps; sub.duration = source.duration
            sub.motionBlurEnabled = source.motionBlurEnabled
            sub.blurAllLayers = source.blurAllLayers; sub.sharpLayerIDs = source.sharpLayerIDs
            sub.shutterAngle = source.shutterAngle; sub.shutterPhase = source.shutterPhase
            sub.blurSamples = source.blurSamples; sub.smoothMotion = source.smoothMotion
        }
        sub.precomps = precompLibrary
        sub.precompList = precompLibrary
        sub.precompDepth = currentDepth + 1
        let library = precompLibrary, depth = currentDepth, saved = groupParts, cams = groupCameras
        encode(project: sub, time: time, renderScale: s, into: tex, commandBuffer: cb, pool: pool, mediaURL: mediaURL, smoothingPrepared: true)
        precompLibrary = library; currentPool = pool; currentDepth = depth; groupParts = saved; groupCameras = cams
        return tex
    }

    /// Track matte: renders the layer and its matte separately at comp size, multiplies, then composites with the layer's blend mode.
    private func encodeMatted(_ layer: Layer, matte: Layer, project: Project, time: Double, renderScale: Double, comp: MTLTexture,
                              cb: MTLCommandBuffer, pool: TexturePool, mediaURL: (String) -> URL) {
        // `fullLayer` retains group descendants and precomp alpha. Rendering only the container row turns groups
        // into their rectangular canvas and makes clouds/noise/procedurals ignore the visible subject silhouette.
        let content = fullLayer(layer, project: project, time: time, renderScale: renderScale, comp: comp,
                                cb: cb, pool: pool, mediaURL: mediaURL)
        let m = fullLayer(matte, project: project, time: time, renderScale: renderScale, comp: comp,
                          cb: cb, pool: pool, mediaURL: mediaURL)
        let out = pool.acquire(width: comp.width, height: comp.height)
        var p = EffectParams()
        p.i.x = 6
        p.i.y = UInt32(TrackMatte.allCases.firstIndex(of: layer.trackMatte == .none ? .alpha : layer.trackMatte) ?? 1) - 1
        fx.run("fxGlow4", cb, textures: [content, out, m], params: p, grid: out)
        let I = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(Double(comp.width) / 2, Double(comp.height) / 2, 1)))
        drawQuad(cb: cb, target: comp, matrix: I, halfSize: Vec2(Double(comp.width) / 2, Double(comp.height) / 2), aa: 0.5,
                 opacity: 1, layer: layer, time: time, source: .image(out), premultipliedImage: true)
    }

    /// Runs an adjustment against the accumulated scene, then reveals that processed scene through the exact alpha
    /// of the matte below. This is the adjustment-layer equivalent of AE's clipped adjustment workflow.
    private func encodeMattedAdjustment(_ layer: Layer, matte: Layer, project: Project, time: Double,
                                        renderScale: Double, opacity: Double, comp: MTLTexture,
                                        cb: MTLCommandBuffer, pool: TexturePool, mediaURL: (String) -> URL) {
        let original = pool.acquire(width: comp.width, height: comp.height)
        fx.run("fxCopy", cb, textures: [comp, original], grid: original)
        encodeAdjustment(layer, project: project, mediaURL: mediaURL, effects: layer.effects.filter(\.isEnabled), time: time, renderScale: renderScale,
                         opacity: opacity, comp: comp, cb: cb, pool: pool,
                         shutter: project.blurs(layer, at: time) ? project.shutterAngle / 360 / max(project.fps, 1) : 0,
                         sampleCount: min(project.blurSamples, effectiveBlurSampleCap ?? project.blurSamples))
        let processed = pool.acquire(width: comp.width, height: comp.height)
        fx.run("fxCopy", cb, textures: [comp, processed], grid: processed)
        fx.run("fxCopy", cb, textures: [original, comp], grid: comp)
        let coverage = fullLayer(matte, project: project, time: time, renderScale: renderScale, comp: comp,
                                 cb: cb, pool: pool, mediaURL: mediaURL)
        var params = EffectParams(); params.a.x = 1; params.a.y = 1
        fx.run("fxBackdropMix", cb, textures: [comp, processed, coverage], params: params, grid: comp)
    }

    /// Echo trails: each echoing layer gets delayed, fading copies stacked underneath it (all keyframes and media delayed).
    static func expandEchoes(_ p: Project, meshSource: Project? = nil, time: Double = 0) -> Project {
        guard p.layers.contains(where: { ($0.timeFX?.echoCount ?? 0) > 0 }) else { return p }
        var q = p
        var out: [Layer] = []
        var meshFrames: [Double: Project] = [:]
        func binding(_ id: UUID, at sampleTime: Double) -> BoneMeshBinding? {
            guard let source = meshSource else { return nil }
            if meshFrames[sampleTime] == nil {
                meshFrames[sampleTime] = resolveParenting(ExpressionResolver.resolve(source,time: sampleTime),time: sampleTime,meshSource: source)
            }
            guard var mesh = meshFrames[sampleTime]?.layers.first(where: { $0.id == id })?.boneMesh else { return nil }
            // Palette already represents the delayed pose; nested encoding must not replace it with the current pose.
            mesh.frameTime = time
            return mesh
        }
        // A layer used as a track matte by the layer below keeps its slot (no echo copies between them).
        let matteSources = Set(p.layers.indices.compactMap { i -> UUID? in
            let layer = p.layers[i]
            guard layer.trackMatte != .none else { return nil }
            return layer.matteSourceID ?? (i > 0 ? p.layers[i - 1].id : nil)
        })
        for l in p.layers {
            var current = l
            if l.boneMesh != nil,meshSource != nil { current.boneMesh = binding(l.id,at: time) }
            out.append(current)
            guard let fx = l.timeFX, fx.echoCount > 0, !matteSources.contains(l.id) else { continue }
            for k in 1...min(fx.echoCount, 24) {
                var c = l
                c.id = UUID()
                c.timeFX?.echoCount = 0
                c.spatialRepeater = nil // Echoes must not acquire independent array slots.
                c.trackMatte = .none
                if l.boneMesh != nil,meshSource != nil { c.boneMesh = binding(l.id,at: time-Double(k)*fx.echoDelay) }
                c.shiftTiming(by: Double(k) * fx.echoDelay, duration: p.duration)
                c.inPoint = l.inPoint
                c.transform.opacity = c.transform.opacity.mapped { $0 * pow(max(0, min(1, fx.echoDecay)), Double(k)) }
                out.append(c)
            }
        }
        q.layers = out
        return q
    }

    struct LightGPU { var posType: SIMD4<Float>; var dirCone: SIMD4<Float>; var color: SIMD4<Float>; var falloff: SIMD4<Float>
        var profile: SIMD4<Float> = .zero
    }
    struct ShadowCasterGPU { var inv0: SIMD4<Float>; var inv1: SIMD4<Float>; var plane: SIMD4<Float>; var halfSize: SIMD4<Float> }
    struct LightPass {
        var w0: SIMD4<Float>; var w1: SIMD4<Float>; var w2: SIMD4<Float>; var normal: SIMD4<Float>
        var camPos: SIMD4<Float>; var tex: SIMD4<Float>; var count: SIMD4<UInt32>
        var surface: SIMD4<Float>; var surfaceFlags: SIMD4<UInt32>; var finish: SIMD4<Float>; var reliefShape: SIMD4<Float>
    }

    /// Active lights in world space for this frame.
    static func lightsGPU(_ p: Project, time: Double) -> [LightGPU] {
        p.layers.compactMap { l -> LightGPU? in
            guard l.content == .light, l.isActive(at: time), let o = l.light else { return nil }
            let t = l.transform
            let pos = t.position.value(at: time)
            let R = CameraState.layerRotation(t, at: time)
            let dir = t.sourceParentPose?.world[2] ?? (CameraState.lightBasis(l, at: time) * (R * SIMD4<Double>(0, 0, 1, 0)))
            let c = o.color.value(at: time), k = o.intensity.value(at: time) / 100
            let type: Float = [LightType.point: 0, .spot: 1, .parallel: 2, .ambient: 3][o.type] ?? 0
            let radius = Float(o.falloffRadius.value(at: time))
            let fade = Float(o.fadeDistance.value(at: time))
            let mode: Float = o.falloffProfile == .smooth ? 1 : o.falloffProfile == .inverseSquare ? 2 : 0
            return LightGPU(posType: SIMD4(Float(pos.x), Float(pos.y), Float(t.positionZ.value(at: time)), type),
                            dirCone: SIMD4(Float(dir.x), Float(dir.y), Float(dir.z), Float(cos(o.coneAngle.value(at: time) / 2 * .pi / 180))),
                            color: SIMD4(Float(c.r * k), Float(c.g * k), Float(c.b * k), Float(o.coneFeather.value(at: time) / 100)),
                            falloff: SIMD4(radius.isFinite ? max(0, radius) : 0, o.castsShadows ? Float(o.shadowDarkness / 100) : 0,
                                           Float(o.shadowBlur), Float(min(100, max(0, o.shadowSpread?.value(at: time) ?? 0)))),
                            profile: SIMD4(mode, fade.isFinite ? max(0, fade) : 0, 0, 0))
        }
    }

    private func prepareShadowCasters(project: Project, time: Double, lights: [LightGPU], spatialSources: Set<UUID>,
                                      cb: MTLCommandBuffer, pool: TexturePool, mediaURL: (String) -> URL) {
        shadowCasters = []
        if lights.contains(where: { $0.falloff.y > 0 }) {
            for l in project.layers where l.is3D && l.castsShadows && l.isActive(at: time) && l.isVisible {
                // A receiver reads at most four casters and can skip itself.
                if shadowCasters.count == 5 { break }
                if let bins = aeBins, bins[l.id] == nil { continue }
                let localTime = spatialSources.contains(l.id) ? (l.timeFX?.localTime(time) ?? time) : time
                guard let (tex, hs) = shadowCoverage(for: l, time: localTime, cb: cb, pool: pool, mediaURL: mediaURL) else { continue }
                var worlds = [Self.layerWorld(l, time: localTime)]
                if spatialSources.contains(l.id), let array = l.spatialRepeater {
                    let tr = l.transform
                    let anchor = tr.anchor.value(at: localTime)
                    let center = SIMD3(anchor.x, anchor.y, tr.sourceDepth?.anchor.value(at: localTime) ?? 0)
                    let base = worlds[0] * CameraState.translation(center)
                    let half = Self.layerHalfSize(l, time: localTime)
                    worlds = array.localTransforms(time: localTime, halfSize: half).prefix(5 - shadowCasters.count).map {
                        base * $0 * CameraState.translation(-center)
                    }
                }
                for W in worlds {
                    guard W.determinant.isFinite, abs(W.determinant) > 1e-12 else { continue }
                    let inv = W.inverse
                    var n = W * SIMD4(0, 0, 1, 0)
                    n /= max(simd_length(SIMD3(n.x, n.y, n.z)), 1e-9)
                    let o = W * SIMD4(0, 0, 0, 1)
                    let gpu = ShadowCasterGPU(inv0: SIMD4(Float(inv[0][0]), Float(inv[1][0]), Float(inv[2][0]), Float(inv[3][0])),
                                              inv1: SIMD4(Float(inv[0][1]), Float(inv[1][1]), Float(inv[2][1]), Float(inv[3][1])),
                                              plane: SIMD4(Float(n.x), Float(n.y), Float(n.z), Float(n.x * o.x + n.y * o.y + n.z * o.z)),
                                              halfSize: SIMD4(Float(hs.x), Float(hs.y), 0, 0))
                    shadowCasters.append((l.id, gpu, tex))
                }
            }
        }
    }

    private func shadowCoverage(for layer: Layer, time: Double, cb: MTLCommandBuffer, pool: TexturePool,
                                mediaURL: (String) -> URL) -> (MTLTexture, Vec2)? {
        let half = Self.layerHalfSize(layer, time: time)
        guard half.x.isFinite, half.y.isFinite, min(half.x, half.y) > 0 else { return nil }
        let sourceTime = layer.sourceTime(at: time)
        let maskPath = layer.textGuideMask?.id
        let masks = layer.masks.filter { $0.mode != .none && !$0.effectsOnly && $0.id != maskPath }
        let shape = Self.shapePath(layer, time: time)
        let mesh = layer.boneMesh
        if mesh == nil, masks.isEmpty, layer.cutout == nil, shape == nil, layer.text == nil {
            switch sourceTexture(layer, sourceTime: sourceTime, time: time, density: 0.5, cb: cb, mediaURL: mediaURL) {
            case .image(let source)?, .model(let source)?: return (source, half)
            case nil: return nil
            case .solid?: return (whiteTexture, half)
            case .shape?: break
            }
        }
        let extent: Vec2
        if let mesh, let palette = mesh.frameMatrices {
            let reach = mesh.reach(matrices: palette)
            extent = Vec2(max(half.x, reach.x), max(half.y, reach.y))
        } else {
            extent = half
        }
        let density = min(0.5, 512 / (2 * max(extent.x, extent.y)))
        let width = max(1, Int(ceil(extent.x * 2 * density)))
        let height = max(1, Int(ceil(extent.y * 2 * density)))
        let bounds = Vec2(Double(width) / (2 * density), Double(height) / (2 * density))
        let matrix = simd_double3x3(columns: (SIMD3(density, 0, 0), SIMD3(0, density, 0),
                                             SIMD3(Double(width) / 2, Double(height) / 2, 1)))
        let coverage = pool.acquire(width: width, height: height)
        fx.run("fxClear", cb, textures: [coverage], grid: coverage)
        if let shape {
            drawShapePath(cb: cb, target: coverage, matrix: matrix, layer: layer, path: shape, time: time,
                          opacity: 1, blend: .normal, aa: 1 / density)
        } else if layer.text != nil {
            drawText(cb: cb, target: coverage, matrix: matrix, density: density, layer: layer, time: time, opacity: 1, blend: .normal)
        } else {
            guard let source = sourceTexture(layer, sourceTime: sourceTime, time: time, density: density, cb: cb, mediaURL: mediaURL) else { return nil }
            drawQuad(cb: cb, target: coverage, matrix: matrix, halfSize: half, aa: 1 / density, opacity: 1,
                     layer: layer, time: time, source: source, premultipliedImage: false, blendOverride: .normal)
        }
        if !masks.isEmpty {
            PathGPU.shared?.applyMasks(cb: cb, layer: coverage, masks: masks, time: time, matrix: matrix,
                                       aa: 1 / density, pool: pool)
        }
        if layer.cutout != nil {
            applyCutout(cb: cb, layer: coverage, layerModel: layer, sourceTime: sourceTime,
                        matrix: matrix, halfSize: half, mediaURL: mediaURL)
        }
        if let mesh, let palette = mesh.frameMatrices {
            let warped = pool.acquire(width: width, height: height)
            if BoneMeshGPU.encode(mesh, matrices: palette, input: coverage, output: warped, unit: density,
                                  commandBuffer: cb, device: device) { return (warped, bounds) }
        }
        return (coverage, bounds)
    }

    private func encodeLights(cb: MTLCommandBuffer, src: MTLTexture, dst: MTLTexture, layer: Layer, time: Double, camera: CameraState,
                              lights: [LightGPU], density: Double, ext: Vec2, halfSize: Vec2, mediaURL: (String) -> URL) {
        var surface = layer
        if !surface.is3D {
            if layer.activeRelight == nil { surface.transform.positionZ = Animated(0) }
            surface.transform.rotationX = Animated(0)
            surface.transform.rotationY = Animated(0)
        }
        let W = Self.layerWorld(surface, time: time)
        let camPos = camera.world * SIMD4(0, 0, 0, 1)
        var n = W * SIMD4(0, 0, -1, 0)
        let len = max(simd_length(SIMD3(n.x, n.y, n.z)), 1e-9)
        n /= len
        func f4(_ v: SIMD4<Double>) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), Float(v.w)) }
        var pass = LightPass(w0: f4(W.columns.0), w1: f4(W.columns.1), w2: f4(W.columns.3), normal: f4(n), camPos: f4(camPos),
                             tex: SIMD4(Float(1 / density), Float(max(0.5, halfSize.x)), Float(-ext.x + 0.5 / density), Float(-ext.y + 0.5 / density)),
                             count: SIMD4(UInt32(min(lights.count, 8)), 0, 0, 0),
                             surface: .zero, surfaceFlags: .zero, finish: .zero, reliefShape: SIMD4(1, 0, 0, 0))
        var normal: MTLTexture?
        var depth: MTLTexture?
        if let material = layer.activeRelight {
            let t = layer.sourceTime(at: time)
            normal = relightTexture(material.maps[.normal], sourceTime: t, layerID: layer.id, pass: .normal, mediaURL: mediaURL)
            depth = relightTexture(material.maps[.depth], sourceTime: t, layerID: layer.id, pass: .depth, mediaURL: mediaURL)
            let inspectRaw = material.preview == .rawDepth
            var cleaned = false
            if let estimated = depth, material.maps[.depth]?.usesEstimatedDepth == true, !inspectRaw {
                depth = cleanEstimatedRelief(estimated, source: src, bounds: ext, halfSize: halfSize, density: density,
                                             strength: material.depthCleanup ?? 0.72, cb: cb)
                cleaned = (material.depthCleanup ?? 0.72) > 0 && currentPool != nil
            }
            if depth == nil, let generated = material.generated {
                depth = generateRelief(generated, source: src, bounds: ext, halfSize: halfSize, density: density, cb: cb)
            }
            var fitted = false
            if let input = depth, normal == nil, !inspectRaw, let form = material.formSmoothing,
               let field = fitRelief(input, source: src, bounds: ext, halfSize: halfSize, density: density,
                                     amount: form, softness: material.reliefSoftness ?? 0.24, cleaned: cleaned, cb: cb) {
                depth = field
                fitted = true
            }
            pass.finish = SIMD4(Float(min(100, max(0, material.lightWrap ?? 0)) / 100),
                                Float(min(100, max(0, material.inkProtection ?? 0)) / 100),
                                Float(min(100, max(0, material.reliefOcclusion ?? 80)) / 100),
                                Float(min(1, max(0, material.splitPosition ?? 0.5))))
            pass.reliefShape = SIMD4(Float(min(2, max(0.1, material.depthRange ?? 1))),
                                     Float(min(1, max(0, material.edgeRefinement ?? 0))),
                                     Float(min(1, max(0, material.reliefSoftness ?? 0.24))), 0)
            let estimatedDepth = material.maps[.depth]?.usesEstimatedDepth == true && depth != nil && normal == nil
            let maxNormalStrength = estimatedDepth ? 4.0 : 2.0
            pass.surface = SIMD4(Float(min(500, max(0, material.depth))), Float(min(maxNormalStrength, max(0, material.normalStrength / 100))),
                                 Float(min(1, max(0.04, material.roughness / 100))), Float(min(1, max(0, material.specular / 100))))
            var flags: UInt32 = material.invertDepth ? 1 : 0
            if material.flipNormalY { flags |= 2 }
            if material.reliefShadows { flags |= 4 }
            if estimatedDepth { flags |= 8 }
            if fitted { flags |= 16 }
            pass.surfaceFlags = SIMD4(normal == nil ? 0 : 1, depth == nil ? 0 : 1, flags,
                                      1 | ((material.preview?.rawValue ?? 0) << 1))
            pass.count.w = Float(max(0.5, halfSize.y)).bitPattern
        }
        var ls = Array(lights.prefix(8))
        if ls.isEmpty { ls = [LightGPU(posType: .zero, dirCone: .zero, color: .zero, falloff: .zero)] }
        // Shadow casters (not the layer itself).
        let receiverBin = aeBins?[layer.id]
        let casters = shadowCasters.filter { $0.id != layer.id && aeBins?[$0.id] == receiverBin }.prefix(4)
        var cs = casters.map(\.gpu)
        if cs.isEmpty { cs = [ShadowCasterGPU(inv0: .zero, inv1: .zero, plane: .zero, halfSize: .zero)] }
        pass.count.y = UInt32(casters.count)
        pass.count.z = layer.acceptsShadows ? 1 : 0
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(lightPSO)
        enc.setTexture(src, index: 0)
        enc.setTexture(dst, index: 1)
        for k in 0..<4 { enc.setTexture(k < casters.count ? casters[casters.startIndex + k].tex : whiteTexture, index: 2 + k) }
        enc.setTexture(normal ?? whiteTexture, index: 6)
        enc.setTexture(depth ?? whiteTexture, index: 7)
        enc.setBytes(&pass, length: MemoryLayout<LightPass>.stride, index: 0)
        enc.setBytes(&ls, length: MemoryLayout<LightGPU>.stride * max(ls.count, 1), index: 1)
        enc.setBytes(&cs, length: MemoryLayout<ShadowCasterGPU>.stride * cs.count, index: 2)
        dispatch(enc, pso: lightPSO, width: dst.width, height: dst.height)
        enc.endEncoding()
    }

    /// Motion-blur samples allowed in the live preview (nil = the project's full setting, used by export).
    nonisolated(unsafe) static var allowPrecompProxy = true
    nonisolated(unsafe) static var blurSampleCap: Int? = 8

    /// Max side of an offscreen layer buffer.
    static let maxLayerTexture = 4096

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw RenderError.noDevice }
        self.device = device
        self.queue = queue
        guard let lib = device.makeDefaultLibrary() else { throw RenderError.pipeline("no default library") }
        func compute(_ name: String) throws -> MTLComputePipelineState {
            guard let f = lib.makeFunction(name: name) else { throw RenderError.pipeline(name) }
            return try device.makeComputePipelineState(function: f)
        }
        clearPSO = try compute("clearComp")
        drawPSO = try compute("drawLayer")
        glyphPSO = try compute("drawGlyphTxt1")
        lightPSO = try compute("applyLights")
        toBGRAPSO = try compute("compToBGRA")
        fx = try EffectGPU(device: device, library: lib)
        let rp = MTLRenderPipelineDescriptor()
        rp.vertexFunction = lib.makeFunction(name: "displayVertex")
        rp.fragmentFunction = lib.makeFunction(name: "displayFragment")
        rp.colorAttachments[0].pixelFormat = .bgra8Unorm
        displayPSO = try device.makeRenderPipelineState(descriptor: rp)
        motionTrailPSO = try MotionTrail.pipeline(device: device, library: lib)
        loader = MTKTextureLoader(device: device)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        d.usage = [.shaderRead]
        guard let dummy = device.makeTexture(descriptor: d) else { throw RenderError.texture }
        var zero: UInt32 = 0
        dummy.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 4)
        self.dummy = dummy
    }

    func makePool(spareLimit: Int? = nil) -> TexturePool { TexturePool(device: device, spareLimit: spareLimit) }

    // MARK: Textures

    func makeCompTexture(width: Int, height: Int, shared: Bool = false) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.compFormat, width: max(1, width), height: max(1, height), mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = shared ? .shared : .private
        return device.makeTexture(descriptor: d)
    }

    func imageTexture(url: URL, sourceTime: Double = 0) -> MTLTexture? {
        let path = url.path
        var key = path
        cacheLock.lock(); defer { cacheLock.unlock() }
        var gifFrame: (GIFPlaybackSource, Int)?
        if url.pathExtension.lowercased() == "gif" {
            // A loop reuses the very same textures on every pass, including
            // backward seeks. Never cache an entry per timeline timestamp.
            let source: GIFPlaybackSource
            if let hit = gifSources.firstIndex(where: { $0.path == path }) {
                source = gifSources.remove(at: hit).source
            } else {
                guard let opened = GIFPlaybackSource(url: url) else { return nil }
                source = opened
                if gifSources.count >= 8 { gifSources.removeFirst() }
            }
            gifSources.append((path, source))
            let index = source.clock.index(at: sourceTime)
            key += "\0gif\(index)"
            gifFrame = (source, index)
        }
        if let t = imageCache[key] {
            imageOrder.removeAll { $0 == key }; imageOrder.append(key)
            return t
        }
        let options: [MTKTextureLoader.Option: Any] = [
            .SRGB: false,
            .textureStorageMode: MTLStorageMode.private.rawValue,
            .origin: MTKTextureLoader.Origin.topLeft,
            .allocateMipmaps: true,
            .generateMipmaps: true,
        ]
        var t: MTLTexture?
        if let (source, index) = gifFrame {
            guard let frame = source.image(at: index) else { return nil }
            t = try? loader.newTexture(cgImage: frame, options: options)
            if t == nil {
                t = try? loader.newTexture(cgImage: frame, options: [.SRGB: false, .origin: MTKTextureLoader.Origin.topLeft])
            }
        } else {
            t = try? loader.newTexture(URL: url, options: options)
        }
        if t == nil, gifFrame == nil, let image = UIImage(contentsOfFile: url.path) {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.preferredRange = .standard
            let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
            let factor = min(1, 8192 / max(pixels.width, pixels.height))
            let size = CGSize(width: max(1, pixels.width * factor), height: max(1, pixels.height * factor))
            let normalized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            if let cg = normalized.cgImage {
                t = try? loader.newTexture(cgImage: cg, options: [.SRGB: false, .origin: MTKTextureLoader.Origin.topLeft])
            }
        }
        if let t {
            let cost = max(t.allocatedSize, t.width * t.height * 4 * 4 / 3)
            guard cost <= Self.imageCacheBudget else { return t }
            while !imageOrder.isEmpty && (imageCacheBytes + cost > Self.imageCacheBudget || imageOrder.count >= 64) {
                let old = imageOrder.removeFirst()
                if let texture = imageCache.removeValue(forKey: old) { imageCacheBytes -= max(texture.allocatedSize, texture.width * texture.height * 4 * 4 / 3) }
            }
            imageCache[key] = t; imageOrder.append(key); imageCacheBytes += cost
        }
        return t
    }

    func clearImageCache() {
        cacheLock.lock(); defer { cacheLock.unlock() }
        gifSources.removeAll()
        imageCache.removeAll(); imageOrder.removeAll(); imageCacheBytes = 0
    }

    // MARK: Transforms

    // Imported tile stacks can render several screens of invisible overscan
    // per pass. Keep the full sampling domain during playback, budgeting the
    // raster separately from geometry. Settled preview and export stay intact.
    static func playbackDensity(_ density: Double, extent: Vec2, width: Int, height: Int,
                                previewSamples: Int?, tiles: Bool, imported: Bool = false) -> Double {
        guard tiles || imported, let previewSamples, previewSamples <= 6,
              extent.x > 0, extent.y > 0, width > 0, height > 0 else { return density }
        // A source layer can be scaled 10x behind a small viewport. Allow
        // more detail than a repeating tile, but bound every intermediate
        // in its effect chain, regardless of original media resolution.
        let screens: Double = tiles ? (previewSamples <= 4 ? 1.75 : 3) : (previewSamples <= 4 ? 4 : 6)
        let budget = Double(width) * Double(height) * screens
        return min(density, sqrt(budget / (4 * extent.x * extent.y)))
    }

    /// Sum of transform-stage effects (shake) at `time`.
    static func transformOffsets(_ layer: Layer, time: Double) -> (dx: Double, dy: Double, dr: Double, ds: Double, sy: Double, dz: Double) {
        var o = (dx: 0.0, dy: 0.0, dr: 0.0, ds: 1.0, sy: 1.0, dz: 0.0)
        for e in layer.effects where e.isEnabled {
            guard let def = EffectRegistry.definition(e.typeID), case .transform(let f) = def.stage else { continue }
            if def.id == EffectRegistry.xmlScale.id || def.id == EffectRegistry.xmlShake.id || def.id == EffectRegistry.xmlDisplace.id {
                guard !EffectStackR4.isMuted(e) else { continue }
                let mix = EffectStackR4.mix(e,time) / 100
                let resolved = EffectStackR4.resolved(e,at:time) ?? e
                if def.id == EffectRegistry.xmlScale.id {
                    let scale = AMSourceMotion.factors(resolved,time)
                    o.ds *= 1 + (scale.x-1)*mix
                    o.sy *= 1 + (scale.y-1)*mix
                } else if def.id == EffectRegistry.xmlDisplace.id {
                    let pos = layer.transform.position.value(at: time) + Vec2(o.dx,o.dy)
                    let offset = AMSourceMotion.displacement(resolved,time,pos)
                    o.dx += offset.x*mix
                    o.dy += offset.y*mix
                } else {
                    let shake = AMSourceMotion.shake(resolved,time)
                    o.dx += shake.0*mix
                    o.dy += shake.1*mix
                    o.dz += shake.2*mix
                }
                continue
            }
            let r = f(e, time)
            o.dx += r.0; o.dy += r.1; o.dr += r.2; o.ds *= r.3; o.sy *= r.3
        }
        return o
    }

    /// Forward affine (layer local px, centered) -> comp px at render scale.
    static func layerMatrix(_ layer: Layer, time: Double, renderScale: Double, includeEffects: Bool = true) -> simd_double3x3 {
        let t = layer.transform
        let fx = includeEffects ? transformOffsets(layer, time: time) : (0, 0, 0, 1, 1, 0)
        let pos = t.position.value(at: time) + Vec2(fx.0, fx.1)
        let anc = t.anchor.value(at: time)
        let raw = t.scale.value(at: time)
        let sc = Vec2(raw.x * fx.3, raw.y * fx.4)
        let rot = (t.rotation.value(at: time) + fx.2) * .pi / 180
        let T = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(pos.x, pos.y, 1)))
        let R = simd_double3x3(columns: (SIMD3(cos(rot), sin(rot), 0), SIMD3(-sin(rot), cos(rot), 0), SIMD3(0, 0, 1)))
        let S = simd_double3x3(diagonal: SIMD3(sc.x / 100, sc.y / 100, 1))
        let A = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(-anc.x, -anc.y, 1)))
        let RS = simd_double3x3(diagonal: SIMD3(renderScale, renderScale, 1))
        return RS * T * R * S * A
    }

    /// Path drawn for a shape layer: its own bezier, or the primitive converted when a stroke is on.
    static func shapePath(_ layer: Layer, time: Double) -> BezierPath? {
        guard case .shape(let k) = layer.content else { return nil }
        if layer.shapeContents != nil { return BezierPath(vertices: []) } // compound path drawn by drawShapePath
        // Shape operators need a real path for every kind.
        if let ops = layer.shapeOps, !ops.isEmpty {
            let s = layer.size.value(at: time)
            let base: BezierPath?
            switch k {
            case .path: base = layer.path?.value(at: time)
            case .ellipse: base = .ellipse(size: s)
            case .rectangle: base = .rectangle(size: s)
            case .polygon: base = .polygon(size: s, sides: ShapeOpsMath.count(layer.sides.value(at: time), 3, 4096), inner: nil)
            case .star: base = .polygon(size: s, sides: ShapeOpsMath.count(layer.sides.value(at: time), 3, 4096), inner: layer.innerRatio.value(at: time))
            }
            return base.map { ShapeOpsMath.apply(ops, to: $0, time: time) }
        }
        if k == .path { return layer.path?.value(at: time) }
        guard layer.stroke.enabled || layer.effects.contains(where: { $0.isEnabled && EffectRegistry.definition($0.typeID)?.id == "awi23.drawProgress" }) else { return nil }
        let s = layer.size.value(at: time)
        switch k {
        case .ellipse: return .ellipse(size: s)
        case .rectangle: return .rectangle(size: s)
        case .polygon: return .polygon(size: s, sides: ShapeOpsMath.count(layer.sides.value(at: time), 3, 4096), inner: nil)
        case .star: return .polygon(size: s, sides: ShapeOpsMath.count(layer.sides.value(at: time), 3, 4096), inner: layer.innerRatio.value(at: time))
        default: return nil
        }
    }

    static func layerHalfSize(_ layer: Layer, time: Double) -> Vec2 {
        if let contents = layer.shapeContents, case .shape = layer.content {
            var reach = Vec2(0.5, 0.5)
            for draw in ShapeContentsRenderer.evaluate(contents, time: time) {
                for p in draw.paths {
                    let operated = layer.shapeOps.map { ShapeOpsMath.apply($0, to: p.mapped(draw.matrix), time: time) } ?? p.mapped(draw.matrix)
                    let b = operated.bounds
                    let sw = draw.style.stroke.enabled ? draw.style.stroke.width.value(at: time) / 2 : 0
                    let sc = max(simd_length(draw.matrix.columns.0), simd_length(draw.matrix.columns.1))
                    reach = Vec2(max(reach.x, max(abs(b.min.x), abs(b.max.x)) + sw * sc),
                                 max(reach.y, max(abs(b.min.y), abs(b.max.y)) + sw * sc))
                }
            }
            return layer.shapeOps?.repeater.map { ShapeOpsMath.reach($0, base: reach, time: time) } ?? reach
        }
        if let ops = layer.shapeOps, !ops.isEmpty, case .shape = layer.content, let path = shapePath(layer, time: time) {
            let b = path.bounds
            let sw = layer.stroke.enabled ? layer.stroke.width.value(at: time) / 2 : 0
            let base = Vec2(max(abs(b.min.x), abs(b.max.x)) + sw, max(abs(b.min.y), abs(b.max.y)) + sw)
            return ops.repeater.map { ShapeOpsMath.reach($0, base: base, time: time) } ?? base
        }
        if case .shape(.path) = layer.content, let path = layer.path?.value(at: time) {
            let b = path.bounds
            let sw = layer.stroke.enabled ? layer.stroke.width.value(at: time) / 2 : 0
            return Vec2(max(abs(b.min.x), abs(b.max.x)) + sw, max(abs(b.min.y), abs(b.max.y)) + sw)
        }
        if case .text = layer.content, let b = textBounds(layer, time: time) {
            return Vec2(max(abs(Double(b.minX)), abs(Double(b.maxX))), max(abs(Double(b.minY)), abs(Double(b.maxY))))
        }
        let s = layer.size.value(at: time)
        return Vec2(abs(s.x) / 2, abs(s.y) / 2)
    }

    // MARK: Compositing

    /// SceneKit derives horizontal FOV from the target aspect. Cap both axes by
    /// the same ratio, including when rendering individual shutter samples.
    static func sceneTarget(width: Int, height: Int) -> (Int, Int) {
        let ratio = 2048.0 / Double(max(2048, width, height))
        return (max(1, Int((Double(width) * ratio).rounded())),
                max(1, Int((Double(height) * ratio).rounded())))
    }

    private func compositeScene(_ source: MTLTexture, layer: Layer, camera: CameraState, time: Double,
                                renderScale: Double, opacity: Double, comp: MTLTexture, pool: TexturePool,
                                cb: MTLCommandBuffer, project: Project, mediaURL: (String) -> URL) {
        var picture = source
        let unit = renderScale * Double(source.height) / Double(comp.height)
        for e in layer.effects where e.isEnabled {
            guard let d = EffectRegistry.definition(e.typeID), !d.isTransformEffect, case .pixels(let run) = d.stage else { continue }
            var context = EffectContext(gpu: fx, cb: cb, input: picture, effect: e, time: time, unit: unit,
                                        pool: pool, backgroundFollowsArtwork: true)
            if e.typeID == ImportedEffectRenderers.setMatteID {
                assignSourceMatte(&context, project: project, time: time, mediaURL: mediaURL)
            } else if e.typeID == LandmarkMorph.id {
                guard currentDepth < 8, context.num("progress") > 0,
                      let destination = LandmarkMorph.destination(e, source: layer, project: project, time: time) else { continue }
                context.cleanMorphText = layer.text != nil || destination.text != nil
                // The scene has already been projected. Both endpoints must use the same
                // camera, resolution and screen coordinates, even for a hidden flat layer.
                context.reference = fullLayer(destination, project: project, time: time, renderScale: unit,
                                              comp: source, cb: cb, pool: pool, mediaURL: mediaURL)
            } else if EffectRegistry.guideEffectIDs.contains(e.typeID), currentDepth < 8,
                      let rid = e.text?["layer"].flatMap(UUID.init(uuidString:)), rid != layer.id,
                      let ref = project.layers.first(where: { $0.id == rid }) {
                context.reference = fullLayer(ref, project: project, time: time, renderScale: unit,
                                              comp: source, cb: cb, pool: pool, mediaURL: mediaURL)
            }
            picture = run(context)
        }
        // Masks cut the surface like any layer: they live in the layer's own plane.
        let modelMasks = layer.masks.filter { $0.mode != .none && !$0.effectsOnly }
        if !modelMasks.isEmpty {
            let cut = pool.acquire(width: picture.width, height: picture.height)
            fx.run("fxCopy", cb, textures: [picture, cut], grid: cut)
            let M = Self.placementMatrix(layer, camera: camera, time: time, renderScale: renderScale)
            // Mask paths are drawn with an affine map: scale the projection so the layer's center sits at depth 1 (exact head-on, close when turned).
            let w0 = max(1e-6, (M * SIMD3(0, 0, 1)).z)
            let scaleToPicture = simd_double3x3(diagonal: SIMD3(Double(picture.width) / Double(comp.width), Double(picture.height) / Double(comp.height), 1))
            PathGPU.shared?.applyMasks(cb: cb, layer: cut, masks: modelMasks, time: time, matrix: scaleToPicture * (M * (1 / w0)), aa: 1, pool: pool)
            picture = cut
        }
        // Camera depth of field: the surface blurs by how far it is from the focus distance.
        let sigma = Self.dofSigma(layer, camera: camera, time: time) * unit
        if sigma > 0.5, let blur = EffectRegistry.definition("ae.gaussianBlur"), case .pixels(let run) = blur.stage {
            let e = EffectInstance(typeID: "ae.gaussianBlur", params: ["blurriness": .number(Animated(sigma))])
            picture = run(EffectContext(gpu: fx, cb: cb, input: picture, effect: e, time: time, unit: 1,
                                        pool: pool, backgroundFollowsArtwork: true))
        }
        let whole = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(Double(comp.width) / 2, Double(comp.height) / 2, 1)))
        drawQuad(cb: cb, target: comp, matrix: whole, halfSize: Vec2(Double(comp.width) / 2, Double(comp.height) / 2), aa: 1, opacity: opacity,
                 layer: layer, time: time, source: .model(picture), premultipliedImage: true)
    }


    /// Preview encoding needs a larger stack and must leave the editor free to process input.
    static func submitPreview(_ operation: @escaping () -> Void) {
        previewStack.submit(operation)
    }

    func encodePreview(project: Project, time: Double, renderScale: Double, into comp: MTLTexture,
                       commandBuffer: MTLCommandBuffer, pool: TexturePool, mediaURL: @escaping (String) -> URL) {
        Self.previewStack.run {
            self.encode(project: project, time: time, renderScale: renderScale, into: comp,
                        commandBuffer: commandBuffer, pool: pool, mediaURL: mediaURL)
        }
    }

    /// Encodes the full composition at `time` into `comp` (size = project size * renderScale).
    /// `pool` supplies scratch textures; the caller recycles it once the command buffer has finished
    /// (or rotates pools for in-flight frames).
    func encode(project rawProject: Project, time: Double, renderScale: Double, into comp: MTLTexture,
                commandBuffer cb: MTLCommandBuffer, pool: TexturePool, mediaURL: (String) -> URL, smoothingPrepared: Bool = false, previewSamples: Int? = nil) {
        // Preview, preset thumbnails, and export share this renderer. Protect per-frame state and
        // restore it after recursive group/precomp renders as well as after top-level renders.
        encodeLock.lock()
        let savedLibrary = precompLibrary, savedPool = currentPool, savedDepth = currentDepth, savedBeats = textBeats
        let savedBins = aeBins
        let savedCasters = shadowCasters, savedParts = groupParts, savedCameras = groupCameras
        let savedGroupSource = groupSource
        let savedPreviewSamples = previewBlurSampleCap
        if let previewSamples { previewBlurSampleCap = previewSamples }
        defer {
            previewBlurSampleCap = savedPreviewSamples
            precompLibrary = savedLibrary; currentPool = savedPool; currentDepth = savedDepth; textBeats = savedBeats
            aeBins = savedBins
            shadowCasters = savedCasters; groupParts = savedParts; groupCameras = savedCameras
            groupSource = savedGroupSource
            encodeLock.unlock()
        }
        func scopedProject(at sampleTime: Double) -> Project {
            smoothingPrepared ? rawProject : SmoothScene.applying(to: rawProject, at: sampleTime)
        }
        let scoped = scopedProject(at: time)
        groupSource = scoped
        let resolved = ExpressionResolver.resolve(scoped, time: time)
        // Echo needs parenting baked over time (costly); everything else bakes just this frame.
        let hasEcho = resolved.layers.contains { ($0.timeFX?.echoCount ?? 0) > 0 }
        let project = hasEcho ? Self.expandEchoes(Self.resolveParentingAnimated(resolved),meshSource: rawProject,time: time) : Self.resolveParenting(resolved, time: time, meshSource: rawProject)
        // Share the camera and first matching layer indices across every layer
        // sampled at the same shutter time, including duplicate source IDs.
        typealias ShutterFrame = (project: Project, camera: CameraState, indices: [UUID: Int])
        var shutterProjects: [Double: ShutterFrame] = [:]
        func samplePlacement(_ layer: Layer, at sampleTime: Double) -> simd_double3x3 {
            let sample: ShutterFrame
            if let cached = shutterProjects[sampleTime] { sample = cached }
            else {
                let pose = Self.resolveParenting(ExpressionResolver.resolve(scopedProject(at: sampleTime), time: sampleTime), time: sampleTime)
                var indices: [UUID: Int] = [:]
                indices.reserveCapacity(pose.layers.count)
                for i in pose.layers.indices where indices[pose.layers[i].id] == nil { indices[pose.layers[i].id] = i }
                sample = (pose, Self.activeCamera(pose, time: sampleTime), indices)
                shutterProjects[sampleTime] = sample
            }
            let sampledLayer = sample.indices[layer.id].map { sample.project.layers[$0] } ?? layer
            return Self.placementMatrix(sampledLayer, camera: sample.camera, time: sampleTime, renderScale: renderScale)
        }
        precompLibrary = project.precomps.isEmpty ? precompLibrary : project.precomps
        currentPool = pool
        textBeats = project.markers + (project.detectedBeatTimes ?? [])
        currentDepth = project.precompDepth ?? 0
        var bg = project.background.simd
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(clearPSO)
            enc.setTexture(comp, index: 0)
            enc.setBytes(&bg, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            dispatch(enc, pso: clearPSO, width: comp.width, height: comp.height)
            enc.endEncoding()
        }

        // Bottom-up, with runs of 3D layers depth-sorted through the active camera (AE behaviour).
        let camera = Self.activeCamera(project, time: time)
        let lights = Self.lightsGPU(project, time: time)
        let anySolo = project.layers.contains { $0.isSolo }
        // Layers used as a track matte by the layer below them don't draw themselves.
        var matteSources: [UUID: Layer] = [:], hiddenMattes = Set<UUID>()
        // Containers are one editing/render row. Their hidden descendants must not break adjacency between a
        // group/precomp and the layer above or below it.
        let matteRows: [Layer] = project.layers.contains { $0.trackMatte != .none || $0.clipToBelow }
            ? project.timelineLayers : []
        let linkedMattes = matteRows.contains { $0.matteSourceID != nil }
            ? Dictionary(matteRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            : [:]
        for (i, l) in matteRows.enumerated() where l.trackMatte != .none {
            let source: Layer?
            if let id = l.matteSourceID { source = linkedMattes[id] }
            else { source = i > 0 ? matteRows[i - 1] : nil }
            guard let m = source, m.id != l.id else { continue }
            // Only layers that draw pixels can be mattes (a camera / light / audio above means "no matte").
            if m.content == .camera || m.content == .light || m.isAudioOnly { continue }
            matteSources[l.id] = m
            if l.matteSourceID == nil { hiddenMattes.insert(m.id) }
        }
        // Clipping masks: the layer below cuts this one out and keeps drawing itself.
        for (i, l) in matteRows.enumerated() where l.clipToBelow && l.trackMatte == .none && i + 1 < matteRows.count {
            let m = matteRows[i + 1]
            if m.content == .camera || m.content == .light || m.isAudioOnly { continue }
            matteSources[l.id] = m
        }
        // Group parts render inside their group (so the group's mask / effects / transform hit them all at once).
        let groupIDs = Set(project.layers.filter { $0.isGroup }.map(\.id))
        var parts: [UUID: [Layer]] = [:]
        for l in project.layers { if let g = l.groupID, groupIDs.contains(g) { parts[g, default: []].append(l) } }
        groupParts = parts
        groupCameras = project.layers.filter { $0.content == .camera }
        let active = project.layers.filter { l in
            if let g = l.groupID, groupIDs.contains(g) { return false }
            return l.isActive(at: time) && !hiddenMattes.contains(l.id) && (!anySolo || l.isSolo || l.content == .camera)
        }
        aeBins = project.importedFormat == .afterEffects ? Self.compositionBins(active, time: time) : nil
        let spatialSources = SpatialDraw.sources(in: active, time: time)
        prepareShadowCasters(project: project, time: time, lights: lights, spatialSources: spatialSources,
                             cb: cb, pool: pool, mediaURL: mediaURL)
        let globalTime = time
        let ordered: [Layer]
        if let bins = aeBins {
            ordered = Self.drawOrderAE(active, camera: camera, time: time, bins: bins)
        } else {
            ordered = Self.drawOrder(active, camera: camera, time: time)
        }
        let queue = SpatialDraw.queue(ordered, sources: spatialSources, camera: camera, time: time,
                                      renderScale: renderScale, bins: aeBins)
        let arrayScope = pool.beginEncodingScope()
        var plates: [Int: SpatialPlate] = [:]
        for index in 0..<(queue?.count ?? ordered.count) {
            let entry = queue?[index]
            let sourceIndex = entry?.source ?? index
            let layer = SpatialDraw.placed(ordered[sourceIndex], pose: entry?.pose)
            let repeated = entry?.pose != nil
            let scratchScope = pool.beginEncodingScope()
            defer {
                if repeated {
                    if entry?.finalUse == true { plates[sourceIndex] = nil }
                    // A different scene layer may be between two instances.
                    // Keep only their unlit plates across the depth-sorted draws.
                    if plates.isEmpty {
                        pool.endEncodingScope(arrayScope)
                    } else {
                        pool.recycleScratch(since: arrayScope) { t in plates.values.contains { $0.texture === t } }
                    }
                } else if !plates.isEmpty {
                    // Reuse the same intermediates when an ordinary layer
                    // separates two cards in the current command buffer.
                    pool.recycleScratch(since: scratchScope) { _ in false }
                } else {
                    pool.endEncodingScope(scratchScope)
                }
            }
            // Posterize time / freeze frame evaluate this layer at its own clock.
            let time = layer.timeFX?.localTime(globalTime) ?? globalTime
            if case .audio = layer.content { continue }
            if case .camera = layer.content { continue }
            if case .light = layer.content { continue }
            if !layer.is3D && camera.projects2DDepth && layer.transform.positionZ.value(at: time) - camera.world.columns.3.z <= max(1, abs(camera.zoom) * 0.01) { continue }
            let opacity = layer.transform.opacity.value(at: time) / 100
            if layer.maskBelow != .none, !layer.isNull, layer.content != .adjustment {
                // Render coverage without its stack operation, then multiply the entire
                // premultiplied backdrop. Pixels outside the shape must be included.
                guard currentDepth < 8 else { continue }
                var stencil = layer
                stencil.blendMode = .normal
                let coverage = fullLayer(stencil, project: project, time: globalTime, renderScale: renderScale,
                                         comp: comp, cb: cb, pool: pool, mediaURL: mediaURL)
                let backdrop = pool.acquire(width: comp.width, height: comp.height)
                fx.run("fxCopy", cb, textures: [comp, backdrop], grid: backdrop)
                var parameters = EffectParams()
                parameters.i.x = 6
                switch layer.maskBelow {
                case .alphaInverted: parameters.i.y = 1
                case .luma: parameters.i.y = 2
                case .lumaInverted: parameters.i.y = 3
                default: parameters.i.y = 0
                }
                fx.run("fxGlow4", cb, textures: [backdrop, comp, coverage], params: parameters, grid: comp)
                continue
            }
            if opacity <= 0 { continue }
            if layer.content != .adjustment,
               layer.effects.contains(where: MotionTrail.isVisible),
               let original = scoped.layers.first(where: { $0.id == layer.id }) {
                for effect in layer.effects where MotionTrail.isVisible(effect) {
                    MotionTrail.encode(effect, layer: original, project: scoped, camera: camera,
                                       time: globalTime, scale: renderScale, opacity: opacity,
                                       target: comp, buffer: cb, pipeline: motionTrailPSO)
                }
            }
            if layer.isNull { continue }
            if layer.boneMesh != nil,project.blurs(layer, at: time),
               encodeSkinnedShutter(layer,project: project,time: time,renderScale: renderScale,comp: comp,cb: cb,pool: pool,mediaURL: mediaURL) { continue }
            if layer.effects.contains(where: { $0.isEnabled && $0.typeID == "awi18.displacementMap" && $0.choice("target") == 1 }) {
                encodeBackdropDisplacement(layer, matte: matteSources[layer.id], project: project, time: time, renderScale: renderScale,
                                           opacity: opacity, comp: comp, cb: cb, pool: pool, mediaURL: mediaURL)
                continue
            }
            if let matte = matteSources[layer.id], layer.content == .adjustment {
                guard layer.effects.contains(where: { $0.isEnabled }) else { continue }
                encodeMattedAdjustment(layer, matte: matte, project: project, time: time, renderScale: renderScale,
                                       opacity: opacity, comp: comp, cb: cb, pool: pool, mediaURL: mediaURL)
                continue
            }
            if let matte = matteSources[layer.id] {
                encodeMatted(layer, matte: matte, project: project, time: time, renderScale: renderScale, comp: comp, cb: cb, pool: pool, mediaURL: mediaURL)
                continue
            }
            let pixelFX = layer.effects.filter { e in
                guard e.isEnabled, let d = EffectRegistry.definition(e.typeID) else { return false }
                if d.id == "awi14.elasticBounce", e.choice("response") != 0,
                   EffectRegistry.impactWindow14(e, at: time) == nil { return false }
                return d.isPixelEffect && !ImportedEffectRenderers.isNeutralWarp(e)
            }

            if case .adjustment = layer.content {
                guard layer.effects.contains(where: { $0.isEnabled }) else { continue }
                encodeAdjustment(layer, project: project, mediaURL: mediaURL, effects: layer.effects.filter(\.isEnabled), time: time, renderScale: renderScale, opacity: opacity,
                                 comp: comp, cb: cb, pool: pool,
                                 shutter: project.blurs(layer, at: time) ? project.shutterAngle / 360 / max(project.fps, 1) : 0,
                                 sampleCount: min(project.blurSamples, effectiveBlurSampleCap ?? project.blurSamples))
                continue
            }

            // A 3D model is an object in the scene: it renders through the scene camera over the whole frame.
            if layer.content == .model, layer.is3D, let options = layer.model3D {
                let placement = Self.modelPlacement(layer, project: project, camera: camera, time: time)
                let (mw, mh) = Self.sceneTarget(width: comp.width, height: comp.height)
                var blurred: MTLTexture?
                if project.blurs(layer, at: time) {
                    // Each sample renders the model where it is at that moment of the shutter (camera included).
                    let open = project.shutterOpen
                    let n = max(2, min(effectiveBlurSampleCap.map { min($0, 8) } ?? 8, project.blurSamples))
                    let shots: [MTLTexture] = (0..<n).compactMap { k in
                        let t = time + open.start + open.length * Double(k) / Double(n - 1)
                        let sample = Self.resolveParenting(ExpressionResolver.resolve(scopedProject(at: t), time: t), time: t)
                        let at = sample.layers.first { $0.id == layer.id } ?? layer
                        let p = Self.modelPlacement(at, project: sample, camera: Self.activeCamera(sample, time: t), time: t)
                        return ModelRenderer.shared?.render(options, time: t, width: mw, height: mh, cb: cb, pool: pool, placement: p, mediaURL: mediaURL)
                    }
                    if shots.count == n {
                        let whole = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(Double(mw) / 2, Double(mh) / 2, 1)))
                        blurred = shutterAverage(n, comp: shots[0], pool: pool, cb: cb) { k, target in
                            drawQuad(cb: cb, target: target, matrix: whole, halfSize: Vec2(Double(mw) / 2, Double(mh) / 2), aa: 1, opacity: 1,
                                     layer: layer, time: time, source: .model(shots[k]), premultipliedImage: true, blendOverride: .normal)
                        }
                    }
                }
                if let picture = blurred ?? ModelRenderer.shared?.render(options, time: time, width: mw, height: mh, cb: cb,
                                                              pool: pool, placement: placement, mediaURL: mediaURL) {
                    compositeScene(picture, layer: layer, camera: camera, time: time, renderScale: renderScale,
                                   opacity: opacity, comp: comp, pool: pool, cb: cb, project: project, mediaURL: mediaURL)
                }
                continue
            }

            // Real 3D text (Text Studio 3D tab): extruded, bevelled letters through the scene camera; the letter
            // animators drive each letter's real 3D transform.
            if case .text = layer.content, let options3D = layer.text?.text3D, let text3D = Text3DRenderer.shared {
                let (mw, mh) = Self.sceneTarget(width: comp.width, height: comp.height)
                let shotSize = CGSize(width: mw, height: mh)
                var blurred: MTLTexture?
                if project.blurs(layer, at: time) {
                    let open = project.shutterOpen
                    let n = max(2, min(effectiveBlurSampleCap.map { min($0, 8) } ?? 8, project.blurSamples))
                    let shots: [MTLTexture] = (0..<n).compactMap { k in
                        let t = time + open.start + open.length * Double(k) / Double(n - 1)
                        let sample = Self.resolveParenting(ExpressionResolver.resolve(scopedProject(at: t), time: t), time: t)
                        let at = sample.layers.first { $0.id == layer.id } ?? layer
                        let p = Self.modelPlacement(at, project: sample, camera: Self.activeCamera(sample, time: t), time: t)
                        return text3D.render(glyphs: Self.text3DGlyphs(at, time: t, beats: textBeats), options: at.text?.text3D ?? options3D,
                                             time: t, placement: p, size: shotSize, pool: pool)
                    }
                    if shots.count == n {
                        let whole = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(Double(mw) / 2, Double(mh) / 2, 1)))
                        blurred = shutterAverage(n, comp: shots[0], pool: pool, cb: cb) { k, target in
                            drawQuad(cb: cb, target: target, matrix: whole, halfSize: Vec2(Double(mw) / 2, Double(mh) / 2), aa: 1, opacity: 1,
                                     layer: layer, time: time, source: .model(shots[k]), premultipliedImage: true, blendOverride: .normal)
                        }
                    }
                }
                let placement = Self.modelPlacement(layer, project: project, camera: camera, time: time)
                if let picture = blurred ?? text3D.render(glyphs: Self.text3DGlyphs(layer, time: time, beats: textBeats), options: options3D,
                                                         time: time, placement: placement, size: shotSize, pool: pool) {
                    compositeScene(picture, layer: layer, camera: camera, time: time, renderScale: renderScale,
                                   opacity: opacity, comp: comp, pool: pool, cb: cb, project: project, mediaURL: mediaURL)
                }
                continue
            }

            let M = Self.placementMatrix(layer, camera: camera, time: time, renderScale: renderScale)
            if abs(M.determinant) < 1e-12 || !(0..<3).allSatisfy({ column in (0..<3).allSatisfy { M[column][$0].isFinite } }) { continue }
            let hs = Self.layerHalfSize(layer, time: time)
            guard hs.x.isFinite, hs.y.isFinite else { continue }
            // Text: the buffer and motion-blur checks cover the animated letters (+ stroke / glow / shadow / letter
            // effect room), so nothing clips. `hs` stays the layout size (effects measure the layer by it).
            // Direct text draws do not use expanded bounds. Avoid doing a second
            // glyph animation/layout pass just to discard its result.
            lazy var reach: Vec2 = {
                guard case .text = layer.content,
                      let rb = Self.textRenderBounds(layer, time: time, beats: self.textBeats) else { return hs }
                let rx = max(abs(Double(rb.minX)), abs(Double(rb.maxX))), ry = max(abs(Double(rb.minY)), abs(Double(rb.maxY)))
                return rx.isFinite && ry.isFinite ? Vec2(max(hs.x, rx), max(hs.y, ry)) : hs
            }()
            // A 3D layer behind (or touching) the camera isn't drawn, like AE: projecting it would explode its bounds.
            if layer.is3D {
                let near = 1.0
                let behind = [(-hs.x, -hs.y), (hs.x, -hs.y), (hs.x, hs.y), (-hs.x, hs.y)].contains { c in
                    (M * SIMD3(c.0, c.1, 1)).z <= near * 1e-3
                }
                if behind { continue }
            }
            let pxPerLocal = Self.pixelsPerLocal(M, at: layer.transform.anchor.value(at: time))
            let dof = Self.dofSigma(layer, camera: camera, time: time) * renderScale

            // Text on path uses the first mask as its path (AE), so that mask doesn't cut the text.
            let pathMaskID = layer.textGuideMask?.id
            let masks = layer.masks.filter { $0.mode != .none && !$0.effectsOnly && $0.id != pathMaskID }
            let effectMasks = layer.masks.filter { $0.mode != .none && $0.effectsOnly }
            let extrude = layer.is3D && layer.content != .model ? max(0, layer.extrude.value(at: time)) : 0
            // Motion blur: placements across the shutter interval (empty when the layer doesn't move).
            var blurMatrices: [simd_double3x3] = []
            let explicitBlur = project.blurs(layer, at: time)
            let autoSmooth = project.smoothMotion && layer.effects.contains {
                $0.isEnabled && ($0.sceneSmoothing == 0 || project.smoothMotionStore == true)
                    && (EffectRegistry.definition($0.typeID)?.isTransformEffect ?? false)
            }
            if !repeated && (explicitBlur || autoSmooth) && extrude <= 0.5 {
                let shutter = project.shutterAngle / 360 / max(project.fps, 1)
                // Automatic smoothing stays centered; real motion blur follows the shutter phase.
                let open = explicitBlur ? project.shutterOpen.start : -shutter / 2
                func corner(_ m: simd_double3x3, _ x: Double, _ y: Double) -> SIMD2<Double> {
                    let p = m * SIMD3(x, y, 1); return SIMD2(p.x, p.y) / max(p.z, 1e-6)
                }
                // Adaptive: as many samples as the motion needs (≈1 per 1.5 px of travel), capped by the quality setting.
                // Detect the path through the shutter, not just its endpoints: a full spin or
                // out-and-back move can have identical start/end placements and still need blur.
                let probes = (0...4).map { samplePlacement(layer, at: time + open + Double($0) / 4 * shutter) }
                let extent = reach
                let travel = [(-extent.x, -extent.y), (extent.x, extent.y), (extent.x, -extent.y), (-extent.x, extent.y)].map { c in
                    (1..<probes.count).reduce(0.0) { distance, k in
                        distance + simd_length(corner(probes[k], c.0, c.1) - corner(probes[k - 1], c.0, c.1))
                    }
                }.max() ?? 0
                if travel.isFinite, travel > 0.5 {
                    let cap = effectiveBlurSampleCap.map { min($0, project.blurSamples) } ?? project.blurSamples
                    // Legacy automatic shake blur is a preview aid. Keep its work bounded on large exports.
                    let budget = explicitBlur ? cap : min(cap, max(4, 17_000_000 / max(1, comp.width * comp.height)))
                    let n = max(2, min(budget, Int(min(Double(max(2, budget)), (travel / 1.5).rounded(.up))) + 1))
                    blurMatrices = (0..<n).map { k in
                        samplePlacement(layer, at: time + open + Double(k) / Double(n - 1) * shutter)
                    }
                }
            }
            let useRelight = layer.activeRelight != nil
            let layerLights = useRelight ? Self.relightLights(for: layer, scene: lights, time: time) : lights
            let lit = (useRelight || layer.receivesLight) && !layerLights.isEmpty && layer.content != .model && layer.text?.text3D == nil
            let inspectRelight = layer.activeRelight?.preview != nil
            let compositeFrame = layer.text?.style?.frame?.isEnabled == true && (opacity < 1 || layer.blendMode != .normal)
            if repeated, let tile = plates[sourceIndex] {
                guard SpatialDraw.intersects(M, extent: tile.extent, aa: 1 / pxPerLocal,
                                             width: comp.width, height: comp.height) else { continue }
                drawSpatialPlate(tile, layer: layer, matrix: M, halfSize: hs, opacity: opacity, pxPerLocal: pxPerLocal,
                                 dof: dof, camera: camera, lights: lit ? lights : [], time: time,
                                 target: comp, cb: cb, pool: pool, mediaURL: mediaURL)
                continue
            }
            let needsLocal = repeated || inspectRelight || compositeFrame || layer.boneMesh != nil || !pixelFX.isEmpty || !masks.isEmpty || layer.cutout != nil || dof > 0.5 || extrude > 0.5 || !blurMatrices.isEmpty || lit
            if !needsLocal, let path = Self.shapePath(layer, time: time) {
                drawShapePath(cb: cb, target: comp, matrix: M, layer: layer, path: path, time: time,
                              opacity: opacity, blend: layer.blendMode, aa: 1 / pxPerLocal)
                continue
            }
            if !needsLocal, case .text = layer.content {
                drawText(cb: cb, target: comp, matrix: M, density: pxPerLocal, layer: layer, time: time,
                         opacity: opacity, blend: layer.blendMode)
                continue
            }
            if !needsLocal {
                guard let source = sourceTexture(layer, sourceTime: layer.sourceTime(at: time), time: time, density: pxPerLocal, cb: cb, mediaURL: mediaURL) else { continue }
                drawQuad(cb: cb, target: comp, matrix: M, halfSize: hs, aa: 1 / pxPerLocal, opacity: opacity,
                         layer: layer, time: time, source: source, premultipliedImage: false)
                continue
            }

            // Effects path: render the layer in its own (local, unrotated) buffer, run the stack, then place it.
            var rawMargin = pixelFX.reduce(0.0) { acc, e in
                guard let definition = EffectRegistry.definition(e.typeID),
                      definition.id != "ae.motionTile" || e.bool("manualOutput") else { return acc }
                return acc + (definition.expandedMargin?(e, time, hs * 2) ?? definition.margin(e, time))
            }
                + (repeated ? 0 : (dof > 0.5 ? dof * 3 / max(pxPerLocal, 1e-4) : 0))
            if repeated, camera.options?.depthOfField == true {
                rawMargin += 24 / max(0.05, entry?.density ?? pxPerLocal)
            }
            if pixelFX.contains(where: { EffectRegistry.definition($0.typeID)?.id == "ae.motionTile" && !$0.bool("manualOutput") }) {
                let width = Double(project.width) * renderScale, height = Double(project.height) * renderScale
                let corners = [SIMD3(0.0, 0, 1), SIMD3(width, 0, 1), SIMD3(0.0, height, 1), SIMD3(width, height, 1)]
                let padding = max(2, 2 / max(0.05, pxPerLocal))
                // Every shutter pose needs coverage, especially where shake moves away from the center frame.
                for placement in [M] + blurMatrices {
                    let inverse = placement.inverse
                    for corner in corners {
                        let local = inverse * corner
                        guard abs(local.z) > 1e-8 else { continue }
                        let x = abs(local.x / local.z), y = abs(local.y / local.z)
                        if x.isFinite && y.isFinite { rawMargin = max(rawMargin, x - hs.x + padding, y - hs.y + padding) }
                    }
                }
            }
            if let mesh = layer.boneMesh, let matrices = mesh.frameMatrices {
                let bounds = mesh.reach(matrices: matrices)
                rawMargin += max(0,bounds.x-hs.x,bounds.y-hs.y)
            }
            // Glow / shadow room beyond what the screen can show is never seen: cap it to the comp size.
            let marginScale = repeated ? (entry?.density ?? pxPerLocal) : pxPerLocal
            let compReach = Double(max(project.width, project.height)) / max(marginScale, 1e-4)
            // Glow room past half a screen is never visible and only costs memory (big glows crashed phones).
            let hasExpandedOutput = layer.boneMesh != nil || pixelFX.contains { EffectRegistry.definition($0.typeID)?.expandedMargin != nil }
            let marginLimit = hasExpandedOutput ? 20000 : compReach * 0.5
            let margin = rawMargin.isFinite ? min(max(0, rawMargin), 20000, marginLimit) : 0
            guard hs.x.isFinite, hs.y.isFinite, pxPerLocal.isFinite else { continue }
            let ext = Vec2(min(max(reach.x, 0.5), 1e6) + margin, min(max(reach.y, 0.5), 1e6) + margin)
            if repeated && !SpatialDraw.intersects(M, extent: ext, aa: 1 / pxPerLocal,
                                                     width: comp.width, height: comp.height) { continue }
            var density = repeated ? (entry?.density ?? 1) : min(1.5, max(0.05, pxPerLocal))
            if let samples = previewBlurSampleCap, samples <= 6, !pixelFX.isEmpty {
                let tiles = pixelFX.contains {
                    $0.imported?.matchName == ImportedEffectRenderers.tilesSourceID ||
                    $0.typeID == "source.ae.v2.ADBE Tile"
                }
                density = Self.playbackDensity(density, extent: ext, width: comp.width, height: comp.height,
                    previewSamples: samples, tiles: tiles, imported: pixelFX.contains { $0.imported != nil })
            }
            if repeated && spatialSources.count > 1 {
                // Share a 48 MiB RGBA16F budget across active unlit plates.
                // Count by source, so interleaving order cannot pump resolution.
                let texels = 6_291_456.0 / Double(spatialSources.count)
                density = min(density, sqrt(texels / (4 * ext.x * ext.y)))
            }
            let maxSide = max(ext.x, ext.y) * 2 * density
            let sideLimit = Double(repeated ? SpatialRepeater.maximumSide : Self.maxLayerTexture)
            if maxSide > sideLimit { density *= sideLimit / maxSide }
            let tw = max(1, Int(ceil(ext.x * 2 * density))), th = max(1, Int(ceil(ext.y * 2 * density)))
            let local = pool.acquire(width: tw, height: th)
            fx.run("fxClear", cb, textures: [local], grid: local)
            // texture px -> layer local px
            let toLocal = simd_double3x3(columns: (SIMD3(1 / density, 0, 0), SIMD3(0, 1 / density, 0), SIMD3(-ext.x, -ext.y, 1)))
            if let path = Self.shapePath(layer, time: time) {
                drawShapePath(cb: cb, target: local, matrix: toLocal.inverse, layer: layer, path: path, time: time,
                              opacity: 1, blend: .normal, aa: 1 / density)
            } else if case .text = layer.content {
                drawText(cb: cb, target: local, matrix: toLocal.inverse, density: density, layer: layer, time: time,
                         opacity: 1, blend: .normal)
            } else {
                guard let source = sourceTexture(layer, sourceTime: layer.sourceTime(at: time), time: time, density: repeated ? density : pxPerLocal, cb: cb, mediaURL: mediaURL) else { continue }
                drawQuad(cb: cb, target: local, matrix: toLocal.inverse, halfSize: hs, aa: 1 / density, opacity: 1,
                         layer: layer, time: time, source: source, premultipliedImage: false, blendOverride: .normal)
            }

            // AE order: masks first, then effects.
            if !masks.isEmpty {
                PathGPU.shared?.applyMasks(cb: cb, layer: local, masks: masks, time: time, matrix: toLocal.inverse,
                                           aa: 1 / density, pool: pool)
            }
            if layer.cutout != nil {
                applyCutout(cb: cb, layer: local, layerModel: layer, sourceTime: layer.sourceTime(at: time),
                            matrix: toLocal.inverse, halfSize: hs, mediaURL: mediaURL)
            }
            var current = local
            // Shade the source before stylization and warps so the surface maps stay aligned.
            if useRelight && (lit || inspectRelight) {
                let shaded = pool.acquire(width: local.width, height: local.height)
                encodeLights(cb: cb, src: local, dst: shaded, layer: layer, time: time, camera: camera, lights: layerLights,
                             density: density, ext: ext, halfSize: hs, mediaURL: mediaURL)
                current = shaded
            }
            if let mesh = layer.boneMesh,let matrices = mesh.frameMatrices {
                let warped = pool.acquire(width: local.width,height: local.height)
                if BoneMeshGPU.encode(mesh,matrices: matrices,input: current,output: warped,unit: density,commandBuffer: cb,device: device) { current = warped }
            }
            let beforeEffects = current
            let backgroundFollowsArtwork: Bool
            switch layer.content {
            case .image, .video, .shape, .text, .precomp:
                backgroundFollowsArtwork = true
            default:
                backgroundFollowsArtwork = layer.isGroup || !masks.isEmpty || layer.cutout != nil
            }
            var backdrop: MTLTexture?
            var keySource: MTLTexture?
            let stackStart = pool.beginEncodingScope()
            for e in pixelFX {
                defer {
                    pool.recycleScratch(since: stackStart) { $0 === current || $0 === keySource || $0 === backdrop }
                }
                if let pass = layer.activeRelight?.preview, pass != .split { break }
                guard let def = EffectRegistry.definition(e.typeID), case .pixels(let run) = def.stage else { continue }
                var ctx = EffectContext(gpu: fx, cb: cb, input: current, effect: e, time: time, unit: density, pool: pool)
                ctx.trackKeySource(&keySource)
                ctx.layerPixels = SIMD2(hs.x * 2 * density, hs.y * 2 * density)
                ctx.layerPixelOrigin = SIMD2((ext.x - hs.x) * density, (ext.y - hs.y) * density)
                ctx.compositionPixels = SIMD2(Double(project.width) * density, Double(project.height) * density)
                ctx.backgroundFollowsArtwork = backgroundFollowsArtwork
                if ImportedEffectRenderers.backdropTypes.contains(e.typeID) {
                    if e.typeID.hasSuffix(".softglow") && ctx.num("outsideAlpha") <= 0 {
                        // The inner pass never reads a backdrop. Supply a valid
                        // binding without allocating a composition-sized copy.
                        ctx.reference = current
                    } else {
                        if backdrop == nil {
                            backdrop = mappedComposition(comp, placement: M, toLocal: toLocal,
                                size: (current.width, current.height), cb: cb, pool: pool, time: time)
                        }
                        ctx.reference = backdrop
                    }
                }
                if e.typeID == LandmarkMorph.id && (ctx.num("progress") <= 0 ||
                    LandmarkMorph.destination(e, source: layer, project: project, time: time) == nil) { continue }
                if e.typeID == LandmarkMorph.id { ctx.cleanMorphText = LandmarkMorph.usesText(e, source: layer, project: project, time: time) }
                if e.typeID == ImportedEffectRenderers.setMatteID {
                    assignSourceMatte(&ctx, project: project, time: time, mediaURL: mediaURL)
                } else if EffectRegistry.layerRefIDs.contains(e.typeID), let rid = e.text?["layer"].flatMap(UUID.init(uuidString:)),
                   let refLayer = project.layers.first(where: { $0.id == rid }), rid != layer.id {
                    ctx.reference = layerInBuffer(refLayer, project: project, time: time, renderScale: renderScale, comp: comp,
                                                  placement: M, toLocal: toLocal, size: (current.width, current.height),
                                                  cb: cb, pool: pool, mediaURL: mediaURL)
                } else if EffectRegistry.spriteRefIDs.contains(e.typeID), e.choice("sprite") == 6,
                          let rid = e.text?["layer"].flatMap(UUID.init(uuidString:)),
                          let refLayer = project.layers.first(where: { $0.id == rid }), rid != layer.id {
                    switch sourceTexture(refLayer, sourceTime: refLayer.sourceTime(at: time), time: time, density: 1, cb: cb, mediaURL: mediaURL) {
                    case .image(let t)?, .model(let t)?: ctx.reference = t
                    default: ctx.reference = whiteTexture
                    }
                }
                current = run(ctx)
            }
            // Effects-only masks: effects show inside them, the untouched layer everywhere else.
            if !effectMasks.isEmpty, current !== beforeEffects,
               var cov = PathGPU.shared?.coverage(cb: cb, width: current.width, height: current.height, masks: effectMasks, time: time,
                                                  matrix: toLocal.inverse, aa: 1 / density) {
                let mixed = pool.acquire(width: current.width, height: current.height)
                if let mesh = layer.boneMesh,let matrices = mesh.frameMatrices {
                    let warped = pool.acquire(width: cov.width,height: cov.height)
                    if BoneMeshGPU.encode(mesh,matrices: matrices,input: cov,output: warped,unit: density,commandBuffer: cb,device: device) { cov = warped }
                }
                fx.run("maskMix", cb, textures: [beforeEffects, mixed, current, cov], grid: mixed)
                current = mixed
            }
            if repeated {
                let tile = SpatialPlate(texture: current, extent: ext, density: density)
                if entry?.finalUse == false { plates[sourceIndex] = tile }
                drawSpatialPlate(tile, layer: layer, matrix: M, halfSize: hs, opacity: opacity, pxPerLocal: pxPerLocal,
                                 dof: dof, camera: camera, lights: lit ? lights : [], time: time,
                                 target: comp, cb: cb, pool: pool, mediaURL: mediaURL)
                continue
            }
            // 3D lights shade the layer per pixel (AE: 3D layers accept lights once the comp has any).
            if lit && !useRelight {
                let litTex = pool.acquire(width: current.width, height: current.height)
                encodeLights(cb: cb, src: current, dst: litTex, layer: layer, time: time, camera: camera, lights: lights,
                             density: density, ext: ext, halfSize: hs, mediaURL: mediaURL)
                current = litTex
            }
            // Depth of field (3D layers through a camera with DOF on).
            if dof > 0.5 {
                let ctx = EffectContext(gpu: fx, cb: cb, input: current, effect: EffectInstance(typeID: "dof", params: [:]),
                                        time: time, unit: density, pool: pool)
                current = fx.gaussian(ctx, input: current, sigma: dof * density / max(pxPerLocal, 1e-4))
            }

            // Place the processed buffer like an image layer covering `ext`.
            let compAA = 1 / pxPerLocal
            if !blurMatrices.isEmpty {
                // A true average of the layer over the shutter. Drawing the samples on top of each other at 1/n
                // opacity left a still layer only about 63% opaque, which is why blurred layers turned see-through.
                let acc = shutterAverage(blurMatrices.count, comp: comp, pool: pool, cb: cb) { k, target in
                    drawQuad(cb: cb, target: target, matrix: blurMatrices[k], halfSize: ext, aa: compAA, opacity: 1,
                             layer: layer, time: time, source: .image(current), premultipliedImage: true, blendOverride: .normal)
                }
                let I = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(Double(comp.width) / 2, Double(comp.height) / 2, 1)))
                drawQuad(cb: cb, target: comp, matrix: I, halfSize: Vec2(Double(comp.width) / 2, Double(comp.height) / 2), aa: 0.5,
                         opacity: opacity, layer: layer, time: time, source: .image(acc), premultipliedImage: true)
                continue
            }
            if extrude > 0.5 {
                // Solid thickness: darker slices stacked along the layer normal, drawn far-to-near, caps on both ends.
                // Walls shade from lit (near the front face) to dark (near the back) so the depth reads like AE's extrude.
                func shade(_ ev: Double) -> MTLTexture {
                    let ctx = EffectContext(gpu: fx, cb: cb, input: current, effect: EffectInstance(typeID: "ae.exposure", params: ["exposure": .number(Animated(ev)), "offset": .number(Animated(0)), "gamma": .number(Animated(1))]),
                                            time: time, unit: density, pool: pool)
                    if let d = EffectRegistry.definition("ae.exposure"), case .pixels(let run) = d.stage { return run(ctx) }
                    return current
                }
                let sides = [shade(-0.7), shade(-1.15), shade(-1.6), shade(-2.1)]
                // One slice per ~0.8 px of on-screen wall depth (measured at the corners), so the side stays solid at any angle.
                let Mback = Self.layerHomography(layer, camera: camera, time: time, renderScale: renderScale, localZ: extrude)
                func proj(_ m: simd_double3x3, _ x: Double, _ y: Double) -> SIMD2<Double> {
                    let q = m * SIMD3(x, y, 1); return SIMD2(q.x, q.y) / max(q.z, 1e-6)
                }
                let span = [(-ext.x, -ext.y), (ext.x, -ext.y), (ext.x, ext.y), (-ext.x, ext.y), (0, 0)]
                    .map { c in simd_length(proj(Mback, c.0, c.1) - proj(M, c.0, c.1)) }.max() ?? 0
                let n = Extrude3D.wallSliceCount(span: span)
                // Which end is nearer comes from the projected depth (w) of the actual front and back faces, so the
                // draw order stays right at any rotation (the old z-offset test broke once the layer was turned).
                let wFront = (M * SIMD3(0, 0, 1)).z, wBack = (Mback * SIMD3(0, 0, 1)).z
                let backFarther = wBack > wFront
                let steps = Array(0...n)
                for k in (backFarther ? steps : steps.reversed()) {
                    let z = extrude * Double(n - k) / Double(n)
                    let Mk = Self.layerHomography(layer, camera: camera, time: time, renderScale: renderScale, localZ: z)
                    let cap = k == 0 || k == n
                    // k = 0 is the back face, k = n the front: darker walls toward the back.
                    let wall = sides[min(sides.count - 1, Int(Double(n - k) / Double(n + 1) * Double(sides.count)))]
                    drawQuad(cb: cb, target: comp, matrix: Mk, halfSize: ext, aa: compAA, opacity: opacity,
                             layer: layer, time: time, source: .image(cap ? (k == n ? current : sides.last!) : wall), premultipliedImage: true)
                }
                continue
            }
            drawQuad(cb: cb, target: comp, matrix: M, halfSize: ext, aa: compAA, opacity: opacity,
                     layer: layer, time: time, source: .image(current), premultipliedImage: true)
        }
        // Effects on the active camera apply to everything it sees (glitch, grade, glow on the camera = the whole shot).
        if let cam = project.layers.first(where: { $0.content == .camera && $0.isActive(at: globalTime) }) {
            let camFX = cam.effects.filter { e in
                guard e.isEnabled, let d = EffectRegistry.definition(e.typeID) else { return false }
                return d.isPixelEffect
            }
            if !camFX.isEmpty {
                let copy = pool.acquire(width: comp.width, height: comp.height)
                fx.run("fxCopy", cb, textures: [comp, copy], grid: copy)
                var current = copy
                var keySource: MTLTexture?
                for e in camFX {
                    guard let def = EffectRegistry.definition(e.typeID), case .pixels(let run) = def.stage else { continue }
                    var context = EffectContext(gpu: fx, cb: cb, input: current, effect: e, time: globalTime, unit: renderScale, pool: pool)
                    context.trackKeySource(&keySource)
                    if ImportedEffectRenderers.backdropTypes.contains(e.typeID) { context.reference = copy }
                    current = run(context)
                }
                fx.run("fxCopy", cb, textures: [current, comp], grid: comp)
            }
        }
    }

    private struct SpatialPlate {
        let texture: MTLTexture
        let extent: Vec2
        let density: Double
    }

    /// Lighting and focus depend on the individual pose. The source, masks,
    /// cutout, text and pixel stack are shared for this frame.
    private func drawSpatialPlate(_ tile: SpatialPlate, layer: Layer, matrix: simd_double3x3, halfSize: Vec2,
                                  opacity: Double, pxPerLocal: Double, dof: Double, camera: CameraState,
                                  lights: [LightGPU], time: Double, target: MTLTexture,
                                  cb: MTLCommandBuffer, pool: TexturePool, mediaURL: (String) -> URL) {
        var value = tile.texture
        if !lights.isEmpty {
            let shaded = pool.acquire(width: value.width, height: value.height)
            encodeLights(cb: cb, src: value, dst: shaded, layer: layer, time: time, camera: camera,
                         lights: lights, density: tile.density, ext: tile.extent, halfSize: halfSize, mediaURL: mediaURL)
            value = shaded
        }
        if dof > 0.5 {
            let sigma = min(8, dof * tile.density / max(pxPerLocal, 1e-4))
            let ctx = EffectContext(gpu: fx, cb: cb, input: value, effect: EffectInstance(typeID: "dof", params: [:]),
                                    time: time, unit: tile.density, pool: pool)
            value = fx.gaussian(ctx, input: value, sigma: sigma)
        }
        drawQuad(cb: cb, target: target, matrix: matrix, halfSize: tile.extent, aa: 1 / pxPerLocal, opacity: opacity,
                 layer: layer, time: time, source: .image(value), premultipliedImage: true)
    }

    enum Source { case shape, solid, image(MTLTexture), model(MTLTexture) }


    private func mappedGradient(_ gradient: ShapeGradient?, matrix: simd_double3x3, time: Double) -> ShapeGradient? {
        guard var g = gradient else { return nil }
        g.start = Animated(ShapeContentsRenderer.point(g.start.value(at: time), matrix))
        g.end = Animated(ShapeContentsRenderer.point(g.end.value(at: time), matrix))
        return g
    }

    private func drawShapePath(cb: MTLCommandBuffer, target: MTLTexture, matrix: simd_double3x3, layer: Layer, path: BezierPath,
                               time: Double, opacity: Double, blend: BlendMode, aa: Double) {
        if let contents = layer.shapeContents {
            let groupCopies = layer.shapeOps?.repeater.map { ShapeOpsMath.copies($0, time: time) } ?? [(matrix_identity_double3x3, 1.0)]
            for (copy, copyOpacity) in groupCopies.reversed() {
                for draw in ShapeContentsRenderer.evaluate(contents, time: time).reversed() {
                    let c = draw.style, st = c.stroke
                    let stroke = st.enabled ? (color: st.color.value(at: time), width: st.width.value(at: time),
                                              trim: (st.trimStart.value(at: time), st.trimEnd.value(at: time), st.trimOffset.value(at: time))) : nil
                    // Whole-layer operators run after path-local operators and transforms.
                    let useGroup = layer.shapeOps?.changesGeometry == true
                    let paths = useGroup ? draw.paths.map { ShapeOpsMath.apply(layer.shapeOps!, to: $0.mapped(draw.matrix), time: time) } : draw.paths
                    PathGPU.shared?.drawCompound(cb: cb, target: target,
                        matrix: matrix * copy * (useGroup ? matrix_identity_double3x3 : draw.matrix), paths: paths,
                        fill: c.fillOn ? c.fill.value(at: time) : nil, stroke: stroke,
                        opacity: opacity * copyOpacity * draw.opacity, blend: blend, aa: aa,
                        drawingEffects: layer.effects, time: time, taper: st.taperData?.profile(at: time), trimMode: c.trimMode,
                        fillGradient: c.fillOn ? mappedGradient(c.fillGradient, matrix: useGroup ? draw.matrix : matrix_identity_double3x3, time: time) : nil,
                        strokeGradient: mappedGradient(c.strokeGradient, matrix: useGroup ? draw.matrix : matrix_identity_double3x3, time: time))
                }
            }
            return
        }
        let st = layer.stroke
        let stroke = st.enabled ? (color: st.color.value(at: time), width: st.width.value(at: time),
                                   trim: (st.trimStart.value(at: time), st.trimEnd.value(at: time), st.trimOffset.value(at: time))) : nil
        let fill = layer.fill.value(at: time)
        if let rep = layer.shapeOps?.repeater {
            // Repeater: last copy drawn first so copy 1 sits on top (AE "Above").
            for (m, o) in ShapeOpsMath.copies(rep, time: time).reversed() where o > 0.001 {
                PathGPU.shared?.drawPath(cb: cb, target: target, matrix: matrix * m, path: path, fill: fill.a > 0 ? fill : nil,
                                         stroke: stroke, opacity: opacity * o, blend: blend, aa: aa, drawingEffects: layer.effects, time: time, taper: st.taperData?.profile(at: time))
            }
            return
        }
        PathGPU.shared?.drawPath(cb: cb, target: target, matrix: matrix, path: path, fill: fill.a > 0 ? fill : nil,
                                 stroke: stroke, opacity: opacity, blend: blend, aa: aa, drawingEffects: layer.effects, time: time, taper: st.taperData?.profile(at: time))
    }

    private func sourceTexture(_ layer: Layer, sourceTime: Double, time: Double, density: Double, cb: MTLCommandBuffer,
                               mediaURL: (String) -> URL) -> Source? {
        if layer.isGroup { return renderGroup(layer, time: time, density: density, cb: cb, mediaURL: mediaURL).map { .model($0) } }
        switch layer.content {
        case .shape: return .shape
        case .solid: return .solid
        case .image(let file, _, _):
            guard let original = imageTexture(url: mediaURL(file), sourceTime: sourceTime) else { return nil }
            return .image(prepareRelightSource(original, layer: layer, sourceTime: sourceTime, density: density, cb: cb, mediaURL: mediaURL))
        case .video(let file, _, _, _):
            let url = mediaURL(file)
            var blendedFrame: MTLTexture?
            if layer.usesFrameBlending, let pool = currentPool {
                // Between two source frames: blend them (smooth slow motion instead of repeated frames).
                let fps = VideoSources.shared.fps(url)
                let f = sourceTime * fps, a = f.rounded(.down), w = f - a
                if w > 0.03, w < 0.97,
                   let ta = VideoSources.shared.texture(url: url, time: (a + 0.5) / fps, device: device, channel: layer.id.hashValue),
                   let tb = VideoSources.shared.texture(url: url, time: (a + 1.5) / fps, device: device, channel: layer.id.hashValue) {
                    let out = pool.acquire(width: ta.width, height: ta.height)
                    var p = EffectParams()
                    p.a.x = Float(w)
                    fx.run("frameMix", cb, textures: [ta, out, tb], params: p, grid: out)
                    blendedFrame = out
                }
            }
            guard let frame = blendedFrame ?? VideoSources.shared.texture(url: url, time: sourceTime, device: device, channel: layer.id.hashValue) else { return nil }
            // Pixel Motion Blur: estimate how pixels moved since the previous frame, blur along it.
            if let amt = layer.timeFX?.pixelMotionBlur, amt > 0, let pool = currentPool {
                let fps = VideoSources.shared.fps(url)
                if let prev = VideoSources.shared.texture(url: url, time: max(0, sourceTime - 1 / fps), device: device, channel: layer.id.hashValue &+ 1), prev !== frame {
                    let fw = max(8, frame.width / 4), fh = max(8, frame.height / 4)
                    let flow = pool.acquire(width: fw, height: fh)
                    var p = EffectParams()
                    p.a.x = 6
                    fx.run("flowEstimate", cb, textures: [prev, flow, frame], params: p, grid: flow)
                    let out = pool.acquire(width: frame.width, height: frame.height)
                    var q = EffectParams()
                    q.a = SIMD4(Float(amt / 100), Float(layer.timeFX?.pixelBlurLimit ?? 0.15), Float(layer.timeFX?.pixelBlurSamples ?? 12), 1)
                    fx.run("flowBlur", cb, textures: [frame, out, flow], params: q, grid: out)
                    return .image(prepareRelightSource(out, layer: layer, sourceTime: sourceTime, density: density, cb: cb, mediaURL: mediaURL))
                }
            }
            return .image(prepareRelightSource(frame, layer: layer, sourceTime: sourceTime, density: density, cb: cb, mediaURL: mediaURL))
        case .model:
            guard let o = layer.model3D else { return nil }
            let size = layer.size.value(at: time)
            guard size.x.isFinite, size.y.isFinite, density.isFinite, size.x > 0, size.y > 0 else { return nil }
            let w = Int(min(2048, max(16, size.x * density))), h = Int(min(2048, max(16, size.y * density)))
            return ModelRenderer.shared?.render(o, time: time, width: w, height: h, cb: cb, pool: currentPool, mediaURL: mediaURL).map { .model($0) }
        case .precomp(let id):
            guard let tex = renderPrecomp(id, layer: layer, time: time, density: density, cb: cb, mediaURL: mediaURL) else { return nil }
            // Pixel Motion Blur on a pre-comp: blur everything inside along how it moved since the last frame
            // (pre-compose any group of layers to motion-blur all of it at once, like AE).
            if let amt = layer.timeFX?.pixelMotionBlur, amt > 0, let pool = currentPool,
               let prev = renderPrecomp(id, layer: layer, time: time - 1 / max(1, precompLibrary.first(where: { $0.id == id })?.fps ?? 30), density: density, cb: cb, mediaURL: mediaURL),
               prev.width == tex.width, prev.height == tex.height {
                let fw = max(8, tex.width / 4), fh = max(8, tex.height / 4)
                let flow = pool.acquire(width: fw, height: fh)
                var p = EffectParams()
                p.a.x = 6
                fx.run("flowEstimate", cb, textures: [prev, flow, tex], params: p, grid: flow)
                let out = pool.acquire(width: tex.width, height: tex.height)
                var q = EffectParams()
                q.a = SIMD4(Float(amt / 100), Float(layer.timeFX?.pixelBlurLimit ?? 0.15), Float(layer.timeFX?.pixelBlurSamples ?? 12), 0)
                fx.run("flowBlur", cb, textures: [tex, out, flow], params: q, grid: out)
                return .model(out)
            }
            return .model(tex)
        case .adjustment, .text, .audio, .camera, .light: return nil
        }
    }

    /// Full correlated shutter samples for weighted artwork. The mesh topology remains cached across shots.
    private func encodeSkinnedShutter(_ layer: Layer, project: Project, time: Double, renderScale: Double,
                                      comp: MTLTexture, cb: MTLCommandBuffer, pool: TexturePool,
                                      mediaURL: (String) -> URL) -> Bool {
        guard currentDepth < 7, Self.hasNestedRenderStackRoom(), let mesh = layer.boneMesh, mesh.previewWeightIndex == nil,
              var source = BoneMeshEvaluation.sampleProject(mesh, artworkID: layer.id),
              let owner = source.layers.firstIndex(where: { $0.id == layer.id }) else { return false }
        let shutter = project.shutterOpen
        guard shutter.length > 0 else { return false }
        let corners = [Vec2(-mesh.halfSize.x,-mesh.halfSize.y),Vec2(mesh.halfSize.x,-mesh.halfSize.y),
                       Vec2(mesh.halfSize.x,mesh.halfSize.y),Vec2(-mesh.halfSize.x,mesh.halfSize.y)]
        var previous: [Vec2] = [], distances: [Double] = []
        for probe in 0...4 {
            let t = time+shutter.start+shutter.length*Double(probe)/4
            let pose = Self.resolveParenting(ExpressionResolver.resolve(source,time: t),time: t)
            guard let art = pose.layers.first(where: { $0.id == layer.id }), let palette = art.boneMesh?.frameMatrices else { return false }
            let placement = Self.placementMatrix(art,camera: Self.activeCamera(pose,time: t),time: t,renderScale: renderScale)
            let points = palette.flatMap { matrix in corners.compactMap { LayerPlacement.projected(matrix.apply($0),by: placement) } }
            if probe == 0 { distances = Array(repeating: 0,count: points.count) }
            else if points.count == previous.count {
                for i in points.indices { distances[i] += hypot(points[i].x-previous[i].x,points[i].y-previous[i].y) }
            }
            previous = points
        }
        let travel = distances.max() ?? 0
        guard travel.isFinite, travel > 0.5 else { return false }
        let cap = max(2,min(project.blurSamples,effectiveBlurSampleCap ?? project.blurSamples))
        let count = max(2,min(cap,Int(min(Double(cap),ceil(travel/1.5)))+1))
        source.width = project.width; source.height = project.height
        source.background = RGBA(0,0,0,0); source.motionBlurEnabled = false; source.smoothMotion = false
        source.precompDepth = currentDepth+1
        // Retain all dependencies for parenting, expressions, references, mattes and lights. Only the owner draws.
        for i in source.layers.indices {
            source.layers[i].isSolo = false
            if i != owner {
                source.layers[i].trackMatte = .none; source.layers[i].clipToBelow = false
                if source.layers[i].content != .camera && source.layers[i].content != .light { source.layers[i].isVisible = false }
            }
        }
        source.layers[owner].groupID = nil; source.layers[owner].blendMode = .normal
        let average = shutterAverage(count,comp: comp,pool: pool,cb: cb) { k,target in
            let t = time+shutter.start+shutter.length*Double(k)/Double(count-1)
            encode(project: source,time: t,renderScale: renderScale,into: target,commandBuffer: cb,pool: pool,mediaURL: mediaURL)
        }
        let center = simd_double3x3(columns: (SIMD3(1,0,0),SIMD3(0,1,0),SIMD3(Double(comp.width)/2,Double(comp.height)/2,1)))
        drawQuad(cb: cb,target: comp,matrix: center,halfSize: Vec2(Double(comp.width)/2,Double(comp.height)/2),aa: 0.5,
                 opacity: 1,layer: layer,time: time,source: .image(average),premultipliedImage: true)
        return true
    }

    /// Averages `count` renders: each sample is drawn alone, then added at weight 1/count.
    func shutterAverage(_ count: Int, comp: MTLTexture, pool: TexturePool, cb: MTLCommandBuffer,
                        draw: (Int, MTLTexture) -> Void) -> MTLTexture {
        let acc = pool.acquire(width: comp.width, height: comp.height)
        fx.run("fxClear", cb, textures: [acc], grid: acc)
        let sample = pool.acquire(width: comp.width, height: comp.height)
        var p = EffectParams()
        p.a.x = Float(1 / Double(max(1, count)))
        for k in 0..<count {
            fx.run("fxClear", cb, textures: [sample], grid: sample)
            draw(k, sample)
            fx.run("fxAccumulate", cb, textures: [acc, sample], params: p, grid: acc)
        }
        return acc
    }

    /// Draws one layer quad into `target` with the drawLayer kernel. `matrix` maps layer-local px -> target px.
    func drawQuad(cb: MTLCommandBuffer, target: MTLTexture, matrix M: simd_double3x3, halfSize hs: Vec2, aa: Double,
                          opacity: Double, layer: Layer, time: Double, source: Source, premultipliedImage: Bool,
                          blendOverride: BlendMode? = nil) {
        let inv = M.inverse
        let m = 2 * aa
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for cx in [-hs.x - m, hs.x + m] {
            for cy in [-hs.y - m, hs.y + m] {
                let p = M * SIMD3(cx, cy, 1)
                // Corners behind the camera: fall back to the whole target.
                guard p.z > 1e-6 else { minX = 0; minY = 0; maxX = Double(target.width); maxY = Double(target.height); continue }
                minX = min(minX, p.x / p.z); maxX = max(maxX, p.x / p.z)
                minY = min(minY, p.y / p.z); maxY = max(maxY, p.y / p.z)
            }
        }
        let x0 = max(0, Int(floor(minX))), y0 = max(0, Int(floor(minY)))
        let x1 = min(target.width, Int(ceil(maxX))), y1 = min(target.height, Int(ceil(maxY)))
        if x1 <= x0 || y1 <= y0 { return }

        var contentKind: UInt32 = 0
        var shape: UInt32 = 0
        var tex: MTLTexture = dummy
        var color = layer.fill.value(at: time).simd
        // SceneKit renders premultiplied alpha.
        var premul = premultipliedImage
        switch source {
        case .shape: if case .shape(let k) = layer.content { shape = k.shaderIndex }
        case .solid: contentKind = 1
        case .image(let t): contentKind = 2; tex = t; color = SIMD4(1, 1, 1, 1)
        case .model(let t): contentKind = 2; tex = t; color = SIMD4(1, 1, 1, 1); premul = true
        }

        var params = LayerParams(
            invRow0: SIMD4(Float(inv[0][0]), Float(inv[1][0]), Float(inv[2][0]), 0),
            invRow1: SIMD4(Float(inv[0][1]), Float(inv[1][1]), Float(inv[2][1]), 0),
            invRow2: SIMD4(Float(inv[0][2]), Float(inv[1][2]), Float(inv[2][2]), 0),
            color: color,
            geom: SIMD4(Float(hs.x), Float(hs.y), Float(opacity), Float(layer.cornerRadius.value(at: time))),
            geom2: SIMD4(Float(layer.sides.value(at: time)), Float(layer.innerRatio.value(at: time)), Float(aa), premul ? 1 : 0),
            modes: SIMD4(shape, (blendOverride ?? layer.blendMode).shaderIndex, contentKind, 0),
            region: SIMD4(UInt32(x0), UInt32(y0), UInt32(x1 - x0), UInt32(y1 - y0))
        )
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(drawPSO)
        enc.setTexture(target, index: 0)
        enc.setTexture(tex, index: 1)
        enc.setBytes(&params, length: MemoryLayout<LayerParams>.stride, index: 0)
        dispatch(enc, pso: drawPSO, width: x1 - x0, height: y1 - y0)
        enc.endEncoding()
    }

    private func encodeAdjustment(_ layer: Layer, project: Project, mediaURL: (String) -> URL, effects: [EffectInstance], time: Double, renderScale: Double, opacity: Double,
                                  comp: MTLTexture, cb: MTLCommandBuffer, pool: TexturePool, shutter: Double = 0, sampleCount: Int = 1) {
        let copy = pool.acquire(width: comp.width, height: comp.height)
        fx.run("fxCopy", cb, textures: [comp, copy], grid: copy)
        // An adjustment has no local source texture. Render each requested mask
        // once at the center of the shutter, just like the underlying composite.
        var guides: [UUID: MTLTexture] = [:]
        func process(at evaluationTime: Double) -> MTLTexture {
        var current = copy
        var tiledEdges: UInt32 = 0
        var keySource: MTLTexture?
        let stackStart = pool.beginEncodingScope()
        for (effectIndex, e) in effects.enumerated() {
            defer {
                pool.recycleScratch(since: stackStart) { texture in
                    texture === current || texture === keySource || guides.values.contains { $0 === texture }
                }
            }
            guard let def = EffectRegistry.definition(e.typeID), !SourceSoundPlan.handles(e.typeID) else { continue }
            switch def.stage {
            case .pixels(let run):
                if def.id == "ae.motionTile", !e.bool("manualOutput"), current.width == comp.width, current.height == comp.height,
                   effects.dropFirst(effectIndex + 1).contains(where: { EffectRegistry.definition($0.typeID)?.isPixelEffect == true }) {
                    let size = Vec2(Double(comp.width) / max(renderScale, 1e-6), Double(comp.height) / max(renderScale, 1e-6))
                    let margin = effects.dropFirst(effectIndex + 1).reduce(0.0) { total, effect in
                        guard let definition = EffectRegistry.definition(effect.typeID) else { return total }
                        return total + max(0, definition.expandedMargin?(effect, evaluationTime, size) ?? definition.margin(effect, evaluationTime))
                    }
                    let available = max(0, (TexturePool.maxSide - max(comp.width, comp.height)) / 2)
                    let padding = min(available, Int(ceil(min(1024, max(64, margin)) * renderScale)))
                    if padding > 0 {
                        let padded = pool.acquire(width: comp.width + padding * 2, height: comp.height + padding * 2)
                        fx.run("fxClear", cb, textures: [padded], grid: padded)
                        let placement = simd_double3x3(columns: (SIMD3(1,0,0), SIMD3(0,1,0), SIMD3(Double(padded.width)/2,Double(padded.height)/2,1)))
                        drawQuad(cb: cb, target: padded, matrix: placement, halfSize: Vec2(Double(comp.width)/2,Double(comp.height)/2), aa: 1,
                                 opacity: 1, layer: layer, time: evaluationTime, source: .image(current), premultipliedImage: true, blendOverride: .normal)
                        current = padded
                    }
                }
                var context = EffectContext(gpu: fx, cb: cb, input: current, effect: e, time: evaluationTime, unit: renderScale, pool: pool)
                context.layerPixels = SIMD2(Double(comp.width), Double(comp.height))
                context.trackKeySource(&keySource)
                if ImportedEffectRenderers.backdropTypes.contains(e.typeID) {
                    if current.width == comp.width && current.height == comp.height {
                        context.reference = copy
                    } else {
                        var local = matrix_identity_double3x3
                        local.columns.2 = SIMD3(-Double(current.width)/2, -Double(current.height)/2, 1)
                        var placement = matrix_identity_double3x3
                        placement.columns.2 = SIMD3(Double(comp.width)/2, Double(comp.height)/2, 1)
                        context.reference = mappedComposition(copy, placement: placement, toLocal: local,
                            size: (current.width, current.height), cb: cb, pool: pool, time: evaluationTime)
                    }
                }
                context.compositionPixels = context.layerPixels
                if e.typeID == LandmarkMorph.id && (context.num("progress") <= 0 ||
                    LandmarkMorph.destination(e, source: layer, project: project, time: time) == nil) { continue }
                if e.typeID == LandmarkMorph.id { context.cleanMorphText = LandmarkMorph.usesText(e, source: layer, project: project, time: time) }
                if e.typeID == ImportedEffectRenderers.setMatteID {
                    assignSourceMatte(&context, project: project, time: time, mediaURL: mediaURL)
                } else if (e.typeID == "awi.projectedLight" || e.typeID == "awi.fogBank" || e.typeID == LandmarkMorph.id ||
                           e.typeID == "awi.cleanPlateKey" || e.typeID == "awi.shadowExtract" ||
                           EffectRegistry.guideEffectIDs.contains(e.typeID)),
                   let id = e.text?["layer"].flatMap(UUID.init(uuidString:)), id != layer.id,
                   let ref = project.layers.first(where: { $0.id == id }) {
                    if let cached = guides[id], cached.width == current.width, cached.height == current.height {
                        context.reference = cached
                    } else if current.width == comp.width && current.height == comp.height {
                        context.reference = fullLayer(ref, project: project, time: time, renderScale: renderScale,
                            comp: comp, cb: cb, pool: pool, mediaURL: mediaURL)
                    } else {
                        var local = matrix_identity_double3x3
                        local.columns.2 = SIMD3(Double(comp.width-current.width)/2, Double(comp.height-current.height)/2, 1)
                        context.reference = layerInBuffer(ref, project: project, time: time, renderScale: renderScale,
                            comp: comp, placement: matrix_identity_double3x3, toLocal: local, size: (current.width,current.height),
                            cb: cb, pool: pool, mediaURL: mediaURL)
                    }
                    guides[id] = context.reference
                }
                current = run(context)
                if def.id == "ae.motionTile", !e.bool("manualOutput") {
                    tiledEdges = e.bool("mirror") ? 2 : 1
                }
            case .transform:
                let transformed = pool.acquire(width: current.width, height: current.height)
                fx.run("fxClear", cb, textures: [transformed], grid: transformed)
                var control = layer; control.effects = [e]
                let offset = Self.transformOffsets(control, time: evaluationTime)
                var carrier = layer; carrier.fill = Animated(.white)
                let angle = offset.dr * .pi / 180
                let matrix = simd_double3x3(columns: (SIMD3(cos(angle) * offset.ds, sin(angle) * offset.ds, 0),
                    SIMD3(-sin(angle) * offset.sy, cos(angle) * offset.sy, 0),
                    SIMD3(Double(current.width) / 2 + offset.dx * renderScale, Double(current.height) / 2 + offset.dy * renderScale, 1)))
                if abs(offset.ds) < 1e-8 || abs(offset.sy) < 1e-8 {
                    current = transformed
                    continue
                }
                if tiledEdges != 0 {
                    let inv = matrix.inverse
                    var params = EffectParams()
                    params.a = SIMD4(Float(inv[0][0]), Float(inv[1][0]), Float(inv[2][0]), 0)
                    params.b = SIMD4(Float(inv[0][1]), Float(inv[1][1]), Float(inv[2][1]), 0)
                    params.i.x = tiledEdges
                    fx.run("fxBackdropTransform", cb, textures: [current, transformed], params: params, grid: transformed)
                } else {
                    drawQuad(cb: cb, target: transformed, matrix: matrix, halfSize: Vec2(Double(current.width) / 2, Double(current.height) / 2), aa: 1,
                             opacity: 1, layer: carrier, time: evaluationTime, source: .image(current), premultipliedImage: true, blendOverride: .normal)
                }
                current = transformed
            case .motionTrail:
                continue
            }

        }
        if current.width != comp.width || current.height != comp.height {
            let cropped = pool.acquire(width: comp.width, height: comp.height)
            var crop = EffectParams()
            crop.a = SIMD4(1,0,-Float(comp.width)/2,0); crop.b = SIMD4(0,1,-Float(comp.height)/2,0)
            crop.i.x = 1
            fx.run("fxBackdropTransform", cb, textures: [current, cropped], params: crop, grid: cropped)
            return cropped
        }
        return current
        }
        var current: MTLTexture
        let samples = shutter > 0 && effects.contains(where: { EffectRegistry.definition($0.typeID)?.isTransformEffect == true }) ? max(2, min(16, sampleCount)) : 1
        if samples == 1 { current = process(at: time) }
        else {
            let accumulation = pool.acquire(width: comp.width, height: comp.height)
            fx.run("fxClear", cb, textures: [accumulation], grid: accumulation)
            var carrier = layer; carrier.fill = Animated(.white)
            let matrix = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(Double(comp.width) / 2, Double(comp.height) / 2, 1)))
            let sampleStart = pool.beginEncodingScope()
            for index in 0..<samples {
                defer { pool.recycleScratch(since: sampleStart) { texture in guides.values.contains { $0 === texture } } }
                let evaluationTime = time + (Double(index) / Double(samples - 1) - 0.5) * shutter
                let image = process(at: evaluationTime)
                drawQuad(cb: cb, target: accumulation, matrix: matrix, halfSize: Vec2(Double(comp.width) / 2, Double(comp.height) / 2), aa: 1,
                         opacity: 1 / Double(samples), layer: carrier, time: time, source: .image(image), premultipliedImage: true, blendOverride: .add)
            }
            current = accumulation
        }
        let M = Self.layerMatrix(layer, time: time, renderScale: renderScale, includeEffects: false)
        let inv = M.inverse
        let hs = Self.layerHalfSize(layer, time: time)
        let sc = layer.transform.scale.value(at: time)
        var p = EffectParams()
        p.a = SIMD4(Float(inv[0][0]), Float(inv[1][0]), Float(inv[2][0]), 0)
        p.b = SIMD4(Float(inv[0][1]), Float(inv[1][1]), Float(inv[2][1]), 0)
        p.c = SIMD4(Float(hs.x), Float(hs.y), Float(opacity), Float(1 / max(1e-4, min(abs(sc.x), abs(sc.y)) / 100 * renderScale)))
        fx.run("fxAdjustMix", cb, textures: [comp, current], params: p, grid: comp)
    }

    /// `dither` adds ±1 LSB noise before 8-bit (video export: no banding); stills stay exact.
    func encodeToBGRA(comp: MTLTexture, out: MTLTexture, commandBuffer cb: MTLCommandBuffer, dither: Bool = false, preserveAlpha: Bool = false) {
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(toBGRAPSO)
        enc.setTexture(comp, index: 0)
        enc.setTexture(out, index: 1)
        var d: UInt32 = dither ? 1 : 0
        enc.setBytes(&d, length: 4, index: 0)
        var a: UInt32 = preserveAlpha ? 1 : 0
        enc.setBytes(&a, length: 4, index: 1)
        dispatch(enc, pso: toBGRAPSO, width: out.width, height: out.height)
        enc.endEncoding()
    }

    func dispatch(_ enc: MTLComputeCommandEncoder, pso: MTLComputePipelineState, width: Int, height: Int) {
        let tw = pso.threadExecutionWidth
        let th = max(1, pso.maxTotalThreadsPerThreadgroup / tw)
        let tg = MTLSize(width: tw, height: th, depth: 1)
        let groups = MTLSize(width: (width + tw - 1) / tw, height: (height + th - 1) / th, depth: 1)
        enc.dispatchThreadgroups(groups, threadsPerThreadgroup: tg)
    }

    // MARK: Synchronous helpers (thumbnails, tests)

    /// Renders a frame and returns RGBA8 pixels composited over black (row-major, top-left origin).
    func renderPixels(project: Project, time: Double, renderScale: Double = 1, preserveAlpha: Bool = false, mediaURL: @escaping (String) -> URL) -> (width: Int, height: Int, rgba: [UInt8])? {
        let w = max(1, Int((Double(project.width) * renderScale).rounded()))
        let h = max(1, Int((Double(project.height) * renderScale).rounded()))
        guard let comp = makeCompTexture(width: w, height: h) else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.shaderWrite, .shaderRead]
        d.storageMode = .shared
        guard let out = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { return nil }
        let pool = makePool()
        encode(project: project, time: time, renderScale: renderScale, into: comp, commandBuffer: cb, pool: pool, mediaURL: mediaURL)
        encodeToBGRA(comp: comp, out: out, commandBuffer: cb, preserveAlpha: preserveAlpha)
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed, !pool.allocationFailed, fx.failure(for: cb) == nil else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        out.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return (w, h, bytes)
    }

    func renderInspectorPixels(project: Project, time: Double, renderScale: Double, preserveAlpha: Bool = false,
                               mediaURL: @escaping (String) -> URL) -> (width: Int, height: Int, rgba: [UInt8])? {
        var result: (width: Int, height: Int, rgba: [UInt8])?
        Self.inspectorStack.run {
            result = self.renderPixels(project: project, time: time, renderScale: renderScale,
                                       preserveAlpha: preserveAlpha, mediaURL: mediaURL)
        }
        return result
    }

    func renderInspectorImage(project: Project, time: Double, renderScale: Double, mediaURL: @escaping (String) -> URL) -> UIImage? {
        var image: UIImage?
        Self.inspectorStack.run {
            image = self.renderImage(project: project, time: time, renderScale: renderScale, mediaURL: mediaURL)
        }
        return image
    }

    func renderInspectorImage(project: Project, time: Double, maxDimension: Double, mediaURL: @escaping (String) -> URL) -> UIImage? {
        var image: UIImage?
        Self.inspectorStack.run {
            image = self.renderImage(project: project, time: time, maxDimension: maxDimension, mediaURL: mediaURL)
        }
        return image
    }

    func renderImage(project: Project, time: Double, maxDimension: Double, mediaURL: @escaping (String) -> URL) -> UIImage? {
        let scale = min(1, maxDimension / Double(max(project.width, project.height)))
        return renderImage(project: project, time: time, renderScale: scale, mediaURL: mediaURL)
    }

    /// Stills and sequences rerasterize vector art and type at the requested density.
    /// Thumbnails continue to use the downscale-only maxDimension overload.
    func renderImage(project: Project, time: Double, renderScale scale: Double, mediaURL: @escaping (String) -> URL) -> UIImage? {
        guard let px = renderPixels(project: project, time: time, renderScale: scale, preserveAlpha: true, mediaURL: mediaURL) else { return nil }
        guard let provider = CGDataProvider(data: Data(px.rgba) as CFData),
              let cg = CGImage(width: px.width, height: px.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: px.width * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: cg)
    }
}
