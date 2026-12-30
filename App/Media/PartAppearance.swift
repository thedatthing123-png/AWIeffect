/// A cheap identity veto for similarly shaped parts. Only high-coverage
/// samples from inside the selected part count. Global camera motion,
/// uniform exposure changes and transparent pixels cannot add a vote.
struct PartAppearance {
    private let rg: Int
    private let bg: Int
    private let light: Int
    private let spread: Int

    init?(rgba: [UInt8], includes: (Int, Int) -> Bool) {
        guard rgba.count == 32*24*4 else { return nil }
        var count = 0, r = 0, g = 0, b = 0, light = 0, square = 0
        for y in 0..<24 {
            for x in 0..<32 where includes(x, y) {
                let i = (y*32+x)*4
                guard rgba[i+3] >= 224 else { continue }
                let red = Int(rgba[i]), green = Int(rgba[i+1]), blue = Int(rgba[i+2])
                r += red; g += green; b += blue
                let value = (red + 2*green + blue)/4
                light += value
                square += value*value
                count += 1
            }
        }
        guard count >= 18 else { return nil }
        self.rg = (r-g)/count
        self.bg = (b-g)/count
        self.light = light/count
        self.spread = max(0, square/count - self.light*self.light)
    }

    func conflicts(last: Self?, anchor: Self?) -> Bool {
        guard let last, let anchor else { return false }
        func distinct(_ other: Self, chroma: Int, brightness: Int) -> Bool {
            let u = rg - other.rg, v = bg - other.bg
            let colorDistance = u*u + v*v
            if colorDistance > chroma*chroma { return true }
            let delta = abs(light - other.light)
            // A strong brightness jump alone may be a light sweep. Require
            // a changed contrast distribution or a second colour cue as well.
            let contrastShift = max(spread,other.spread) > 4*min(spread,other.spread) + 600
            if delta > brightness && (colorDistance > 28*28 || contrastShift) { return true }
            // For monochrome artwork veto a flat black/white part swap.
            return spread < 1600 && other.spread < 1600 && delta > 140
        }
        return distinct(last, chroma: 50, brightness: 45) && distinct(anchor, chroma: 66, brightness: 59)
    }
}
