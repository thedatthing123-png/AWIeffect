import Foundation

extension TextPremadeMotion {
    static let typography: [TextPreset] = [
        clip("carbon-type", "Carbon Typewriter", "Typewriter", span: 0.79,
             [opacity([(0,0),(0.11,100)],hold:true), move([(0,0,-2),(0.19,4,3),(0.47,0,0)]), number(\.strokeWidth,[(0,0),(0.19,2),(0.64,0)])]),
        clip("newswire", "Newswire Words", "Typewriter", unit: .words, span: 0.82,
             [opacity([(0,0),(0.14,100)],hold:true), space([(0,10),(0.44,2),(1,0)]), number(\.fillOpacity,[(0,63),(1,100)])]),
        clip("receipt-print", "Receipt Feed", "Typewriter", unit: .lines, span: 0.63,
             [move([(0,0,19),(0.24,0,7),(0.38,0,0)]), opacity([(0,0),(0.37,100)],hold:true), size([(0,100,112),(1,100,100)])]),
        clip("dial-decoder", "Dial Decoder", "Typewriter", span: 0.38, order: .reverse,
             [number(\.characterOffset,[(0,11),(0.18,7),(0.35,-4),(0.55,2),(0.74,0)],hold:true), number(\.fillOpacity,[(0,15),(0.44,61),(1,100)])]),
        clip("terminal-backspace", "Terminal Backspace", "Typewriter", span: 0.72, order: .reverse,
             [opacity([(0,100),(0.50,0),(0.56,100),(1,0)],hold:true), move([(0,0,0),(0.49,-10,0),(0.56,0,0),(1,0,0)])]),
        clip("compositor-pegs", "Compositor Pegs", "Typewriter", span: 0.64, order: .centerOut,
             [opacity([(0,0),(0.23,100)],hold:true), size([(0,115,42),(0.32,93,123),(1,100,100)]), turn([(0,-11),(0.41,7),(1,0)])]),
        clip("ticker-index", "Ticker Index", "Typewriter", unit: .words, span: 0.49, order: .shuffled,
             [opacity([(0,14),(0.24,52),(0.43,100)],hold:true), number(\.scramble,[(0,100),(0.52,39),(0.7,0)],hold:true), space([(0,7),(1,0)])]),
        clip("outline-transcript", "Outline Transcript", "Typewriter", span: 0.57,
             [number(\.outline,[(0,1),(0.26,4),(0.68,0)]), number(\.fillOpacity,[(0,0),(0.48,58),(1,100)]), opacity([(0,0),(0.15,100)],hold:true)]),
        clip("roman-cuts", "Roman to Mono", "Typewriter",
             font: cuts(["Baskerville-Bold","Menlo-Bold","AvenirNext-Heavy"],[(0,0),(0.31,1),(0.68,2),(1,-1)]),
             [space([(0,12),(0.3,5),(0.53,-2),(1,0)]), opacity([(0,53),(0.26,100)])]),
        clip("proofreader", "Proofreader Strike", "Typewriter", unit: .words, span: 0.48, order: .edgesIn,
             [number(\.strokeWidth,[(0,2),(0.25,9),(0.39,2),(1,0)]), number(\.skew,[(0,14),(0.42,-12),(1,0)]), opacity([(0,0),(0.21,100)],hold:true)]),
        clip("film-captions", "Frame-Count Captions", "Typewriter", unit: .lines, span: 0.69,
             [opacity([(0,0),(0.31,100)],hold:true), blur([(0,7),(0.55,1),(1,0)]), space([(0,14),(0.62,5),(1,0)])]),
        clip("split-caption", "Split Caption Assembly", "Typewriter", span: 0.53, order: .centerOut,
             [move([(0,-34,5),(0.56,4,0),(1,0,0)]), opacity([(0,0),(0.41,66),(0.49,100)],hold:true), number(\.fillOpacity,[(0,27),(1,100)])]),
        clip("office-stamp", "Office Stamp", "Typewriter", unit: .words, span: 0.62,
             [opacity([(0,0),(0.15,89),(0.28,100)],hold:true), size([(0,158,130),(0.23,83,100),(1,100,100)]), turn([(0,11),(1,0)])]),
        clip("quiet-log", "Quiet Log Lines", "Typewriter", unit: .lines, span: 0.72, order: .reverse,
             [opacity([(0,0),(0.19,76),(0.58,100)]), move([(0,12,0),(0.3,3,0),(1,0,0)]), number(\.fillOpacity,[(0,15),(1,100)])])
    ]

