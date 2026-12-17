import AVFoundation
import UIKit
@testable import AWIeffect

/// Editable test sources. Coordinates are composition pixels and times are seconds.
/// All generated media is local, including the cue track and the two source movies.
enum EditScenarioFixtures {
    static let ink = RGBA(hex: 0x10172D)
    static let brass = RGBA(hex: 0xFFBE5D)
    static let mint = RGBA(hex: 0x4CE3C0)

    static func track<T: Interpolatable>(_ a: T, _ b: T, from: Double, to: Double) -> Animated<T> {
        var v = Animated(a)
        v.keyframes = [Keyframe(time: from, value: a, interpolation: .linear), Keyframe(time: to, value: b)]
        return v
    }

    static func card(_ p: Project, _ name: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                     _ fill: RGBA, depth: Double? = nil) -> Layer {
        var source = p
        var l = source.makeLayer(name: name, content: .shape(.rectangle), size: Vec2(w, h))
        l.transform.position = Animated(Vec2(x, y))
        l.fill = Animated(fill)
        if let depth {
            l.is3D = true
            l.transform.positionZ = Animated(depth)
        }
        return l
    }

    static func title(_ p: Project, _ words: String, at y: Double, size: Double) -> Layer {
        var l = card(p, words, p.center.x, y, Double(p.width), size * 1.8, .white)
        l.content = .text
        var text = TextData(string: words, fontSize: size)
        text.fontName = "HelveticaNeue-Bold"
        text.fill = Animated(.white)
        l.text = text
        return l
    }

