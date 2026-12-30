import Foundation
import Metal

/// Must match EffectParams in Effects.metal.
struct EffectParams {
    var a = SIMD4<Float>(repeating: 0)
    var b = SIMD4<Float>(repeating: 0)
    var c = SIMD4<Float>(repeating: 0)
    var d = SIMD4<Float>(repeating: 0)
    var i = SIMD4<UInt32>(repeating: 0)
}

/// Everything an effect needs to encode its GPU passes.
struct EffectContext {
    let gpu: EffectGPU
    let cb: MTLCommandBuffer
    let input: MTLTexture
    let effect: EffectInstance
    let time: Double
    /// Texture pixels per layer pixel (params are authored in layer pixels, like AE).
    let unit: Double
    let pool: TexturePool
    /// Another layer rendered into this layer's buffer space (for effects that read a layer: displacement map, set matte).
    var reference: MTLTexture? = nil
    var cleanMorphText = false
    /// The layer's own size in buffer pixels (the buffer can be bigger when effects grow it), centered.
    var layerPixels: SIMD2<Double>? = nil
    /// Origin of the unpadded layer in the current texture, before rounding the texture dimensions.
    var layerPixelOrigin: SIMD2<Double>? = nil
    var compositionPixels: SIMD2<Double>? = nil
    /// Full-frame backgrounds use the canvas. Artwork uses its existing alpha in Auto coverage.
    var backgroundFollowsArtwork = false

    /// A Keep Colors pass needs the pixels entering a contiguous key stack.
    /// Begin again after any intervening filter, warp, or texture resize.
    mutating func trackKeySource(_ source: inout MTLTexture?) {
        guard effect.typeID == ImportedEffectRenderers.linearKeyID,
              effect.imported?.support != .unavailable else {
            source = nil
            return
        }
        if source?.width != input.width || source?.height != input.height { source = input }
        reference = source
    }

    var width: Int { input.width }
    var height: Int { input.height }
    /// A number setting, kept inside its defined range (imported or typed values can't stall the GPU).
    func num(_ k: String) -> Double {
        let v = effect.number(k, time)
        guard let r = EffectRegistry.paramRanges[effect.typeID]?[k] else { return v.isFinite ? v : 0 }
        return min(max(v.isFinite ? v : 0, r.lowerBound), r.upperBound)
    }
    func temp() -> MTLTexture { pool.acquire(width: width, height: height) }
}

/// How an effect participates in rendering.
enum EffectStage {
    /// Processes the layer's pixels (blur, color, glow, keying...).
    case pixels((EffectContext) -> MTLTexture)
    /// Modifies the layer transform (shake/wiggle). Returns (dx, dy, dRotation, scaleMul).
    case transform((EffectInstance, Double) -> (Double, Double, Double, Double))
    /// Draws a ribbon in composition space from the layer's recent motion.
    case motionTrail
}

struct EffectDefinition: Identifiable {
    let id: String
    let name: String
    let category: EffectCategory
    /// After Effects match names this effect imports from (for the .aep importer).
    let aeMatchNames: [String]
    let summary: String
    let params: [ParamDef]
    /// Extra pixels (layer space) the effect may draw outside the layer bounds.
    var margin: (EffectInstance, Double) -> Double = { _, _ in 0 }
    var expandedMargin: ((EffectInstance, Double, Vec2) -> Double)? = nil
    let stage: EffectStage

    func makeInstance() -> EffectInstance {
        EffectInstance(typeID: id, params: Dictionary(params.map { ($0.id, $0.defaultValue) }, uniquingKeysWith: { a, _ in a }))
    }

    var isTransformEffect: Bool { if case .transform = stage { return true }; return false }
    var isPixelEffect: Bool {
        if case .pixels = stage { return !id.hasPrefix("source.ae.v2.ADBE Aud ") || !SourceSoundPlan.handles(id) }
        return false
    }
}

/// Reusable textures, recycled per frame (triple-buffered so in-flight frames are never overwritten).
final class TexturePool {
    private let device: MTLDevice
    private struct SizeKey: Hashable {
        let format: UInt
        let width: Int
        let height: Int
    }
    private final class SpareBin {
        var textures: [MTLTexture] = []
        var generation = 0
        let bytes: Int
        init(bytes: Int) { self.bytes = bytes }
        var total: Int { bytes * textures.count }
    }
    private var free: [SizeKey: SpareBin] = [:]
    private var used: [MTLTexture] = []
    private(set) var spareBytes = 0
    private(set) var allocatedThisFrame = 0
    private(set) var allocationFailed = false
    var spareSizes: Int { free.count }
    private var generation = 0
    /// Spare-texture budget per pool; beyond it the least recently used sizes are released.
    static var budgetBytes = 96 * 1024 * 1024
    private let spareLimit: Int?
    init(device: MTLDevice, spareLimit: Int? = nil) {
        self.device = device
        self.spareLimit = spareLimit
    }

    private static func bytes(_ t: MTLTexture) -> Int { max(t.allocatedSize, t.width * t.height * (t.pixelFormat == .rgba16Float ? 8 : 4)) }

    /// Largest side the pool hands out (Metal's limit is 16384; real layers are capped far below this).
    static let maxSide = 8192
    private var fallbacks: [MTLPixelFormat: MTLTexture] = [:]