    static let accents: [TextPreset] = [
        clip("amber-sweep", "Amber Sweep Title", "Emphasis", effects: sweep(58,27,0xFFB96E),
             [size([(0,100,100),(0.48,105,107),(1,100,100)]), space([(0,0),(0.46,2),(1,0)])]),
        clip("steel-rake", "Steel Rake", "Emphasis", effects: sweep(28,-58,0xC9D8FF,peak:175),
             [blur([(0,3),(0.29,0),(0.76,0),(1,2)]), number(\.skew,[(0,-8),(0.54,10),(1,0)])]),
        clip("chorus-color", "Chorus Color Hit", "Lyric", unit: .words, span: 0.37,
             [color([(0,0xE7E6E8),(0.21,0xFFB071),(0.72,0xFFE0AE),(1,0xE7E6E8)]), size([(0,100,100),(0.31,119,114),(1,100,100)])]),
        clip("talkback", "Talkback Captions", "Lyric", unit: .words, span: 0.58,
             [opacity([(0,36),(0.23,100),(0.58,100),(1,41)]), number(\.baselineShift,[(0,0),(0.28,8),(1,0)]), space([(0,0),(0.35,3),(1,0)])]),
        clip("roman-underline", "Roman Ink Accent", "Lyric", unit: .words, span: 0.38, order: .reverse,
             [number(\.strokeWidth,[(0,0),(0.30,3.5),(0.61,1.6),(1,0)]), number(\.fillOpacity,[(0,47),(0.26,100),(1,71)]), color([(0,0xF4EEE6),(0.44,0xEE9979),(1,0xF4EEE6)])]),
        clip("vinyl-lyric", "Vinyl Lyric Skip", "Lyric", unit: .words, span: 0.32,
             [move([(0,0,0),(0.22,6,0),(0.32,-11,0),(0.47,3,0),(1,0,0)]), number(\.fillOpacity,[(0,38),(0.31,100),(0.76,67),(1,95)])]),
        clip("marker-burn", "Marker Burn", "Emphasis", span: 0.42,
             [color([(0,0xF6D8AD),(0.38,0xFFD547),(0.69,0xEF771C),(1,0xFAF2D2)]), number(\.outline,[(0,0),(0.43,6),(1,0)])]),
        clip("white-frame", "White Frame Accent", "Emphasis",
             [color([(0,0x8EBDBC),(0.21,0xFFFFFF),(0.37,0xDF7471),(0.49,0x97B9BD),(1,0xB2CFD2)],hold:true), size([(0,100,100),(0.21,119,108),(1,100,100)])]),
        clip("line-hand-off", "Line Hand-off", "Lyric", unit: .lines, span: 0.56,
             [move([(0,0,7),(0.36,0,-8),(1,0,0)]), opacity([(0,44),(0.35,100),(0.79,100),(1,48)]), blur([(0,2.4),(0.35,0),(0.8,0),(1,2.4)])]),
        clip("redline", "Redline Emphasis", "Manga/AMV", unit: .words, span: 0.35,
             [color([(0,0xF6E9D0),(0.39,0xD54747),(1,0xF6E9D0)]), number(\.strokeWidth,[(0,0),(0.39,6),(1,0)]), number(\.skew,[(0,0),(0.44,-21),(1,0)])]),
        clip("press-flash", "Press Flash Caption", "Emphasis", effects: { s,d in fx("awi.deepGlow",[
            "radius": .number(Animated(26)), "mix": pulse(s,d,[(0,0),(0.22,84),(0.42,24),(1,0)])
        ]) }, [opacity([(0,58),(0.17,100),(0.46,93),(1,100)]), size([(0,100,100),(0.19,111,103),(1,100,100)])]),
        clip("brush-skip", "Brush Skip", "Manga/AMV", span: 0.58, order: .shuffled,
             [opacity([(0,100),(0.24,31),(0.42,100),(1,100)],hold:true), move([(0,0,0),(0.29,15,-7),(0.55,-4,2),(1,0,0)]), number(\.outline,[(0,0),(0.23,5),(0.53,0)])]),
        clip("polished-credit", "Polished Credit", "Emphasis", effects: sweep(100,8,0xFFF7DA,peak:63),
             [space([(0,0),(0.36,7),(0.8,6),(1,0)]), opacity([(0,83),(0.28,100),(1,100)])]),
        clip("whisper-to-shout", "Whisper to Shout", "Lyric", unit: .words, span: 0.44,
             [size([(0,96,99),(0.35,104,111),(0.63,125,106),(1,100,100)]), opacity([(0,45),(0.6,100),(1,90)]), turn([(0,0),(0.55,-5),(1,0)])])
    ]