    /// An original cel with a dark contour and cut-paper negative spaces.
    @MainActor static func drawPilot(to url: URL, orange: Bool) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 216), format: format).image { _ in
            let dark = UIColor(red: 0.05, green: 0.1, blue: 0.20, alpha: 1)
            let trim = orange ? UIColor.orange : UIColor.systemTeal
            func polygon(_ points: [CGPoint], _ color: UIColor) {
                let path = UIBezierPath()
                path.move(to: points[0])
                for point in points.dropFirst() { path.addLine(to: point) }
                path.close()
                path.lineWidth = 4
                path.lineJoinStyle = .round
                color.setFill(); path.fill()
                dark.setStroke(); path.stroke()
            }
            func v(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            polygon([v(6,208),v(27,149),v(76,128),v(119,136),v(163,161),v(175,208)], trim)
            polygon([v(20,73),v(42,18),v(104,5),v(156,39),v(164,88),v(128,134),v(60,131)], .white)
            polygon([v(27,58),v(129,39),v(161,62),v(145,95),v(52,103)], dark)
            polygon([v(44,68),v(111,53),v(81,83),v(57,85)], trim)
            polygon([v(115,67),v(140,63),v(131,78),v(106,83)], .white)
            polygon([v(41,122),v(134,112),v(142,151),v(67,162)], dark)
            for i in 0..<8 {
                let x = CGFloat(24 + 5 * i)
                let line = UIBezierPath()
                line.move(to: v(x,198)); line.addLine(to: v(x + 17,170))
                line.lineWidth = 1.25; line.stroke()
            }
        }
        guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url)
    }

    static func montage() -> Project {
        var p = Project.new(name: "Crosswind", width: 360, height: 640, fps: 24, duration: 22, background: ink)
        p.markers = [3, 7.5, 13, 19]
        var camera = p.makeLayer(name: "Push", content: .camera, size: Vec2(1,1))
        camera.camera = CameraOptions(zoom: Animated(580))
        camera.transform.positionZ = track(-580.0, -505, from: 2, to: 19)
        camera.transform.position = track(Vec2(140,320), Vec2(201,306), from: 3, to: 19)
        var word = title(p, "CROSSWIND", at: 311, size: 49)
        word.outPoint = 3.08
        word.transform.scale = track(Vec2(84,84), Vec2(100,100), from: 0, to: 3)
        p.layers = [camera, word]
        for i in 0..<9 {
            let x = 20 + Double(i) * 40
            var shard = card(p, "Fragment \(i)", x, 310, 52, 160, i.isMultiple(of: 2) ? mint : brass)
            shard.content = .shape(.path)
            shard.path = Animated(BezierPath(vertices: [Vec2(-24, -79), Vec2(24, -31), Vec2(9,79)].map { PathVertex(point: $0) }))
            shard.inPoint = 2.94
            shard.outPoint = 3.75
            let target = Vec2(x * 1.25 - 36, i.isMultiple(of: 2) ? -100 : 750)
            shard.transform.position = track(Vec2(x,310), target, from: 3, to: 3.75)
            shard.transform.rotation = track(0.0, 38.0 * Double(i - 4), from: 3, to: 3.75)
            p.layers.append(shard)
        }
        for beat in p.markers {
            var slash = card(p, "Two-frame slash", 180, 292, 600, 9, .white)
            slash.inPoint = beat
            slash.outPoint = beat + 2 / p.fps
            slash.transform.rotation = Animated(-36)
            p.layers.append(slash)
        }
        for i in 0...1 {
            let lead = i == 0
            var cel = card(p, lead ? "Lead" : "Wing", 180, 320, 245, 294, .white, depth: lead ? -16 : 48)
            cel.content = .image(fileName: lead ? "day.png" : "night.png", pixelWidth: 180, pixelHeight: 216)
            cel.inPoint = 3
            cel.transform.position = track(lead ? Vec2(344,388) : Vec2(43,300),
                                           lead ? Vec2(243,396) : Vec2(130,217), from: 3, to: 18)
            var lamp = RelightLocalLight.starter(type: .point, size: cel.size.staticValue, number: 1)
            lamp.options.color = Animated(lead ? brass : mint)
            lamp.position = track(Vec2(-84, -60), Vec2(42,-90), from: 3, to: 18)
            cel.relight = RelightSurface(generated: GeneratedRelief(), localLights: [lamp], sceneLights: false, localFill: 50)
            p.layers.append(cel)
        }
        var disc = card(p, "Distant moon", 190, 286, 390, 390, RGBA(hex: 0x914950), depth: 105)
        disc.content = .shape(.ellipse)
        p.layers.append(disc)
        return p
    }

    static func product() -> Project {
        var p = Project.new(name: "Fold 02", width: 480, height: 320, fps: 24, duration: 14, background: ink)
        var cam = p.makeLayer(name: "Lens", content: .camera, size: Vec2(1,1))
        cam.camera = CameraOptions(zoom: Animated(630), depthOfField: true,
                                   focusDistance: track(480.0,630,from: 1,to: 5), aperture: Animated(12))
        cam.transform.positionZ = Animated(-630)
        cam.transform.position = track(Vec2(218,160), Vec2(257,160), from: 0, to: 13)
        var key = p.makeLayer(name: "Key", content: .light, size: Vec2(1,1))
        key.light = LightOptions(type: .point)
        key.light?.castsShadows = true
        key.light?.falloffRadius = Animated(960)
        key.light?.intensity = Animated(132)
        key.transform.position = Animated(Vec2(160,48))
        key.transform.positionZ = Animated(-260)
        let tilt = track(-79.0, -6, from: 1, to: 5)
        var caseback = card(p, "Hinged lid", 240, 209, 212, 146, RGBA(hex: 0x667681), depth: 0)
        caseback.transform.anchor = Animated(Vec2(0,73))
        caseback.transform.rotationX = tilt
        caseback.extrude = Animated(5)
        caseback.castsShadows = true
        var screen = card(p, "Screen", 240, 209, 196, 131, .white, depth: -4)
        screen.content = .image(fileName: "display.png", pixelWidth: 196, pixelHeight: 131)
        screen.transform.anchor = Animated(Vec2(0,73))
        screen.transform.rotationX = tilt
        screen.receivesLightOverride = false
        var base = card(p, "Matte deck", 240, 222, 214, 110, RGBA(hex: 0xBCCAD2), depth: -36)
        base.transform.rotationX = Animated(74)
        base.extrude = Animated(8)
        base.castsShadows = true
        var dial = card(p, "Chrome dial", 112, 218, 62, 62, .white, depth: -146)
        dial.content = .model
        var material = Model3DOptions()
        material.shapePath = BezierPath.ellipse(size: Vec2(62,62))
        material.color = Animated(brass)
        material.metalness = 0.94
        material.roughness = 0.2
        material.extrusion = 22
        material.yaw = track(-54.0, 18, from: 1, to: 11)
        material.pitch = Animated(28)
        material.mixModelKey = true
        material.lightIntensity = Animated(920)
        material.lightAngle = track(-40.0, 55, from: 3, to: 12)
        dial.model3D = material
        p.layers = [cam, key, dial, screen, caseback, base]
        for i in 0..<15 {
            let start = 4 + 0.16 * Double(i)
            var tile = card(p, "Slat \(i)", Double(16 + i * 32), 162, 30, 314,
                            i.isMultiple(of: 2) ? RGBA(hex: 0x324758) : RGBA(hex: 0x283647), depth: 88)
            tile.transform.rotationY = track(0.0, 180, from: start, to: start + 1.2)
            p.layers.append(tile)
        }
        return p
    }

    static func animatedSource(fps: Double, warm: Bool) -> Project {
        var p = Project.new(name: "Cel \(Int(fps))", width: 192, height: 108, fps: fps, duration: 2,
                            background: warm ? RGBA(hex: 0x9D352D) : ink)
        var subject = card(p, "Flyby", 96, 54, 83, 99, .white)
        subject.content = .image(fileName: warm ? "day.png" : "night.png", pixelWidth: 180, pixelHeight: 216)
        subject.transform.position = track(Vec2(42, 60), Vec2(146, 49), from: 0, to: 2)
        p.layers.append(subject)
        for i in 0..<6 {
            let y = Double(i * 19 + 6)
            var line = card(p, "Streak", 96, y, 88, 2, warm ? brass : mint)
            line.transform.position = track(Vec2(214, y), Vec2(-10, y), from: 0, to: 2)
            p.layers.append(line)
        }
        return p
    }

    static func music() -> Project {
        var p = Project.new(name: "Switchback", width: 192, height: 108, fps: 60, duration: 16, background: ink)
        p.markers = (1...15).map { Double($0) }
        var hit = card(p, "Held cut", 96, 54, 192, 108, .white)
        hit.inPoint = 5
        hit.outPoint = 5 + 3 / p.fps
        p.layers.append(hit)
        for i in 0..<8 {
            let start = Double(2 * i)
            let name = i.isMultiple(of: 2) ? "cel24.mp4" : "cel30.mp4"
            var shot = p.makeLayer(name: "Cut \(i)", content: .video(fileName: name, pixelWidth: 192, pixelHeight: 108,
                                                                       hasAudio: false), size: Vec2(192,108))
            shot.inPoint = start
            shot.outPoint = start + 2
            if i == 2 {
                var remap = track(0.0, 0.8, from: 4, to: 5)
                remap.keyframes[1].interpolation = .hold
                remap.insertKeyframe(Keyframe(time: 5.25, value: 0.8, interpolation: .linear))
                remap.insertKeyframe(Keyframe(time: 6, value: 1.94))
                shot.timeRemap = remap
                shot.transform.rotation = track(-6.0, 0, from: 5.05, to: 5.25)
            }
            p.layers.append(shot)
        }
        let audio = p.makeLayer(name: "Click score", content: .audio(fileName: "cues.wav", duration: 16), size: Vec2(1,1))
        p.layers.append(audio)
        return p
    }

    /// A short 880 Hz sync pulse at each integer second. Use decoded samples to
    /// distinguish an aligned soundtrack from one padded with silence.
    static func score(to url: URL) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2),
              let bar = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000),
              let data = bar.floatChannelData else { throw CocoaError(.fileWriteUnknown) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        bar.frameLength = 48000
        for i in 0..<48000 {
            let value: Float = i < 2400 ? 0.32 * sinf(Float(i) * 2 * .pi * 880 / 48000) : 0
            data[0][i] = value
            data[1][i] = value
        }
        for _ in 0..<16 { try file.write(from: bar) }
    }

    static func longEdit(aep: Project, xml: Project) -> Project {
        var p = Project.new(name: "Signal archive", width: 320, height: 180, fps: 30, duration: 180, background: ink)
        p.markers = [0.5, 90.5, 164, 179.5]
        p.precomps = [aep, xml]
        for (child, start) in [(aep,0.0),(xml,90.0)] {
            var l = p.makeLayer(name: child.name, content: .precomp(id: child.id),
                                size: Vec2(Double(child.width),Double(child.height)))
            l.inPoint = start
            l.outPoint = start + min(2,child.duration)
            let scale = 100 * min(320 / Double(child.width),180 / Double(child.height))
            l.transform.scale = Animated(Vec2(scale,scale))
            p.layers.append(l)
        }
        var tag = title(p, "SIGNAL ARCHIVE", at: 156, size: 17)
        tag.transform.position = track(Vec2(120,156), Vec2(200,156), from: 0, to: 180)
        var art = card(p, "Bound portrait", 160, 74, 112, 134, .white)
        art.content = .image(fileName: "restored.png", pixelWidth: 180, pixelHeight: 216)
        art.masks = [LayerMask(path: Animated(.ellipse(size: Vec2(110,130))))]
        let bone = ArtworkBone(name: "Spine", start: Vec2(0,54), end: Vec2(0,-44))
        var rig = ArtworkRig(bones: [bone])
        rig.bind(halfSize: Vec2(56,67), artworkID: art.id, detail: 16, radius: nil, amount: 1)
        art.artworkRig = rig
        art.transform.rotation = track(-9.0, 9, from: 0, to: 180)
        var cue = p.makeLayer(name: "Tail cue", content: .audio(fileName: "cues.wav", duration: 16), size: Vec2(1,1))
        cue.inPoint = 164
        p.layers += [tag, art, cue]
        return p
    }
}
