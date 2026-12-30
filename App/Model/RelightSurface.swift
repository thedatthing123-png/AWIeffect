import Foundation

enum RelightPass: String, Codable, CaseIterable, Identifiable {
    case baseColor, alpha, normal, depth
    var id: String { rawValue }
    var title: String {
        switch self {
        case .baseColor: return "Base Color"
        case .alpha: return "Alpha"
        case .normal: return "Normals"
        case .depth: return "Depth"
        }
    }
    var icon: String {
        switch self {
        case .baseColor: return "paintpalette"
        case .alpha: return "circle.lefthalf.filled"
        case .normal: return "arrow.up.right"
        case .depth: return "square.3.layers.3d"
        }
    }
}

struct RelightMedia: Codable, Equatable {
    var file: String
    var name: String
    var isVideo: Bool
    var estimatedDepth: Bool? = nil
    /// Existing passes can outlive a slow-motion bake of their source.
    var sourceTimeScale: Double? = nil

    func time(for sourceTime: Double) -> Double {
        guard isVideo, let scale = sourceTimeScale, scale.isFinite, scale > 0 else { return sourceTime }
        return sourceTime * scale
    }

    var usesEstimatedDepth: Bool { estimatedDepth ?? (name == "Estimated Depth") }
}

enum RelightPreview: UInt32, Codable, Equatable {
    case depth = 1, normals, matte, split, baseColor, rawDepth, diffuse, specular
}

struct GeneratedRelief: Codable, Equatable {
    var detail = 45.0
    var softness = 45.0
}

struct RelightLocalLight: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var position: Animated<Vec2>
    var elevation: Animated<Double>
    var target = Animated(Vec2.zero)
    var options: LightOptions
    var enabled = true

    static func starter(type: LightType, size: Vec2, number: Int) -> Self {
        let extent = max(10, min(abs(size.x), abs(size.y)))
        let name = number == 1 ? "Key Light" : "\(type.title) \(number)"
        let position = Vec2(-abs(size.x) * 0.22, -abs(size.y) * 0.20)
        let elevation = Animated(max(25, extent * 0.4))
        let options = LightOptions(type: type, color: Animated(RGBA(1, 0.93, 0.84)), intensity: Animated(125),
                                   coneAngle: Animated(85))
        return Self(name: name, position: Animated(position), elevation: elevation, options: options)
    }

    mutating func traverse(_ visit: inout AnimationTraversal) {
        visit.apply(&position)
        visit.apply(&elevation)
        visit.apply(&target)
        visit.apply(&options.color)
        visit.apply(&options.intensity)
        visit.apply(&options.falloffRadius)
        visit.apply(&options.fadeDistanceTrack)
        visit.apply(&options.coneAngle)
        visit.apply(&options.coneFeather)
        visit.apply(&options.shadowSpread)
    }
}

struct RelightSurface: Codable, Equatable {
    var maps: [RelightPass: RelightMedia] = [:]
    var enabled = true
    var depth = 45.0
    var normalStrength = 100.0
    var roughness = 62.0
    var specular = 25.0
    var invertDepth = false
    var flipNormalY = false
    var reliefShadows = true
    var generated: GeneratedRelief? = nil
    var lightWrap: Double? = nil
    var inkProtection: Double? = nil
    var reliefOcclusion: Double? = nil
    var preview: RelightPreview? = nil
    var splitPosition: Double? = nil
    var localLights: [RelightLocalLight]? = nil
    var sceneLights: Bool? = nil
    var localFill: Double? = nil
    var depthRange: Double? = nil
    var edgeRefinement: Double? = nil
    var reliefSoftness: Double? = nil
    var depthCleanup: Double? = nil
    /// Missing in saved projects, which retain their original gradient estimator.
    var formSmoothing: Double? = 0.72

    var usesSceneLights: Bool { sceneLights ?? (localLights == nil) }

    var hasSurface: Bool { generated != nil || !maps.isEmpty || preview != nil }
}

extension Layer {
    var isRelightContainer: Bool {
        if isGroup { return true }
        if case .precomp = content { return true }
        return false
    }

    var supportsRelight: Bool {
        if case .video = content { return true }
        return isImage || isRelightContainer
    }

    var activeRelight: RelightSurface? {
        guard supportsRelight, let surface = relight, surface.enabled, surface.hasSurface else { return nil }
        return surface
    }

    /// Both lighting inspectors edit the switch that actually routes the scene lights.
    /// Bypassing Relight restores the original layer preference.
    var receivesSceneLight: Bool {
        get { activeRelight?.usesSceneLights ?? receivesLight }
        set {
            if activeRelight != nil { relight?.sceneLights = newValue }
            else { receivesLightOverride = newValue }
        }
    }
}