    func acquire(width rawW: Int, height rawH: Int, format: MTLPixelFormat = .rgba16Float) -> MTLTexture {
        let width = min(Self.maxSide, max(1, rawW)), height = min(Self.maxSide, max(1, rawH))
        let key = SizeKey(format: format.rawValue, width: width, height: height)
        if let bin = free[key], let t = bin.textures.popLast() {
            spareBytes -= bin.bytes
            if bin.textures.isEmpty { free.removeValue(forKey: key) }
            else { bin.generation = generation }
            used.append(t)
            return t
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(1, width), height: max(1, height), mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else {
            // Out of GPU memory: drop every spare and try once more rather than crashing.
            purge()
            if let t2 = device.makeTexture(descriptor: d) {
                allocatedThisFrame += Self.bytes(t2)
                used.append(t2)
                return t2
            }
            allocationFailed = true
            // Still nothing: a tiny blank texture keeps the frame going (that layer just shows empty).
            if fallbacks[format] == nil {
                let fd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 1, height: 1, mipmapped: false)
                fd.usage = [.shaderRead, .shaderWrite, .renderTarget]; fd.storageMode = .shared
                if let blank = device.makeTexture(descriptor: fd) {
                    let zeros = [UInt8](repeating: 0, count: format == .rgba16Float ? 8 : 4)
                    blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: zeros, bytesPerRow: zeros.count)
                    fallbacks[format] = blank
                }
            }
            return fallbacks[format]!
        }
        allocatedThisFrame += Self.bytes(t)
        used.append(t)
        return t
    }

    private func stash(_ t: MTLTexture) {
        let key = SizeKey(format: t.pixelFormat.rawValue, width: t.width, height: t.height)
        let bin: SpareBin
        if let existing = free[key] { bin = existing }
        else {
            bin = SpareBin(bytes: Self.bytes(t))
            free[key] = bin
        }
        bin.generation = generation
        bin.textures.append(t)
        spareBytes += bin.bytes
    }

    /// Remove a failed render's destination so another queue cannot reuse it in flight.
    func discard(_ texture: MTLTexture) {
        used.removeAll { $0 === texture }
    }

    /// A layer's scratch resources may be reused by subsequent encoders in the SAME
    /// command buffer after that layer's final composite. Metal tracks read/write hazards.
    /// The frame's pool must still never be shared with another in-flight command buffer.
    func beginEncodingScope() -> Int { used.count }
    func endEncodingScope(_ mark: Int) {
        recycleScratch(since: mark) { _ in false }
        trimSpares()
    }

    /// All encoders using these resources have ended in this command buffer.
    /// Preserve the still-live outputs in their original allocation order.
    /// Leave budget trimming to the outer layer so two large ping-pong
    /// textures aren't discarded and allocated on each shutter sample.
    func recycleScratch(since mark: Int, keeping live: (MTLTexture) -> Bool) {
        guard mark >= 0, mark < used.count else { return }
        var write = mark
        for i in mark..<used.count {
            let texture = used[i]
            if live(texture) {
                if write != i { used[write] = texture }
                write += 1
            } else {
                stash(texture)
            }
        }
        if write < used.count { used.removeSubrange(write...) }
    }

    /// Returns all textures handed out since the last recycle to the free list, then trims memory:
    /// sizes unused for a few frames are released and the spare total stays under the budget.
    func recycle() {
        generation += 1
        allocatedThisFrame = 0
        allocationFailed = false
        for t in used { stash(t) }
        used.removeAll(keepingCapacity: true)
        trimSpares()
    }

    private func trimSpares() {
        for (key, bin) in free {
            if generation - bin.generation > 3 {
                spareBytes -= bin.total
                free.removeValue(forKey: key)
            } else if bin.textures.count > 6 {
                let excess = bin.textures.count - 6
                spareBytes -= bin.bytes * excess
                bin.textures.removeFirst(excess)
            }
        }
        let limit = spareLimit ?? Self.budgetBytes
        if spareBytes > limit {
            for (key, bin) in free.sorted(by: { $0.value.generation < $1.value.generation }) {
                spareBytes -= bin.total
                free.removeValue(forKey: key)
                if spareBytes <= limit { break }
            }
        }
    }

    func purge() {
        free.removeAll()
        spareBytes = 0
    }
}

/// Compute pipelines for effects.
final class EffectGPU {
    let device: MTLDevice
    let referenceFragments: ReferenceFragmentGPU
    private let library: MTLLibrary
    private let clear: MTLComputePipelineState
    private let condition = NSCondition()
    private var psos: [String: MTLComputePipelineState] = [:]
    private var compiling = Set<String>()
    private var errors: [String: String] = [:]
    // Multiple renders may share this GPU. A failed preview must never poison
    // another project's export. Weak keys do not retain completed commands.
    private let failures = NSMapTable<AnyObject, NSString>(keyOptions: [.weakMemory, .objectPointerPersonality],
                                                          valueOptions: .strongMemory)

