import Metal
import Foundation

/// One instance per boundary segment. Draw the triangle fan and its cut faces
/// in a single draw, keeping the original texture coordinates on each shard.
final class GlassRenderer {
    static let shared = GlassRenderer()
    private struct Edge {
        var endpoints: SIMD4<Float>
        var center: SIMD4<Float>
        var pose: SIMD4<Float>
    }
    private let lock = NSLock()
    private var meshes = FrameBudgetCache<GlassPane, MTLBuffer>(bytes: 3 << 20, entries: 8)
    private var pipelines = [Int:MTLRenderPipelineState]()
    private var coverage: MTLTexture?

    // Separate coverage from shading. On iPhone the multisample color buffer
    // lives only in tile memory; only the resolved pane survives this pass.
    private func coverageTarget(_ device: MTLDevice, width:Int, height:Int) -> MTLTexture? {
        guard device.supportsTextureSampleCount(4) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let coverage, coverage.width == width, coverage.height == height,
           coverage.device.registryID == device.registryID { return coverage }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,
                                                            width:width,height:height,mipmapped:false)
        desc.textureType = .type2DMultisample
        desc.sampleCount = 4
        desc.usage = .renderTarget
        #if targetEnvironment(simulator)
        // Simulator transient targets can consume host RAM. Cap the scratch surface.
        guard width*height <= 1536*1536 else { return nil }
        desc.storageMode = .private
        #else
        desc.storageMode = .memoryless
        #endif
        coverage = device.makeTexture(descriptor:desc)
        return coverage
    }

    private func resources(_ device: MTLDevice, _ pane: GlassPane, samples:Int) -> (MTLRenderPipelineState, MTLBuffer)? {
        lock.lock()
        defer { lock.unlock() }
        if pipelines[samples] == nil {
            guard let library = device.makeDefaultLibrary() else { return nil }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.rasterSampleCount = samples
            descriptor.vertexFunction = library.makeFunction(name:"glassShardVertex")
            descriptor.fragmentFunction = library.makeFunction(name:"glassShardFragment")
            let target = descriptor.colorAttachments[0]!
            target.pixelFormat = .rgba16Float
            target.isBlendingEnabled = true
            target.sourceRGBBlendFactor = .one
            target.sourceAlphaBlendFactor = .one
            target.destinationRGBBlendFactor = .oneMinusSourceAlpha
            target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipelines[samples] = try? device.makeRenderPipelineState(descriptor:descriptor)
        }
        guard let pipeline = pipelines[samples] else { return nil }
        if let found = meshes.lookup(pane) { return (pipeline,found) }
        var edges = [Edge]()
        for shard in pane.shards() {
            let center = SIMD2<Float>(shard.center)
            let vertices = shard.vertices
            for i in vertices.indices {
                let a = SIMD2<Float>(vertices[i])
                let b = SIMD2<Float>(vertices[(i+1) % vertices.count])
                let d = b-a
                let length = sqrt(d.x*d.x+d.y*d.y)
                guard length > 0.00001 else { continue }
                let boundary = (abs(d.x)<0.0001 && (a.x<0.0001 || a.x>=Float(pane.size.x)-0.0001)) ||
                               (abs(d.y)<0.0001 && (a.y<0.0001 || a.y>=Float(pane.size.y)-0.0001))
                let distance = abs((center.x-a.x)*d.y-(center.y-a.y)*d.x)/length
                edges.append(Edge(endpoints:SIMD4(a.x,a.y,b.x,b.y),
                                  center:SIMD4(center.x,center.y,distance,boundary ? 0 : 1),
                                  pose:SIMD4(Float(shard.release),Float(shard.spin),Float(shard.depth),Float(sqrt(shard.area)))))
            }
        }
        guard !edges.isEmpty else { return nil }
        let buffer = edges.withUnsafeBytes { bytes -> MTLBuffer? in
            guard let base = bytes.baseAddress else { return nil }
            return device.makeBuffer(bytes:base,length:bytes.count,options:.storageModeShared)
        }
        guard let buffer else { return nil }
        meshes.store(buffer,key:pane,cost:buffer.length)
        return (pipeline,buffer)
    }

    func render(_ ctx: EffectContext) -> MTLTexture? {
        let progress = ctx.num("progress") / 100
        guard progress > 0 else { return ctx.input }
        let output = ctx.temp()
        guard output.width == ctx.width, output.height == ctx.height else { return nil }
        let hold = ctx.effect.bool("holdGlass")
        if progress >= 1 && !hold {
            ctx.gpu.run("fxClear",ctx.cb,textures:[output],grid:output)
            return output
        }
        let size = GlassPane.V(Double(ctx.width),Double(ctx.height))
        let layer = ctx.layerPixels ?? size
        let start = ctx.layerPixelOrigin ?? (size-layer)*0.5
        let point = ctx.effect.point("origin",ctx.time)
        let anchor = start + layer * GlassPane.V(point.x,point.y)
        let pane = GlassPane(size:size,origin:anchor,spokes:Int(ctx.num("spokes").rounded()),
                             bands:Int(ctx.num("rings").rounded()),seed:Int(ctx.num("seed").rounded()),
                             branching:ctx.num("fork")/100)
        let device = ctx.gpu.device
        var surface = coverageTarget(device,width:ctx.width,height:ctx.height)
        var draw = resources(device,pane,samples:surface?.sampleCount ?? 1)
        if draw == nil, surface != nil {
            surface = nil
            draw = resources(device,pane,samples:1)
        }
        guard let (pso,buffer) = draw else { return nil }
        let descriptor = MTLRenderPassDescriptor()
        let target = descriptor.colorAttachments[0]!
        target.texture = surface ?? output
        target.loadAction = .clear
        target.clearColor = MTLClearColorMake(0,0,0,0)
        if surface != nil {
            target.resolveTexture = output
            target.storeAction = .multisampleResolve
        } else { target.storeAction = .store }
        guard let enc = ctx.cb.makeRenderCommandEncoder(descriptor:descriptor) else { return nil }
        var u = EffectParams()
        u.a = SIMD4(Float(size.x), Float(size.y), Float(anchor.x), Float(anchor.y))
        u.b = SIMD4(Float(progress),Float(ctx.num("slip")*ctx.unit),
                    Float(ctx.num("tumble") * .pi/180),Float(ctx.num("gravity")*ctx.unit))
        u.c = SIMD4(Float(ctx.num("gauge")*ctx.unit),Float(ctx.num("edge")/100),
                    Float(ctx.num("keyAngle") * .pi/180),Float(ctx.num("lens")*ctx.unit))
        u.d = ctx.effect.color("shine",ctx.time).simd
        u.i.x = hold ? 1 : 0
        enc.setRenderPipelineState(pso)
        enc.setVertexBuffer(buffer,offset:0,index:0)
        enc.setVertexBytes(&u,length:MemoryLayout<EffectParams>.stride,index:1)
        enc.setFragmentBytes(&u,length:MemoryLayout<EffectParams>.stride,index:1)
        enc.setFragmentTexture(ctx.input,index:0)
        enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:9,
                           instanceCount:buffer.length/MemoryLayout<Edge>.stride)
        enc.endEncoding()
        return output
    }
}
