import Foundation

/// Browser-only studies. The linked plates and animation keys are never
/// inserted into the working composition or carried by a pasted effect.
enum EffectPlates {
    static func referenceTitle(_ id: String) -> String {
        switch id {
        case LandmarkMorph.id: return "Destination"
        case "awi.projectedLight": return "Light Mask"
        case "awi10.volumetricBeam": return "Shaft Blocker"
        case "awi.fogBank", "awi.depthHoldout", "awi.depthDefocus", "awi.reliefParallax": return "Depth Map"
        case "awi.normalSelector": return "Normal Map"
        case "awi.velocityBlur": return "Velocity Map"
        case "awi.coordinateRemap": return "Coordinate Map"
        case "awi.channelSplice": return "Channel Donor"
        case "awi.frequencyGraft": return "Detail Plate"
        case "awi.blendRanges": return "Underlying Plate"
        case "awi.surroundSpill": return "Background Plate"
        case "awi.bracketFusion": return "Second Exposure"
        case "awi.radiancePanel": return "Emission Plate"
        case "awi.coverageBoolean": return "Second Matte"
        case "awi.trimapResolve": return "Trimap"
        case "awi.screenPeel": return "Clean Plate"
        case "awi.dualBacking": return "Second Plate"
        case "awi.idCoverage": return "ID Pass"
        case "awi.guidedCoverage": return "Rough Mask"
        case "awi.undoOver": return "Overlay"
        default: return "Layer"
        }
    }

    private static let size = Vec2(360,360)
    private static func canvas(_ name: String) -> Project {
        Project.new(name: name, width: 360, height: 360, fps: 30, duration: 2, background: RGBA(0,0,0,0))
    }

    private static func title(_ text: String, _ y: Double, _ pt: Double, _ color: RGBA, in art: inout Project) {
        var l = art.makeLayer(name: text, content: .text, size: Vec2(352,pt * 1.65))
        l.transform.position = Animated(Vec2(180,y))
        var face = TextData(string: text, fontName: "HelveticaNeue-CondensedBlack", fontSize: pt)
        face.fill = Animated(color)
        l.text = face
        art.layers.insert(l, at: 0)
    }

    private static func backing(_ color: RGBA, in art: inout Project) {
        // Transparent precomp backgrounds are intentional in the renderer.
        var layer = art.makeLayer(name: "Backing", content: .solid, size: size)
        layer.fill = Animated(color)
        art.layers.append(layer)
    }

    private static func portrait(in art: inout Project) {
        var image = art.makeLayer(name: "Portrait", content: .image(fileName: "preview", pixelWidth: 720,
                                                                     pixelHeight: 720), size: Vec2(720,720))
        image.transform.scale = Animated(Vec2(50,50))
        art.layers.append(image)
    }

    private static func examplePair(_ id: String) -> (Project, Project) {
        var photo = canvas("First Plate"), ref = canvas(referenceTitle(id))
        let ink = RGBA(hex: 0x111429), cream = RGBA(hex: 0xFFF3CD)
        if id == "awi.undoOver" {
            portrait(in: &photo)
            title("PRINT",180,114,cream,in: &photo)
            title("PRINT",180,114,cream,in: &ref)
            photo.layers[0].transform.opacity = Animated(68.0)
            ref.layers[0].transform.opacity = Animated(68.0)
        } else if id == "awi.dualBacking" {
            backing(.black, in: &photo)
            backing(.white, in: &ref)
            for y in [123.0,235.0] {
                let top = y < 180
                let word = top ? "EAST" : "SIDE"
                let color = top ? cream : RGBA(hex: 0xFE705C)
                title(word, y, 125, color, in: &photo)
                title(word, y, 125, color, in: &ref)
                let opacity = top ? 100.0 : 68.0
                photo.layers[0].transform.opacity = Animated(opacity)
                ref.layers[0].transform.opacity = Animated(opacity)
            }
        } else {
            backing(ink, in: &photo)
            backing(.black, in: &ref)
            let guided = id == "awi.guidedCoverage"
            for index in 0...2 {
                let y = 76 + Double(index) * 104
                let colors = [RGBA(hex: 0x7D84DE), cream, RGBA(hex: 0xFF6551)]
                title("TEN",y,126,colors[index],in: &photo)
                if guided {
                    if index == 1 { title("TEN", y + 2, 124, .white, in: &ref) }
                } else {
                    let ids = [RGBA(0,1,0), RGBA(1,0,0), RGBA(0,0,1)]
                    title("TEN", y, 126, ids[index], in: &ref)
                }
            }
        }
        return (photo,ref)
    }

    private static func night() -> Project {
        var art = canvas("Night service")
        backing(RGBA(hex: 0x080B16), in: &art)
        // A receding pair of runway lights makes the off-axis pupil shape
        // and separation at a single bright point easy to read.
        for i in 0..<6 {
            let depth = Double(i)/5
            let scale = 1 / (1 + depth * 3.1)
            let diameter = 4 + scale * 14
            for sign in [-1.0,1.0] {
                var lamp = art.makeLayer(name: "Approach", content: .shape(.ellipse), size: Vec2(diameter,diameter))
                lamp.fill = Animated(sign < 0 ? RGBA(hex: 0xFFDBA0) : RGBA(hex: 0xBAF6FF))
                lamp.transform.position = Animated(Vec2(180 + sign * 144 * scale, 145 + 165 * scale))
                art.layers.insert(lamp, at: 0)
            }
        }
        title("NIGHT", 112, 82, .white, in: &art)
        return art
    }

    static func example(_ input: EffectInstance) -> Project? {
        var effect = input
        let id = effect.typeID
        var p = canvas("Study")
        var art: Project
        if EffectRegistry.compLabReferenceIDs.contains(id) {
            let (a,b) = examplePair(id)
            art = a
            p.background = RGBA(hex: 0x326761)
            var linked = p.makeLayer(name: b.name, content: .precomp(id: b.id), size: size)
            linked.isVisible = false
            p.precomps = [b]
            p.layers = [linked]
            effect.text = ["layer":linked.id.uuidString]
            if id == "awi.guidedCoverage" {
                effect.params["channel"] = .choice(1)
                effect.params["radius"] = .number(Animated(5))
            }
        } else if id == "awi.contourRetreat" {
            art = canvas("Counterforms")
            title("ECHO", 180, 121, RGBA(hex: 0xFFDB9C), in: &art)
            effect.params["detail"] = .toggle(false)
            effect.params["reach"] = .number(Animated(8))
            effect.params["bias"] = .number(Animated(16))
            p.background = RGBA(hex: 0x30203F)
        } else if ["awi.diffractionGrating", "awi.axiconHalo", "awi.lensComa", "awi.catEyeBokeh"].contains(id) {
            art = night()
            if id == "awi.diffractionGrating" {
                effect.params["distance"] = .number(Animated(88))
                effect.params["intensity"] = .number(Animated(160))
            }
        } else { return nil }
        p.precomps.append(art)
        var source = p.makeLayer(name: art.name, content: .precomp(id: art.id), size: size)
        source.effects = [effect]
        p.layers.insert(source, at: 0)
        return p
    }
}