    static let kernels: Set<String> = [
        "fxStudioPlate", "fxAMBoxPairs", "fxCopy", "fxClear", "fxLandmarkMorph", "fxMorphSeeds", "fxMorphJump", "fxGaussian", "fxDirectional", "fxRadial",
        "fxColor", "fxGlowThreshold", "fxGlowCombine", "fxFractalNoise", "fxChromaKey", "fxRGBSplit",
        "fxAdjustMix", "fxBackdropMix", "fxBackdropMask", "fxBackdropTransform", "fxWarp", "fxStylize",
        "fxGlitch", "fxColor2", "fxSaberCore", "fxShine", "fxParticles", "fxPixelSort",
        "fxGenerate", "fxStylize2", "fxDistort2", "fxTransition", "fxColor3", "fxMatte",
        "fxGlow4", "fxLook5", "fxResample",
        "fxDistort6", "fxDistort6Surface", "fxDistort6Geometry", "fxDistort6Signal", "fxDistort6Scan",
        "fxGen7", "fxStyle8",
        "fxTrans9", "fxLight10", "fxRepeat11", "fxAbstract12", "fxRetro13", "fxWarp14",
        "fxBlur15", "fxDraw16", "fx3D17", "fx18", "frameMix", "fxPuppet",
        "fxPuppetLocal", "fxGrade", "maskMix", "fxLayerRef", "flowEstimate", "flowBlur",
        "fxAccumulate", "fx19", "fx19GlowKeep", "fx19KeyInvert", "fx19AlphaOf", "fx19ColorSelect",
        "fx19Bend", "fx20Flip", "fx20AMWave", "fx20AMFractal", "fx21", "fx22",
        "fx23", "fxGX", "fxInnerGlow24", "fxArt24", "fxLightPrep25", "fxLightSum25",
        "fxLightComp25", "fxStreak25", "fxLightGen25", "fxBlur26", "fxPrint27", "fxInk27",
        "fxFilm27", "fxGlitch27", "fxTurbulent28", "fxWaveWarp28", "fxPolar28", "fxRipple28",
        "fxMagnify28", "fxTrans28", "fxWarp14AA28",
        "fxDistort6AA28", "fxDistort6AA28Surface", "fxDistort6AA28Geometry", "fxDistort6AA28Signal", "fxDistort6AA28Scan",
        "fxFractalNoise29", "fxGen29",
        "fxKey29", "fxColor29", "fxDeepSource", "fxDeepReduce", "fxDeepMerge", "fxDeepAccumulate", "fxDeepComposite", "fxProxyPremultiply",
        "fxGradeR4", "fxMixR4", "fxGradientR4", "fxFractalRidgesAM35", "fxPsykoBlobsAM35", "fxSpectralMapAM35",
        "fxLiquidLensReference", "fxVoronoiPeelReference", "fxGhostOverlay", "fxShapedLightSweep", "fxLightIrisWipe", "fxEdgeCurrent",
        "fxEdgeEmitter", "fxEdgeSpillX", "fxEdgeFinish", "fxSyncRoll", "fxLineHold", "fxInkOverprint",
        "fxSortBands", "fxPanelFlash", "fxRelightSource", "fxGenerateRelief", "fxFitRelief", "fxCleanEstimatedRelief", "fxBacklightDensity",
        "fxBacklightScatter", "fxShaftVisibility", "fxWaterlineReveal", "fxLeafGustReveal", "fxDeskCRTScene", "fxOpticalProcess", "fxIgnitionHeat",
        "fxIgnitionPrint", "fxProjectedLight", "fxImpactGlass", "fxInkPull", "fxFogBank", "fxSourceAE",
        "fxTemporalGrating", "fxTemporalShutter", "fxTemporalStress", "fxTemporalBokeh",
        "fxCleanPlateKey", "fxShadowExtract", "fxFringeRebuild", "fxMatteRepair",
        "fxSpatialContourSeed", "fxSpatialContourJump", "fxSpatialContourRetreat", "fxSpatialStandingWave", "fxSpatialMobius",
        "fxSourceCurves", "fxSourceHueRanges", "fxSourceStreak", "fxSourceScatter", "fxSourceSetMatte", "fxSourceScreenKey", "fxSourceTwitch", "fxSourceMotionCurves", "fxSourceBCCFastLensBlur", "fxSourceToner", "fxSourceJaws", "fxSourceSphere", "fxSourceColorRamp", "fxSourceUnmult", "fxSourceFinishing", "fxSourceWipe", "fxSourceRampAndBlocks", "fxSourceExtrema", "fxSourceTurbulence", "fxSourceAEGradient", "fxSourceXML",
        "fxSpatialBenchHoldout", "fxSpatialBenchDefocus", "fxSpatialBenchParallax", "fxSpatialBenchNormals", "fxSpatialBenchVelocity",
        "fxMapBenchCoordinates", "fxMapBenchSplice", "fxMapBenchGraft", "fxMapBenchRanges",
        "fxColorBenchTone", "fxColorBenchAdapt", "fxColorBenchHarmony", "fxColorBenchGamut", "fxColorBenchNegative", "fxColorBenchZone", "fxColorBenchChroma",
        "fxWarpBenchLattice", "fxWarpBenchGrab", "fxWarpBenchDisc", "fxWarpBenchSlices",
        "fxWarpBenchDecenter", "fxWarpBenchSpiral", "fxWarpBenchFlow",
        "fxPBProcess", "fxPBTrap", "fxPBUnderbase", "fxPBCenterline", "fxPBProfile", "fxPBTensor", "fxPBFlow", "fxPBSpot",
        "fxSBField", "fxSBChroma", "fxSBWavelet", "fxSBReflection", "fxSBExposure",
        "fxMatteBenchBoolean", "fxMatteBenchTrimap", "fxMatteBenchPeel", "fxMatteBenchSplit",
        "fxMatteBenchRegister", "fxMatteBenchSeeds", "fxMatteBenchDistance",
        "fxLightBenchShadow", "fxLightBenchOutside", "fxLightBenchSpill", "fxLightBenchWeights",
        "fxLightBenchFusion", "fxLightBenchLog", "fxLightBenchSplit", "fxLightBenchMinimum", "fxLightBenchHaze", "fxLightBenchPanel",
        "fxCutDetail", "fxCutPalette", "fxCutPan", "fxCutRaster", "fxCutFlash",
        "fxSurfaceBenchWeave", "fxSurfaceBenchGuilloche", "fxSurfaceBenchLinear", "fxSurfaceBenchWax", "fxSurfaceBenchRake", "fxSurfaceBenchGlaze",
        "fxTypeBenchEnvelope", "fxTypeBenchNib", "fxTypeBenchInline", "fxTypeBenchExterior", "fxTypeBenchCounters", "fxTypeBenchBridges",
        "fxOpticalBenchPanini", "fxOpticalBenchStereo", "fxOpticalBenchAstigmatism", "fxOpticalBenchBreathing",
        "fxBenchFocusHandoff", "fxBenchFilmPulldown", "fxBenchDyeWashout", "fxBenchVortexWake",
        "fxInkBenchSeparate", "fxInkBenchMoments", "fxInkBenchAdaptive", "fxInkBenchDescreen", "fxInkBenchBridge",
        "fxGlassLabFissure", "fxGlassLabDove", "fxGlassLabCalcite", "fxGlassLabEmitters", "fxGlassLabAxicon", "fxGlassLabComa",
        "fxSignalPredictor", "fxSignalBayer", "fxSignalInterleave", "fxSignalBandStop", "fxSignalBitplane",
        "fxCompLabDualBacking", "fxCompLabIDCoverage", "fxCompLabGuideFit", "fxCompLabGuideResolve", "fxCompLabUndoOver", "fxCompLabZebras",
        "fxContourRedraw", "fxRisingFilaments"
    ]

    init(device: MTLDevice, library: MTLLibrary) throws {
        self.device = device
        self.library = library
        self.referenceFragments = try ReferenceFragmentGPU(device: device, library: library)
        guard let function = library.makeFunction(name: "fxClear") else { throw RenderError.pipeline("fxClear") }
        clear = try device.makeComputePipelineState(function: function)
        psos["fxClear"] = clear
    }

    var compiledCount: Int {
        condition.lock(); defer { condition.unlock() }
        return psos.count
    }

    func failure(for cb: MTLCommandBuffer) -> String? {
        condition.lock(); defer { condition.unlock() }
        return failures.object(forKey: cb as AnyObject).map { $0 as String }
    }

    /// Keep the earliest failure on this frame. Other previews and exports can
    /// continue using the same renderer without inheriting a stale diagnostic.
    func recordFailure(_ message: String, for cb: MTLCommandBuffer) {
        condition.lock(); defer { condition.unlock() }
        if failures.object(forKey: cb as AnyObject) == nil {
            failures.setObject(message as NSString, forKey: cb as AnyObject)
        }
    }

