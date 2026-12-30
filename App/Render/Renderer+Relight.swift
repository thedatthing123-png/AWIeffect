import Foundation
import Metal
import simd

extension Renderer {
    /// Match the plane basis used by the shading pass, including layer parenting and camera-independent motion.
    static func relightWorld(_ layer: Layer, time: Double) -> simd_double4x4 {
        var plane = layer
        if !plane.is3D {
            plane.transform.rotationX = Animated(0)
            plane.transform.rotationY = Animated(0)
        }
        return layerWorld(plane, time: time)
    }

    static func relightLights(for layer: Layer, scene: [LightGPU], time: Double) -> [LightGPU] {
        guard let surface = layer.activeRelight else { return scene }
        let local = (surface.localLights ?? []).prefix(6).filter(\.enabled)
        guard !local.isEmpty else { return surface.usesSceneLights ? scene : [] }
        let basis = relightWorld(layer, time: time)
        var result: [LightGPU] = local.compactMap { light in
            let options = light.options
            let xy = light.position.value(at: time)
            let z = light.elevation.value(at: time)
            let target = light.target.value(at: time)
            let p = basis * SIMD4(xy.x, xy.y, -z, 1)
            let aim = basis * SIMD4(target.x, target.y, 0, 1) - p
            let n = SIMD3(aim.x, aim.y, aim.z)
            let magnitude = simd_length(n)
            let direction = magnitude > 1e-8 ? n / magnitude : SIMD3(0, 0, 1)
            guard p.x.isFinite, p.y.isFinite, p.z.isFinite,
                  abs(p.x) < 1e8, abs(p.y) < 1e8, abs(p.z) < 1e8 else { return nil }
            let color = options.color.value(at: time)
            let strength = min(8, max(0, options.intensity.value(at: time) / 100))
            let radius = min(50_000, max(0, options.falloffRadius.value(at: time)))
            let mode: Float = options.falloffProfile == .smooth ? 1 : options.falloffProfile == .inverseSquare ? 2 : 0
            let fade = min(50_000, max(0, options.fadeDistance.value(at: time)))
            let angle = min(175, max(1, options.coneAngle.value(at: time))) * .pi / 360
            return LightGPU(posType: SIMD4(Float(p.x), Float(p.y), Float(p.z), options.type == .spot ? 1 : 0),
                            dirCone: SIMD4(Float(direction.x), Float(direction.y), Float(direction.z), Float(cos(angle))),
                            color: SIMD4(Float(color.r * strength), Float(color.g * strength), Float(color.b * strength),
                                         Float(options.coneFeather.value(at: time) / 100)),
                            falloff: SIMD4(Float(radius), 0, Float(options.shadowBlur), 0),
                            profile: SIMD4(mode, Float(fade), 0, 0))
        }
        let fill = surface.localFill ?? 0.42
        if !result.isEmpty, fill > 0 {
            let value = Float(min(1, fill))
            result.append(LightGPU(posType: SIMD4(0, 0, 0, 3), dirCone: .zero,
                                   color: SIMD4(value, value, value, 0), falloff: .zero))
        }
        if surface.usesSceneLights { result.append(contentsOf: scene) }
        return result
    }

    func relightTexture(_ media: RelightMedia?, sourceTime: Double, layerID: UUID,
                        pass: RelightPass, mediaURL: (String) -> URL) -> MTLTexture? {
        guard let media else { return nil }
        let url = mediaURL(media.file)
        if media.isVideo {
            var channel = Hasher()
            channel.combine(layerID)
            channel.combine(pass)
            return VideoSources.shared.texture(url: url, time: media.time(for: sourceTime), device: device, channel: channel.finalize())
        }
        return imageTexture(url: url, sourceTime: sourceTime)
    }

    /// Refine estimated maps at a bounded resolution before taking depth derivatives.
    func cleanEstimatedRelief(_ depth: MTLTexture, source: MTLTexture, bounds: Vec2, halfSize: Vec2,
                              density: Double, strength: Double, cb: MTLCommandBuffer) -> MTLTexture {
        guard let pool = currentPool, strength.isFinite, strength > 0 else { return depth }
        let scale = min(2, 640 / Double(max(1, max(depth.width, depth.height))))
        let width = max(1, Int((Double(depth.width) * scale).rounded()))
        let height = max(1, Int((Double(depth.height) * scale).rounded()))
        let cleaned = pool.acquire(width: width, height: height)
        var params = EffectParams()
        params.a = SIMD4(Float((bounds.x - halfSize.x) * density / Double(source.width)),
                         Float((bounds.y - halfSize.y) * density / Double(source.height)),
                         Float(halfSize.x * 2 * density / Double(source.width)),
                         Float(halfSize.y * 2 * density / Double(source.height)))
        params.b.x = Float(min(1, strength))
        fx.run("fxCleanEstimatedRelief", cb, textures: [depth, cleaned, source], params: params, grid: cleaned)
        return cleaned
    }