    private static func cycle(_ id: String, _ name: String, unit: TextUnit = .charactersExcludingSpaces,
                              freq: Double, spacing: Double, _ set: @escaping (inout TextAnimatorProperties) -> Void) -> TextPreset {
        TextPreset(id: "premade.\(id)", name: name, category: "Loop") { s, d in
            let amount = TPB.kf([(s, 0.0), (s + d * 0.20, 100), (s + d * 0.87, 100), (s + d, 0)], .sineInOut)
            let selector = TPB.wave(s, freq: freq / max(0.05, d), spread: spacing, unit, amount: amount)
            return [TPB.anim(name, selector, set)]
        }
    }

    static let loops: [TextPreset] = [
        cycle("cloth-roll", "Cloth Roll", freq: 1.7, spacing: 9) { $0.position = TPB.v(0,19); $0.rotation = TPB.n(-9) },
        cycle("chapter-breath", "Chapter Breath", unit: .lines, freq: 1.3, spacing: 4) { $0.scale = TPB.v(109,112); $0.tracking = TPB.n(4) },
        cycle("letter-hammock", "Letter Hammock", freq: 1.15, spacing: 2.7) { $0.position = TPB.v(11,7); $0.scale = TPB.v(91,113); $0.skew = TPB.n(17) },
        cycle("lyric-tremolo", "Lyric Tremolo", unit: .words, freq: 4.5, spacing: 2.4) { $0.opacity = TPB.n(58); $0.baselineShift = TPB.n(9) },
        cycle("sub-bass", "Sub-Bass Type", unit: .lines, freq: 3, spacing: 7) { $0.scale = TPB.v(113,124); $0.position = TPB.v(-3,9) },
        cycle("swing-underline", "Swing Underline", freq: 1.8, spacing: 3.6) { $0.anchor = TPB.v(0,-31); $0.rotation = TPB.n(19); $0.fillOpacity = TPB.n(84) },
        cycle("misprint-drift", "Misprint Drift", unit: .words, freq: 1.64, spacing: 4.5) { $0.position = TPB.v(-19,3); $0.tracking = TPB.n(8); $0.outline = TPB.n(2.7) },
        cycle("floating-counters", "Floating Counters", freq: 2.2, spacing: 12) { $0.position = TPB.v(3,-19); $0.scale = TPB.v(95,102); $0.blur = TPB.n(4) },
        cycle("chase-the-baseline", "Chase the Baseline", freq: 2.4, spacing: 5.4) { $0.baselineShift = TPB.n(20); $0.tracking = TPB.n(-4); $0.skew = TPB.n(-6) },
        cycle("stacked-sway", "Stacked Sway", unit: .lines, freq: 1.05, spacing: 4.1) { $0.position = TPB.v(27,-5); $0.lineSpacing = TPB.n(9) },
        cycle("flashbulb-loop", "Flashbulb Loop", unit: .words, freq: 5.3, spacing: 5.9) { $0.opacity = TPB.n(71); $0.glow = TPB.n(98); $0.scale = TPB.v(104,100) },
        cycle("bent-sign", "Bent Sign", freq: 1.91, spacing: 3.1) { $0.rotation = TPB.n(22); $0.directionalBlur = TPB.n(10); $0.directionalBlurAngle = TPB.n(65) }
    ]
}
