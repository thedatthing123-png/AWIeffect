import Foundation

// Independent, deterministic simplex field. The project stores controls and
// seeds, not the source app's permutation table, so noise parity is approximate.
enum AMSourceMotion {
    private static func corner(_ i: Int, _ j: Int, _ k: Int, _ x: Double, _ y: Double, _ z: Double, _ radius: Double) -> Double {
        let a = radius - x*x - y*y - z*z
        guard a > 0 else { return 0 }
        var h = UInt32(truncatingIfNeeded: i) &* 374761393
        h &+= UInt32(truncatingIfNeeded: j) &* 668265263
        h &+= UInt32(truncatingIfNeeded: k) &* 2246822519
        h = (h ^ (h >> 13)) &* 1274126177
        let g = (h ^ (h >> 16)) % 12
        let u = g < 8 ? x : y
        let v = g < 4 ? y : z
        return a*a*a*a * ((g & 1 == 0 ? u : -u) + (g & 2 == 0 ? v : -v))
    }

    static func noise(_ x: Double, _ y: Double, _ z: Double? = nil) -> Double {
        guard abs(x)<1e12, abs(y)<1e12, abs(z ?? 0)<1e12 else { return 0 }
        if let z {
            let skew = (x+y+z)/3
            let i = Int(floor(x+skew)), j = Int(floor(y+skew)), k = Int(floor(z+skew))
            let s = Double(i+j+k)/6
            let a = x-Double(i)+s, b = y-Double(j)+s, c = z-Double(k)+s
            let rx = (a>=b ? 1 : 0) + (a>=c ? 1 : 0)
            let ry = (b>a ? 1 : 0) + (b>=c ? 1 : 0)
            let rz = 3-rx-ry
            var sum = 0.0
            for n in 0...3 {
                let u = rx+n>=3 ? 1 : 0, v = ry+n>=3 ? 1 : 0, w = rz+n>=3 ? 1 : 0
                let h = Double(n)/6
                sum += corner(i+u,j+v,k+w,a-Double(u)+h,b-Double(v)+h,c-Double(w)+h,0.6)
            }
            return sum*32
        }
        let skew = (x+y)*0.3660254037844386
        let i = Int(floor(x+skew)), j = Int(floor(y+skew))
        let g = 0.21132486540518713, s = Double(i+j)*g
        let a = x-Double(i)+s, b = y-Double(j)+s
        let u = a>b ? 1 : 0, v = 1-u
        let first = corner(i,j,0,a,b,0,0.5)
        let next = corner(i+u,j+v,0,a-Double(u)+g,b-Double(v)+g,0,0.5)
        return 70*(first+next+corner(i+1,j+1,0,a-1+2*g,b-1+2*g,0,0.5))
    }

    static func shake(_ e: EffectInstance, _ t: Double) -> (Double,Double,Double) {
        let origin = e.imported?.phaseOrigin ?? 0
        let phase = EffectRate.phase(e,key:"freq",time:t,range:0...16,fallback:2,origin:origin)
        let u = phase*(e.imported?.rateScale ?? 1)+e.number("evolution",t)
        let seed = e.number("seed",t), magnitude = e.number("mag",t)
        let angle = e.number("angle",t) * .pi/180
        let x = magnitude * noise(u,seed*49235.319798)
        let y = magnitude * e.number("slack",t) * noise(u+7468.329,seed*19337.940385)
        let z = e.number("zshake",t) * noise(u+14192.277,seed*71401.168533)
        return (x*cos(angle)-y*sin(angle),x*sin(angle)+y*cos(angle),z)
    }

    static func displacement(_ e: EffectInstance, _ t: Double, _ pos: Vec2) -> Vec2 {
        let scatter = e.number("scatter",t), seed = e.number("seed",t)
        let x = pos.x*scatter/50, y = pos.y*scatter/500, u = e.number("evolution",t)
        return Vec2(noise(x+seed*54623.245,y,u+seed*49235.319798),
                    noise(x,y+seed*8723.5647,u+7468.329+seed*19337.940385))*e.number("mag",t)
    }

    static func factors(_ e: EffectInstance, _ t: Double) -> Vec2 {
        let scale = e.number("scale",t), damping = e.number("damp",t)
        switch e.choice("axis") {
        case 0: return Vec2(scale,1)
        case 1: return Vec2(1,scale)
        case 2: return Vec2(scale,scale*damping)
        default: return Vec2(scale,1-(scale-1)*damping)
        }
    }
}

extension EffectRegistry {
    static let xmlDisplace = EffectDefinition(id:"source.am.random-displacement.v2",name:"Random Displacement",category:.motion,aeMatchNames:[],
        summary:"Displace with a seeded field sampled at the layer location and evolution.",
        params:[.number("mag","Magnitude",50,0,2000,unit:" px"),.number("evolution","Evolution",0,0,2000,step:0.01),
                .number("seed","Seed",0,0,5,step:0.01),.number("scatter","Scatter",0.5,0,2,step:0.01)],
        stage:.transform { e,t in let v = AMSourceMotion.displacement(e,t,.zero); return (v.x,v.y,0,1) })

    static let xmlShake = EffectDefinition(id:"source.am.auto-shake.v1", name:"Auto-Shake", category:.motion, aeMatchNames:[],
        summary:"Alight Motion movement with directional slack and independent depth. The random path is approximate.",
        params:[.number("mag","Magnitude",50,0,2000,unit:" px"),.number("freq","Frequency",2,0,16,step:0.01,unit:" Hz"),
                .number("evolution","Evolution",0,0,2000,step:0.01),.number("seed","Seed",0,0,5,step:0.01),
                .angle("angle","Angle",45),.number("slack","Slack",0.25,0,1,step:0.01),
                .number("zshake","Z Shake",0,0,2000,unit:" px")],
        stage:.transform { e,t in let v = AMSourceMotion.shake(e,t); return (v.0,v.1,0,1) })

    static let xmlScale = EffectDefinition(id:"source.am.scale-assist.v1",name:"Scale Assist",category:.motion,aeMatchNames:[],
        summary:"Scale one axis, both axes, or stretch one while compressing the other.",
        params:[.choice("axis","Axis",["X","Y","X,Y","X,-Y"],3),
                .number("scale","Scale",1,0,1000,step:0.001),.number("damp","Damping",1,0,1000,step:0.01)],
        stage:.transform { e,t in (0,0,0,AMSourceMotion.factors(e,t).x) })
}