    /// Fit a slope once per map sample. Both normals view and final shading sample
    /// the same coverage-weighted field, including at supersampled edge pixels.
    func fitRelief(_ depth: MTLTexture, source: MTLTexture, bounds: Vec2, halfSize: Vec2,
                   density: Double, amount: Double, softness: Double, cleaned: Bool,
                   cb: MTLCommandBuffer) -> MTLTexture? {
        guard let pool = currentPool, amount.isFinite, amount > 0 else { return nil }
        let scale = min(1, 640 / Double(max(1, max(depth.width, depth.height))))
        let w = max(1, Int((Double(depth.width) * scale).rounded()))
        let h = max(1, Int((Double(depth.height) * scale).rounded()))
        let result = pool.acquire(width: w, height: h)
        guard result.width == w, result.height == h else { return nil }
        var p = EffectParams()
        p.a = SIMD4(Float((bounds.x - halfSize.x) * density / Double(source.width)),
                    Float((bounds.y - halfSize.y) * density / Double(source.height)),
                    Float(halfSize.x * 2 * density / Double(source.width)),
                    Float(halfSize.y * 2 * density / Double(source.height)))
        p.b = SIMD4(Float(min(1, amount)), Float(min(1, max(0, softness))), 0, 0)
        p.i.x = cleaned ? 1 : 0
        fx.run("fxFitRelief", cb, textures: [depth, result, source], params: p, grid: result)
        // Size the slope support in UV space so a 2x cleanup texture does
        // not halve the smoothing radius. At low Fit, skip the extra work.
        let stride = min(4.0, Double(min(w,h)) * (0.018 + 0.014 * Double(p.b.y)) * min(1,amount))
        guard stride > 0.25 else { return result }
        let scratch = pool.acquire(width: w,height: h)
        guard scratch.width == w, scratch.height == h else { return result }
        p.b.z = Float(stride)
        p.i.y = 1
        fx.run("fxFitRelief", cb, textures: [result, scratch, source], params: p, grid: scratch)
        p.i.y = 2
        fx.run("fxFitRelief", cb, textures: [scratch, result, source], params: p, grid: result)
        return result
    }

    /// One bounded height buffer from the same masked frame that will be shaded.
    func generateRelief(_ options: GeneratedRelief, source: MTLTexture, bounds: Vec2, halfSize: Vec2,
                        density: Double, cb: MTLCommandBuffer) -> MTLTexture? {
        guard let pool = currentPool else { return nil }
        let width = max(1, halfSize.x * 2), height = max(1, halfSize.y * 2)
        let scale = min(density, 512 / max(width, height))
        let result = pool.acquire(width: max(1, Int((width * scale).rounded())),
                                  height: max(1, Int((height * scale).rounded())))
        var params = EffectParams()
        let detail = Float(min(100, max(0, options.detail)) / 100)
        let softness = Float(min(100, max(0, options.softness)) / 100)
        params.a = SIMD4(Float((bounds.x - halfSize.x) * density / Double(source.width)),
                         Float((bounds.y - halfSize.y) * density / Double(source.height)),
                         Float(width * density / Double(source.width)), Float(height * density / Double(source.height)))
        params.b = SIMD4(detail, softness, 0, 0)
        fx.run("fxGenerateRelief", cb, textures: [source, result], params: params, grid: result)
        return result
    }

    /// Replace baked color and/or apply the imported matte at the source stage. This way
    /// effects, cutout, shadow coverage and the layer's own masks all see the same source.
    func prepareRelightSource(_ input: MTLTexture, layer: Layer, sourceTime: Double, density: Double,
                              cb: MTLCommandBuffer, mediaURL: (String) -> URL) -> MTLTexture {
        guard let surface = layer.activeRelight, let pool = currentPool else { return input }
        let base = relightTexture(surface.maps[.baseColor], sourceTime: sourceTime, layerID: layer.id, pass: .baseColor, mediaURL: mediaURL)
        let alpha = relightTexture(surface.maps[.alpha], sourceTime: sourceTime, layerID: layer.id, pass: .alpha, mediaURL: mediaURL)
        guard base != nil || alpha != nil else { return input }
        let scale = min(1, max(0.05, density), Double(Self.maxLayerTexture) / Double(max(input.width, input.height)))
        let out = pool.acquire(width: max(1, Int((Double(input.width) * scale).rounded())),
                               height: max(1, Int((Double(input.height) * scale).rounded())))
        var params = EffectParams()
        params.i.x = base == nil ? 0 : 1
        params.i.y = alpha == nil ? 0 : 1
        fx.run("fxRelightSource", cb, textures: [input, out, base ?? input, alpha ?? input], params: params, grid: out)
        return out
    }
}