    /// Cold projects need only their own kernels. A simultaneous preview,
    /// export and thumbnail can share a compile without serializing unrelated
    /// kernels or holding the cache lock across a driver call.
    func pipeline(_ name: String) throws -> MTLComputePipelineState {
        condition.lock()
        while compiling.contains(name) { condition.wait() }
        if let cached = psos[name] { condition.unlock(); return cached }
        if let error = errors[name] { condition.unlock(); throw RenderError.pipeline(error) }
        compiling.insert(name)
        condition.unlock()
        defer {
            condition.lock()
            compiling.remove(name)
            condition.broadcast()
            condition.unlock()
        }
        do {
            guard Self.kernels.contains(name), let f = library.makeFunction(name: name) else {
                throw RenderError.pipeline(name)
            }
            let result = try device.makeComputePipelineState(function: f)
            condition.lock(); psos[name] = result; condition.unlock()
            return result
        } catch {
            let message = "\(name) — \(error.localizedDescription)"
            condition.lock(); errors[name] = message; condition.unlock()
            NSLog("AWIeffect Metal pipeline failed: %@", message)
            throw RenderError.pipeline(message)
        }
    }

    private func compute(_ name: String, _ cb: MTLCommandBuffer, grid: MTLTexture) -> MTLComputePipelineState? {
        do { return try pipeline(name) }
        catch {
            condition.lock()
            let message = errors[name] ?? name
            condition.unlock()
            recordFailure(message, for: cb)
            // Do not present stale private texture memory on the preview.
            if grid.usage.contains(.shaderWrite), let enc = cb.makeComputeCommandEncoder() {
                enc.setComputePipelineState(clear)
                enc.setTexture(grid, index: 0)
                enc.dispatchThreadgroups(MTLSize(width: (grid.width + 7) / 8, height: (grid.height + 7) / 8, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                enc.endEncoding()
            }
            return nil
        }
    }

    /// Runs one kernel: textures bound in order at indices 0..n, params at buffer 0, grid = out size.
    func run(_ name: String, _ cb: MTLCommandBuffer, textures: [MTLTexture], params: EffectParams? = nil, grid: MTLTexture) {
        guard let pso = compute(name, cb, grid: grid) else { return }
        guard let enc = cb.makeComputeCommandEncoder() else {
            recordFailure("Could not create compute encoder for \(name)", for: cb)
            return
        }
        enc.setComputePipelineState(pso)
        for (i, t) in textures.enumerated() { enc.setTexture(t, index: i) }
        if var p = params { enc.setBytes(&p, length: MemoryLayout<EffectParams>.stride, index: 0) }
        let tw = pso.threadExecutionWidth
        let th = max(1, pso.maxTotalThreadsPerThreadgroup / tw)
        enc.dispatchThreadgroups(MTLSize(width: (grid.width + tw - 1) / tw, height: (grid.height + th - 1) / th, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        enc.endEncoding()
    }

    /// Like `run`, plus an array of float4 bound at buffer 1 (variable-length data such as puppet pins).
    func run(_ name: String, _ cb: MTLCommandBuffer, textures: [MTLTexture], params: EffectParams, extra: [SIMD4<Float>], grid: MTLTexture) {
        guard let pso = compute(name, cb, grid: grid) else { return }
        guard let enc = cb.makeComputeCommandEncoder() else {
            recordFailure("Could not create compute encoder for \(name)", for: cb)
            return
        }
        enc.setComputePipelineState(pso)
        for (i, t) in textures.enumerated() { enc.setTexture(t, index: i) }
        var p = params
        enc.setBytes(&p, length: MemoryLayout<EffectParams>.stride, index: 0)
        var data = extra.isEmpty ? [SIMD4<Float>(repeating: 0)] : extra
        enc.setBytes(&data, length: MemoryLayout<SIMD4<Float>>.stride * data.count, index: 1)
        let tw = pso.threadExecutionWidth
        let th = max(1, pso.maxTotalThreadsPerThreadgroup / tw)
        enc.dispatchThreadgroups(MTLSize(width: (grid.width + tw - 1) / tw, height: (grid.height + th - 1) / th, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        enc.endEncoding()
    }

    /// Separable Gaussian, `sigma` in texture px. Returns the output texture.
    func gaussian(_ ctx: EffectContext, input: MTLTexture, sigma rawSigma: Double, horizontal: Bool = true, vertical: Bool = true, repeatEdges: Bool = false) -> MTLTexture {
        // Past the image's own size more blur looks the same (a flat average), so stop there.
        let sigma = min(rawSigma, Double(max(input.width, input.height)) * 0.6)
        guard sigma > 0.05 else { return input }
        // Big blurs run on a smaller copy (halved until the blur is ~4 px wide there), then scale back up:
        // same look, a fraction of the samples. Edge-repeat blurs stay full-res so edges don't smear.
        if sigma > 6, !repeatEdges, horizontal, vertical, input.width > 8, input.height > 8 {
            var small = input, f = 1.0
            while sigma / f > 4, small.width > 16, small.height > 16, f < 16 {
                let half = ctx.pool.acquire(width: max(1, small.width / 2), height: max(1, small.height / 2))
                run("fxResample", ctx.cb, textures: [small, half], grid: half)
                small = half; f *= 2
            }
            let blurred = gaussian(ctx, input: small, sigma: sigma / f, horizontal: true, vertical: true, repeatEdges: true)
            let out = ctx.pool.acquire(width: input.width, height: input.height)
            run("fxResample", ctx.cb, textures: [blurred, out], grid: out)
            return out
        }
        var current = input
        // Very large blurs: downsample is the next optimization; for now cap radius and widen sigma steps.
        let radius = Float(min(400, ceil(sigma * 3)))
        for (on, dir) in [(horizontal, SIMD2<Float>(1, 0)), (vertical, SIMD2<Float>(0, 1))] where on {
            let out = ctx.pool.acquire(width: input.width, height: input.height)
            var p = EffectParams()
            p.a = SIMD4(dir.x, dir.y, Float(sigma), radius)
            p.i = SIMD4(repeatEdges ? 1 : 0, 0, 0, 0)
            run("fxGaussian", ctx.cb, textures: [current, out], params: p, grid: out)
            current = out
        }
        return current
    }
}

// MARK: - Registry

enum EffectRegistry {
    /// effect id -> number param id -> allowed range.
    static let paramRanges: [String: [String: ClosedRange<Double>]] = {
        var out: [String: [String: ClosedRange<Double>]] = [:]
        for d in all {
            var m: [String: ClosedRange<Double>] = [:]
            for p in d.params { if case .number(let lo, let hi, _, _) = p.kind, lo <= hi { m[p.id] = lo...hi } }
            out[d.id] = m
        }
        return out
    }()

    /// One ordered list for registration, discovery and the motion review suite.
    static let nativeAdditions: [EffectDefinition] = {
        let groups: [[EffectDefinition]] = [
            temporalOptics,
            matteProcesses, spatialTransitions, glassLab, signalLab, compLab, opticalBench,
            transitionBench, inkBench, spatialBench, mapBench, colorBench, typeBench, cutBench, surfaceBench,
            signalBench, matteBench, lightBench, warpBench, printBench
        ]
        return groups.flatMap { $0 }
    }()

    static let all: [EffectDefinition] = {
        let base: [EffectDefinition] = [
            gaussianBlur, directionalBlur, radialBlur,
            exposure, brightnessContrast, hueSaturation, tint, levels, invert, fill, vignette,
            glow, rgbSplit, fractalNoise, chromaKey, shake, motionTrail,
        ]
        let families: [[EffectDefinition]] = [
            base,
            [letterSpacing], batch2, batch3, batch4, batch5, batch6,
            batch7, batch8, batch9, batch10, batch11, batch12,
            batch13, batch14, batch15, batch16, batch17, batch18,
            batch19, batch20, batch21, batch22, batch23, batchR4,
            batchAM35, referenceTransitions, reviewedReferenceEffects, ghostEffects, motionFinishEffects, remadeEffects,
            elementalEffects, [deskCRT], opticalProcesses, revealProcesses, [contourRedraw], nativeAdditions, studioProcesses,
        ]
        return families.flatMap { $0 }
    }()

    private static let byID: [String: EffectDefinition] = Dictionary(uniqueKeysWithValues:
        (all + [importedOscillate, importedRandomDisplacement, xmlShake, xmlScale, xmlDisplace]).map { ($0.id, EffectStackR4.wrap($0)) })

    // Native lookup does not construct the import-only shader catalog.
    private static let byImportedFragmentID = ImportedEffectRenderers.importOnlyByID.mapValues { EffectStackR4.wrap($0) }
    private static let byMatchName: [String: EffectDefinition] = {
        var m: [String: EffectDefinition] = [:]
        for d in all { for n in d.aeMatchNames { m[n] = d } }
        return m
    }()

    static func definition(_ id: String) -> EffectDefinition? {
        if let definition = byID[id] { return definition }
        if id.hasPrefix("source.am.v1."), let source = ImportedEffectRenderers.xmlProgramRenders[id] { return source }
        if let renderer = ImportedEffectRenderers.renderedAfterEffects(id) { return renderer }
        if id == ImportedEffectRenderers.alightMotionTypeID(ImportedEffectRenderers.tilesSourceID) {
            return ImportedEffectRenderers.sourceTiles
        }
        let rendererID = ImportedEffectRenderers.alightMotionRendererID(forTypeID: id)
            ?? ImportedEffectRenderers.adapter(forTypeID: id)?.id ?? id
        if rendererID != id, let definition = byID[rendererID] { return definition }
        guard rendererID.hasPrefix("awi.amref.") else { return nil }
        return byImportedFragmentID[rendererID]
    }
    static func definition(aeMatchName: String) -> EffectDefinition? { byMatchName[aeMatchName] }

    // MARK: Blur

    static let gaussianBlur = EffectDefinition(
        id: "ae.gaussianBlur", name: "Gaussian Blur", category: .blur,
        aeMatchNames: ["ADBE Gaussian Blur 2", "ADBE Gaussian Blur"],
        summary: "Smooth, soft blur.",
        params: [
            .number("blurriness", "Blurriness", 10, 0, 500, unit: "px", ae: 1),
            .choice("dimensions", "Blur Dimensions", ["Horizontal and Vertical", "Horizontal", "Vertical"], 0, ae: 2),
            .toggle("repeatEdges", "Repeat Edge Pixels", false, ae: 3),
        ],
        margin: { e, t in e.bool("repeatEdges") ? 0 : e.number("blurriness", t) * 1.5 },
        stage: .pixels { ctx in
            // Calibration placeholder: AE Blurriness â‰ˆ 2Ïƒ. Tuned against AE reference renders later.
            let sigma = ctx.num("blurriness") / 2 * ctx.unit
            let dim = ctx.effect.choice("dimensions")
            return ctx.gpu.gaussian(ctx, input: ctx.input, sigma: sigma, horizontal: dim != 2, vertical: dim != 1,
                                    repeatEdges: ctx.effect.bool("repeatEdges"))
        })

    static let directionalBlur = EffectDefinition(
        id: "ae.directionalBlur", name: "Directional Blur", category: .blur,
        aeMatchNames: ["ADBE Motion Blur"],
        summary: "Streaks the image along an angle, like fast motion.",
        params: [
            .angle("direction", "Direction", 0, ae: 1),
            .number("length", "Blur Length", 20, 0, 1000, unit: "px", ae: 2),
        ],
        margin: { e, t in e.number("length", t) },
        stage: .pixels { ctx in
            let len = ctx.num("length") * ctx.unit
            guard len > 0.5 else { return ctx.input }
            // AE: 0Â° = vertical streak.
            let a = ctx.num("direction") * .pi / 180
            let v = SIMD2<Float>(Float(sin(a) * len), Float(-cos(a) * len))
            let out = ctx.temp()
            var p = EffectParams()
            p.a = SIMD4(v.x, v.y, 0, 0)
            p.i = SIMD4(UInt32(min(256, max(8, Int(len * 1.5)))), 0, 0, 0)
            ctx.gpu.run("fxDirectional", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
            return out
        })

    static let radialBlur = EffectDefinition(
        id: "ae.radialBlur", name: "Radial Blur", category: .blur,
        aeMatchNames: ["ADBE Radial Blur", "CC Radial Fast Blur", "CC Radial Blur"],
        summary: "Spin or zoom blur around a center point.",
        params: [
            .number("amount", "Amount", 10, 0, 100, ae: 1),
            .point("center", "Center", Vec2(0.5, 0.5), ae: 2),
            .choice("type", "Type", ["Spin", "Zoom"], 1, ae: 3),
        ],
        margin: { e, t in e.number("amount", t) * 4 },
        stage: .pixels { ctx in
            let amount = ctx.num("amount")
            guard amount > 0.01 else { return ctx.input }
            let c = ctx.effect.point("center", ctx.time)
            let out = ctx.temp()
            var p = EffectParams()
            let type = ctx.effect.choice("type")
            p.a = SIMD4(Float(c.x * Double(ctx.width)), Float(c.y * Double(ctx.height)), Float(type == 0 ? amount : amount * 0.6), 0)
            p.i = SIMD4(UInt32(type), UInt32(min(96, 16 + Int(amount * 2))), 0, 0)
            ctx.gpu.run("fxRadial", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
            return out
        })

    // MARK: Color

    private static func colorOp(_ op: UInt32, _ fill: @escaping (EffectContext, inout EffectParams) -> Void) -> EffectStage {
        .pixels { ctx in
            let out = ctx.temp()
            var p = EffectParams()
            fill(ctx, &p)
            p.i.x = op
            ctx.gpu.run("fxColor", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
            return out
        }
    }

    static let exposure = EffectDefinition(
        id: "ae.exposure", name: "Exposure", category: .color,
        aeMatchNames: ["ADBE Exposure2", "ADBE Exposure"],
        summary: "Brighten or darken in camera stops, computed in linear (scene-referred) values like a real camera, with a soft shoulder instead of hard clipping.",
        params: [
            .number("exposure", "Exposure", 0, -10, 10, step: 0.01, ae: 3),
            .number("offset", "Offset", 0, -1, 1, step: 0.001, ae: 4),
            .number("gamma", "Gamma Correction", 1, 0.1, 5, step: 0.01, ae: 5),
            .toggle("bypass", "Bypass Linear Light Conversion", false),
            .number("rolloff", "Highlight Rolloff", 50, 0, 100, unit: "%"),
        ],
        stage: .pixels { ctx in color29(ctx, 0) { p in
            // Instances saved before the linear-light remake (and the 3D extrude wall shading) have no "bypass":
            // they keep the earlier gamma-space math with no shoulder, so existing edits look unchanged.
            let older = ctx.effect.params["bypass"] == nil
            p.a = SIMD4(f29(ctx, "exposure"), f29(ctx, "offset"), f29(ctx, "gamma"), older ? 0 : pc29(ctx, "rolloff"))
            p.i.y = (older || b29(ctx, "bypass")) ? 1 : 0 } })

    static let brightnessContrast = EffectDefinition(
        id: "ae.brightnessContrast", name: "Brightness & Contrast", category: .color,
        aeMatchNames: ["ADBE Brightness & Contrast 2", "ADBE Brightness & Contrast"],
        summary: "Brightness and contrast that bend the tone curve (like the current AE version) so whites and shadows never clip.",
        params: [
            .number("brightness", "Brightness", 0, -150, 150, ae: 1),
            .number("contrast", "Contrast", 0, -100, 100, ae: 2),
            .toggle("legacy", "Use Legacy (clips)", false, ae: 3),
        ],
        stage: .pixels { ctx in color29(ctx, 1) { p in
            p.a = SIMD4(f29(ctx, "brightness"), f29(ctx, "contrast"), 0, 0)
            p.i.y = b29(ctx, "legacy") ? 1 : 0 } })

    static let hueSaturation = EffectDefinition(
        id: "ae.hueSaturation", name: "Hue/Saturation", category: .color,
        aeMatchNames: ["ADBE HUE SATURATION"],
        summary: "Shift hue, saturation and lightness, or colorize.",
        params: [
            .angle("hue", "Master Hue", 0, ae: 3),
            .number("saturation", "Master Saturation", 0, -100, 100, ae: 4),
            .number("lightness", "Master Lightness", 0, -100, 100, ae: 5),
            .toggle("colorize", "Colorize", false, ae: 6),
            .number("colorizeSat", "Colorize Saturation", 25, 0, 100, ae: 8),
        ],
        stage: colorOp(2) { ctx, p in
            p.a = SIMD4(Float(ctx.num("hue")), Float(ctx.num("saturation")), Float(ctx.num("lightness")), 0)
            p.b = SIMD4(Float(ctx.num("colorizeSat")), 0, 0, 0)
            p.i.y = ctx.effect.bool("colorize") ? 1 : 0
        })

    static let tint = EffectDefinition(
        id: "ae.tint", name: "Tint", category: .color,
        aeMatchNames: ["ADBE Tint"],
        summary: "Maps dark and light tones to two colors.",
        params: [
            .color("black", "Map Black To", .black, ae: 1),
            .color("white", "Map White To", .white, ae: 2),
            .number("amount", "Amount to Tint", 100, 0, 100, unit: "%", ae: 3),
        ],
        stage: colorOp(3) { ctx, p in
            p.a = SIMD4(Float(ctx.num("amount") / 100), 0, 0, 0)
            p.b = ctx.effect.color("black", ctx.time).simd
            p.c = ctx.effect.color("white", ctx.time).simd
        })

    static let levels = EffectDefinition(
        id: "ae.levels", name: "Levels", category: .color,
        aeMatchNames: ["ADBE Easy Levels2", "ADBE Easy Levels"],
        summary: "Input/output black and white points with gamma.",
        params: [
            .number("inBlack", "Input Black", 0, 0, 255),
            .number("inWhite", "Input White", 255, 0, 255),
            .number("gamma", "Gamma", 1, 0.1, 10, step: 0.01),
            .number("outBlack", "Output Black", 0, 0, 255),
            .number("outWhite", "Output White", 255, 0, 255),
        ],
        stage: colorOp(4) { ctx, p in
            p.a = SIMD4(Float(ctx.num("inBlack") / 255), Float(ctx.num("inWhite") / 255), Float(ctx.num("gamma")), Float(ctx.num("outBlack") / 255))
            p.b = SIMD4(Float(ctx.num("outWhite") / 255), 0, 0, 0)
        })

    static let invert = EffectDefinition(
        id: "ae.invert", name: "Invert", category: .color,
        aeMatchNames: ["ADBE Invert"],
        summary: "Inverts colors.",
        params: [.number("blend", "Blend With Original", 0, 0, 100, unit: "%", ae: 2)],
        stage: colorOp(5) { ctx, p in p.a = SIMD4(Float(1 - ctx.num("blend") / 100), 0, 0, 0) })

    static let fill = EffectDefinition(
        id: "ae.fill", name: "Fill", category: .color,
        aeMatchNames: ["ADBE Fill"],
        summary: "Fills the layer with a solid color, keeping its shape.",
        params: [
            .color("color", "Color", RGBA(1, 0, 0), ae: 3),
            .number("opacity", "Opacity", 100, 0, 100, unit: "%", ae: 7),
        ],
        stage: colorOp(6) { ctx, p in
            p.a = SIMD4(Float(ctx.num("opacity") / 100), 0, 0, 0)
            p.b = ctx.effect.color("color", ctx.time).simd
        })

    static let vignette = EffectDefinition(
        id: "awi.vignette", name: "Vignette", category: .color,
        aeMatchNames: ["CC Vignette"],
        summary: "Darkens (or brightens) the edges.",
        params: [
            .number("amount", "Amount", 60, -100, 100, unit: "%"),
            .number("size", "Size", 40, 0, 100, unit: "%"),
            .number("softness", "Softness", 50, 1, 100, unit: "%"),
        ],
        stage: colorOp(7) { ctx, p in
            p.a = SIMD4(Float(ctx.num("amount") / 100), Float(ctx.num("size") / 100), Float(ctx.num("softness") / 100), 0)
            p.b = SIMD4(Float(ctx.width), Float(ctx.height), 0, 0)
        })

    // MARK: Light / stylize

    static let glow = EffectDefinition(
        id: "ae.glow", name: "Glow", category: .color,
        aeMatchNames: ["ADBE Glo2", "ADBE Glow"],
        summary: "Only the bright parts emit light: a tight core plus a wide falloff halo that keeps its color instead of blowing out to white.",
        params: [
            .choice("basedOn", "Glow Based On", ["Color Channels", "Alpha Channel"], 0, ae: 1),
            .number("threshold", "Glow Threshold", 60, 0, 100, unit: "%", ae: 2),
            .number("radius", "Glow Radius", 10, 0, 1000, unit: "px", ae: 3),
            .number("intensity", "Glow Intensity", 1, 0, 10, step: 0.01, ae: 4),
            .choice("composite", "Composite Original", ["On Top", "Behind", "None"], 1, ae: 5),
            .choice("operation", "Glow Operation", ["Add", "Screen"], 0, ae: 6),
            .choice("colors", "Glow Colors", ["Original Colors", "A & B Colors"], 0, ae: 7),
            .color("colorA", "Color A", .white, ae: 11),
            .color("colorB", "Color B", RGBA(hex: 0x9B5CFF), ae: 12),
            .number("falloff", "Halo Falloff", 40, 0, 100, unit: "%"),
            .number("burn", "Hot Core", 30, 0, 100, unit: "%"),
        ],
        margin: { e, t in e.number("radius", t) * 2 },
        stage: .pixels { ctx in
            let alpha = ctx.effect.choice("basedOn") == 1
            let light = lightPrep25(ctx, source: alpha ? .alpha : .color, threshold: ctx.num("threshold") / 100,
                                    knee: alpha ? 0.3 : 0.12)
            let g = lightBloom25(ctx, light, radius: ctx.num("radius") * ctx.unit, falloff: opt25(ctx, "falloff", 40) / 100)
            let comp: LightComposite25 = [LightComposite25.behind, .over, .glowOnly][min(max(ctx.effect.choice("composite"), 0), 2)]
            var ab: (SIMD4<Float>, SIMD4<Float>)? = nil
            if ctx.effect.choice("colors") == 1 { ab = (ctx.effect.color("colorA", ctx.time).simd, ctx.effect.color("colorB", ctx.time).simd) }
            return lightComp25(ctx, base: ctx.input, glow: g, intensity: ctx.num("intensity"), burn: opt25(ctx, "burn", 30) / 100,
                               op: ctx.effect.choice("operation") == 1 ? .screen : .add, composite: comp, colors: ab)
        })

    static let rgbSplit = EffectDefinition(
        id: "awi.rgbSplit", name: "RGB Split", category: .stylize,
        aeMatchNames: [],
        summary: "Chromatic aberration: shifts red and blue apart.",
        params: [
            .number("amount", "Amount", 8, 0, 200, unit: "px"),
            .angle("angle", "Angle", 0),
        ],
        margin: { e, t in e.number("amount", t) },
        stage: .pixels { ctx in
            let amt = ctx.num("amount") * ctx.unit
            guard amt > 0.01 else { return ctx.input }
            let a = ctx.num("angle") * .pi / 180
            let out = ctx.temp()
            var p = EffectParams()
            p.a = SIMD4(Float(cos(a) * amt), Float(sin(a) * amt), 0, 0)
            ctx.gpu.run("fxRGBSplit", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
            return out
        })

    static let fractalNoise = EffectDefinition(
        id: "ae.fractalNoise", name: "Fractal Noise", category: .generate,
        aeMatchNames: ["ADBE Fractal Noise"],
        summary: "After Effects-style fractal noise: fractal and noise types, contrast, overflow, transform, complexity, sub settings, evolution with cycling, and blending with the layer.",
        params: [
            .choice("type", "Fractal Type", ["Basic", "Turbulent", "Turbulent Smooth", "Turbulent Sharp", "Dynamic", "Dynamic Twist",
                                             "Max", "Rocky", "Strings", "Smeary"], 0, ae: 1),
            .choice("noiseType", "Noise Type", ["Block", "Linear", "Soft Linear", "Spline"], 2),
            .toggle("invert", "Invert", false, ae: 3),
            .number("contrast", "Contrast", 100, 0, 1000, ae: 4),
            .number("brightness", "Brightness", 0, -200, 200, ae: 5),
            .choice("overflow", "Overflow", ["Clip", "Soft Clamp", "Wrap Back", "Allow HDR Results"], 0),
            .angle("rotation", "Rotation", 0),
            .number("scale", "Scale", 100, 10, 2000, ae: 9),
            .number("scaleWidth", "Scale Width", 100, 10, 1000, unit: "%"),
            .number("scaleHeight", "Scale Height", 100, 10, 1000, unit: "%"),
            .point("offset", "Offset Turbulence", Vec2(0.5, 0.5)),
            .number("complexity", "Complexity", 6, 1, 20, step: 0.1, ae: 14),
            .number("subInfluence", "Sub Influence", 70, 0, 100, unit: "%", ae: 16),
            .number("subScaling", "Sub Scaling", 56, 10, 100, unit: "%", ae: 17),
            .angle("subRotation", "Sub Rotation", 0),
            .number("subOffsetX", "Sub Offset X", 0, -2000, 2000, unit: "px"),
            .number("subOffsetY", "Sub Offset Y", 0, -2000, 2000, unit: "px"),
            .number("evolution", "Evolution", 0, -3600, 3600, unit: "Â°", ae: 21),
            .number("evoSpeed", "Evolution Speed", 0, -5, 5, step: 0.01, unit: "rev/s"),
            .toggle("cycle", "Cycle Evolution", false),
            .number("cycles", "Cycle (in Revolutions)", 1, 1, 30, step: 1),
            .number("seed", "Random Seed", 0, 0, 1000, step: 1),
            .number("opacity", "Opacity", 100, 0, 100, unit: "%"),
            .choice("blend", "Blending Mode", ["None", "Add", "Multiply", "Screen", "Overlay", "Soft Light"], 0),
            .toggle("keepAlpha", "Use Layer Alpha", true),
        ],
        stage: .pixels { ctx in fractalNoise29(ctx) })

    static let chromaKey = EffectDefinition(
        id: "awi.chromaKey", name: "Chroma Key", category: .keying,
        aeMatchNames: ["Keylight 906", "ADBE Color Key"],
        summary: "Keylight-style green/blue screen removal with despill.",
        params: [
            .color("key", "Screen Color", RGBA(0.13, 0.78, 0.22)),
            .number("tolerance", "Screen Gain", 25, 0, 90, unit: "%"),
            .number("softness", "Edge Softness", 20, 1, 100, unit: "%"),
            .number("spill", "Despill", 100, 0, 100, unit: "%"),
            .number("balance", "Screen Balance", 50, 0, 100, unit: "%"),
            .toggle("viewMatte", "View Matte", false),
            .toggle("invert", "Invert (keep the screen color)", false),
        ],
        stage: .pixels { ctx in
            let out = ctx.temp()
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.num("tolerance") / 100), Float(ctx.num("softness") / 100), Float(ctx.num("spill") / 100),
                        Float(ctx.num("balance") / 100))
            p.b = ctx.effect.color("key", ctx.time).simd
            p.i.x = ctx.effect.bool("viewMatte") ? 1 : 0
            ctx.gpu.run("fxChromaKey", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
            // Invert: keep only what the key removed (cut out the green thing itself).
            if ctx.effect.bool("invert") && !ctx.effect.bool("viewMatte") {
                let inv = ctx.temp()
                ctx.gpu.run("fx19KeyInvert", ctx.cb, textures: [ctx.input, inv, out], params: EffectParams(), grid: inv)
                return inv
            }
            return out
        })

    // MARK: Motion

    static let shake = EffectDefinition(
        id: "awi.shake", name: "Shake", category: .motion,
        aeMatchNames: [],
        summary: "Continuous position, roll and zoom. Use Smoothness to soften fine jitter without reducing the main movement.",
        params: [
            .number("frequency", "Frequency", 8, 0, 60, step: 0.1, unit: "/s"),
            .number("smoothness", "Smoothness", 65, 0, 100, unit: "%"),
            .number("amplitude", "Position Amount", 30, 0, 1000, unit: "px"),
            .number("rotation", "Rotation Amount", 2, 0, 180, unit: "Â°"),
            .number("zoom", "Zoom Amount", 0, 0, 100, unit: "%"),
            .number("octaves", "Detail", 2, 1, 6, step: 1),
            .number("seed", "Random Seed", 1, 0, 1000, step: 1),
        ],
        stage: .transform { e, t in
            let modern = e.value("smoothness") != nil
            let phase = modern ? EffectRate.phase(e, key: "frequency", time: t, range: 0...60) : t
            let rate = modern ? 1 : e.number("frequency", t)
            let detail = min(6, max(1, Int(e.number("octaves", t))))
            let fineMotion = modern ? 0.5 * (1 - min(100, max(0, e.number("smoothness", t))) / 100) : 0.5
            let seed = e.number("seed", t) * 13
            func axis(_ index: Double) -> Double {
                Wiggle.value(t: phase, freq: rate, octaves: detail, ampMult: fineMotion * (1 - e.sceneSmoothing), seed: seed + index)
            }
            let dx = axis(1) * e.number("amplitude", t)
            let dy = axis(2) * e.number("amplitude", t)
            let dr = axis(3) * e.number("rotation", t)
            let ds = 1 + axis(4) * e.number("zoom", t) / 100
            return (dx, dy, dr, ds)
        })
}

/// AE-like wiggle: smooth fractal noise in [-1, 1].
enum Wiggle {
    static func value(t: Double, freq: Double, octaves: Int, ampMult: Double = 0.5, seed: Double) -> Double {
        var sum = 0.0, amp = 1.0, norm = 0.0, f = freq
        for o in 0..<max(1, octaves) {
            sum += noise1(t * f + Double(o) * 17.17, seed: seed + Double(o) * 31) * amp
            norm += amp
            amp *= ampMult
            f *= 2
        }
        return sum / norm
    }

    private static func hash(_ i: Double, _ seed: Double) -> Double {
        let x = sin(i * 127.1 + seed * 311.7) * 43758.5453
        return (x - floor(x)) * 2 - 1
    }

    /// 1D gradient-ish value noise with quintic smoothing.
    static func noise1(_ x: Double, seed: Double) -> Double {
        let i = floor(x), f = x - i
        let u = f * f * f * (f * (f * 6 - 15) + 10)
        return hash(i, seed) * (1 - u) + hash(i + 1, seed) * u
    }
}


extension EffectRegistry {
    static let letterSpacing = EffectDefinition(
        id: "awi.textSpacing", name: "Letter Spacing", category: .text, aeMatchNames: [],
        summary: "Spaces the whole text layer without a text animator. Adds to the layerâ€™s existing tracking.",
        params: [.number("spacing", "Letter Spacing", 0, -300, 1000, unit: "px"),
                 .choice("anchor", "Spacing From", ["Layer Setting", "Left", "Center", "Right"], 0)],
        stage: .transform { _, _ in (0, 0, 0, 1) })
}
