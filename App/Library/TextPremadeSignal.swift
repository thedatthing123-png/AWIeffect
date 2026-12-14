import Foundation

extension TextPremadeMotion {
    static let signal: [TextPreset] = [
        clip("font-crash", "Font Crash", "Glitch", effects: { s,d in fx("awi.lineHold", [
            "source": .number(Animated(41)), "position": pulse(s,d,[(0,21),(0.33,55),(0.53,32),(0.75,77),(1,86)]),
            "height": .number(Animated(28)), "skew": pulse(s,d,[(0,-29),(0.27,22),(0.46,-24),(1,0)],cut:true),
            "mix": pulse(s,d,[(0,0),(0.12,86),(0.34,23),(0.50,67),(0.79,12),(1,0)],cut:true)
        ]) }, font: cuts(["Menlo-Bold","Baskerville-Bold","AvenirNext-Heavy","CourierNewPS-BoldMT"],
                          [(0,-1),(0.12,0),(0.25,2),(0.41,1),(0.51,3),(0.64,0),(0.78,-1),(1,-1)]),
             [move([(0,0,0),(0.15,-11,-3),(0.34,8,0),(0.55,0,5),(1,0,0)]), opacity([(0,100),(0.27,59),(0.37,100),(0.64,83),(1,100)],hold:true)]),
        clip("boot-font", "Boot Screen Font Cut", "Glitch", span: 0.52, order: .shuffled,
             font: cuts(["CourierNewPSMT","Menlo-Bold","HelveticaNeue-CondensedBlack"],[(0,0),(0.33,1),(0.65,2),(1,-1)]),
             [number(\.scramble,[(0,100),(0.55,26),(1,0)],hold:true), opacity([(0,9),(0.44,94),(1,100)]), space([(0,12),(1,0)])]),
        clip("missing-sync", "Missing Sync", "Glitch", effects: { s,d in fx("awi.syncRoll", [
            "mix": pulse(s,d,[(0,0),(0.13,100),(0.76,78),(1,0)]),
            "speed": .number(Animated(0)), "offset": pulse(s,d,[(0,0),(0.21,34),(0.49,-24),(0.68,6),(1,0)],cut:true),
            "phaseGap": pulse(s,d,[(0,0),(0.3,51),(0.55,-22),(1,0)],cut:true)
        ]) }, [size([(0,100,100),(0.27,123,74),(0.56,83,134),(1,100,100)]), opacity([(0,93),(0.51,71),(0.63,100)],hold:true)]),
        clip("plate-shift", "Plate Shift Headline", "Glitch", effects: { s,d in fx("awi.inkOverprint", [
            "offsetX": pulse(s,d,[(0,0),(0.30,8),(0.48,-12),(1,0)],cut:true), "pitch": .number(Animated(3)),
            "mix": pulse(s,d,[(0,0),(0.18,83),(0.62,61),(1,0)])
        ]) }, [move([(0,0,0),(0.21,1,3),(0.45,8,-3),(1,0,0)]), size([(0,100,100),(0.35,108,91),(1,100,100)])]),
        clip("crossed-register", "Crossed Register", "Glitch", unit: .lines, span: 0.31,
             [number(\.skew,[(0,0),(0.18,38),(0.35,-33),(0.72,21),(1,0)],hold:true), opacity([(0,100),(0.25,44),(0.5,100),(0.78,84),(1,100)],hold:true), space([(0,0),(0.40,-8),(1,0)])]),
        clip("mask-failure", "Mask Failure", "Glitch", span: 0.55, order: .edgesIn,
             [number(\.outline,[(0,0),(0.23,11),(0.47,4),(0.63,0)],hold:true), number(\.fillOpacity,[(0,100),(0.23,13),(0.47,44),(1,100)],hold:true), size([(0,100,100),(0.34,74,131),(1,100,100)])]),
        clip("corrupt-index", "Corrupt Index", "Glitch", unit: .words, span: 0.33,
             [number(\.characterOffset,[(0,0),(0.17,-16),(0.35,5),(0.62,12),(0.86,0)],hold:true), turn([(0,0),(0.21,12),(0.61,-14),(1,0)]), opacity([(0,93),(0.33,46),(0.89,100)])]),
        clip("saturated-receiver", "Saturated Receiver", "Glitch", effects: { s,d in fx("awi.sortBands",[
            "length": .number(Animated(27)), "threshold": .number(Animated(8)), "axis": .choice(1),
            "mix": pulse(s,d,[(0,0),(0.36,95),(0.57,56),(1,0)])
        ]) }, [color([(0,0xF2DFC1),(0.29,0xB5FFF1),(0.57,0x965EF7),(1,0xF3E9D9)]), move([(0,0,0),(0.48,19,-8),(1,0,0)])]),
        clip("type-splice", "Type Splice", "Glitch",
             font: cuts(["Georgia-BoldItalic","HelveticaNeue-CondensedBlack","GillSans-Bold"],
                        [(0,-1),(0.18,0),(0.37,1),(0.67,2),(0.84,-1),(1,-1)]),
             [number(\.fillOpacity,[(0,100),(0.26,23),(0.39,100),(1,100)],hold:true), size([(0,100,100),(0.36,124,92),(1,100,100)])]),
        clip("phase-damage", "Phase Damage", "Glitch", effects: { s,d in fx("ae.waveWarp", [
            "height": pulse(s,d,[(0,0),(0.23,24),(0.49,3),(0.61,16),(1,0)]), "width": .number(Animated(29)),
            "speed": .number(Animated(0)), "phase": pulse(s,d,[(0,0),(0.46,190),(1,430)])
        ]) }, [move([(0,0,0),(0.29,17,0),(0.66,-7,5),(1,0,0)]), opacity([(0,100),(0.32,62),(0.51,100)])]),
        clip("dropout-row", "Dropout Row", "Glitch", unit: .lines, span: 0.52, order: .shuffled,
             [move([(0,1,0),(0.11,-24,0),(0.37,13,0),(0.47,-4,6),(1,0,0)]), opacity([(0,100),(0.28,12),(0.47,89),(0.62,100)],hold:true)]),
        clip("soft-buffer", "Soft Buffer Retry", "Glitch", span: 0.23, order: .reverse,
             [blur([(0,0),(0.19,17),(0.37,2),(0.6,11),(1,0)]), number(\.scramble,[(0,0),(0.22,81),(0.62,53),(1,0)],hold:true), number(\.hueShift,[(0,0),(0.48,114),(1,0)])]),
        clip("headline-static", "Headline Static", "Glitch",
             font: cuts(["AvenirNext-UltraLight","HelveticaNeue-CondensedBlack","Georgia-Bold"],[(0,0),(0.36,1),(0.53,2),(0.67,0),(0.82,-1),(1,-1)]),
             [move([(0,0,0),(0.31,0,-11),(0.65,6,12),(1,0,0)]), number(\.strokeWidth,[(0,0),(0.37,5),(0.63,1),(1,0)])]),
        clip("xerox-jump", "Xerox Jump", "Glitch", unit: .words, span: 0.22,
             [color([(0,0xDDCCB8),(0.19,0x412D22),(0.42,0xCB422D),(0.75,0xEAE1D5)],hold:true), size([(0,100,100),(0.24,122,79),(0.56,84,123),(1,100,100)]), turn([(0,0),(0.62,12),(1,0)])]),
        clip("redial", "Redial Glitch", "Glitch", span: 0.61, order: .centerOut,
             [number(\.characterOffset,[(0,6),(0.21,19),(0.4,-7),(0.82,0)],hold:true), opacity([(0,20),(0.43,87),(0.64,47),(1,100)],hold:true), move([(0,11,3),(0.4,-4,1),(1,0,0)])]),
        clip("after-image-cuts", "After-image Font Cuts", "Glitch", effects: { s,d in fx("awi.ghost",[
            "opacity": pulse(s,d,[(0,0),(0.24,34),(0.46,12),(0.58,26),(1,0)]),
            "scale": pulse(s,d,[(0,100),(0.37,116),(0.71,128),(1,140)]), "invert": .number(Animated(61))
        ]) }, font: cuts(["Baskerville-BoldItalic","Menlo-Bold","GillSans-Bold"],[(0,-1),(0.18,2),(0.4,0),(0.51,1),(0.71,2),(0.88,-1),(1,-1)]),
             [space([(0,0),(0.25,9),(0.48,-5),(1,0)]), turn([(0,0),(0.3,4),(0.53,-6),(1,0)])])
    ]
}
