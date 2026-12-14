import Foundation

extension TextPremadeLooks {
    static let editorial: [TextLookPreset] = [
        look("newsroom", "Newsroom Ivory", "Editorial", [0xF5EDDA], rim:[(0x302F2A,1.6)], cast:(0x111513,2,2,145), [exposure(-0.08)]),
        look("folio", "Folio Ink", "Editorial", [0xF2CA99,0xC79970,0xF2E2B9], angle:24, inner:(0x472E22,2,2.8), [exposure(-0.14,gamma:0.95)]),
        look("fine-credit", "Wide Screen Credits", "Editorial", [0xE7EBEF,0xC6C9CE], angle:38, cast:(0x121826,2,4,180), [bloom(0xABC4E4,radius:7,strength:16,threshold:68)]),
        look("column-rule", "Column Rule", "Editorial", [0xDFD6BA], rim:[(0x222522,2.7),(0xD6D2BB,4.2)], [exposure(-0.1,gamma:1.06)]),
        look("blueprint", "Blueprint Caption", "Editorial", [0xB4CBD7,0x8EAAD0], angle:0, rim:[(0x233D5E,1.9)], [shine(0xDBF2FF,54,-67,Vec2(0.25,0.53),31)]),
        look("subhead", "Rust Subheading", "Editorial", [0xF1CCA1,0xAE5536], angle:105, cast:(0x381814,3,2,135), [exposure(0.11,gamma:0.92)]),
        look("off-white", "Off-White Ledger", "Editorial", [0xFBF3D4,0xE9D5AC], angle:76, inner:(0x816B4C,1.4,1.8), [inkPass(0x2F2923,0x9C8C6A,0xF3E5C6,pitch:2.7,offset:0,amount:33)]),
        look("date-stamp", "Date Stamp Blue", "Editorial", [0x9BA8C0], rim:[(0x29364A,2.3)], [inkPass(0x182E55,0x536F96,0xD8E3E8,pitch:3,offset:1.3,angle:84,amount:66)]),
        look("masthead", "Masthead Tri-Tone", "Editorial", [0xFBEBC7,0xF4DFB3,0x848364,0xB9B486], angle:88, inner:(0x1F2833,1.7,2), [shine(0xF4E8CD,88,7,Vec2(0.68,0.31),37)]),
        look("book-spine", "Book Spine Foil", "Editorial", [0xD6A874,0x885F32,0xE9CF98], radial:true, letter:true, rim:[(0x4A3522,1.2)], [bloom(0xFFE0A4,radius:9,strength:22,threshold:75)]),
        look("ink-margin", "Ink in the Margin", "Editorial", [0xDDD5B5,0xA9A654,0x6F7350], angle:154, rim:[(0x2D2E20,2)], [seam(29,66,9,4,37)])
    ]

    static let manga: [TextLookPreset] = [
        look("sfx-ivory", "Ivory Impact Lettering", "Manga/AMV", [0xFFF5D8], rim:[(0x161320,6.5),(0xEEE0C2,10)], cast:(0x171522,8,1,132), [exposure(0.10)]),
        look("red-speed", "Red Speed Plate", "Manga/AMV", [0xFFDBC2,0xFA5C46,0x8D2230], angle:35, rim:[(0x2F1519,5)], cast:(0x451B29,11,1.5,248), [shine(0xFFDFBF,39,-18,Vec2(0.63,0.34),68)]),
        look("double-ink", "Double Ink Contour", "Manga/AMV", [0xFFF2CD,0xDDAE8C], angle:107, rim:[(0x442331,2.5),(0x17141E,7)], [inkPass(0x2E1635,0xAE3A62,0xFFE5C7,pitch:3.3,offset:1.8,amount:75)]),
        look("crack-frame", "Crack Frame Invert", "Manga/AMV", [0xEEE3BF,0x84777D], angle:62, rim:[(0x322B39,5)], [photoNegative(0xF5EECF,0x161520,102,angle:-25,amount:88)]),
        look("illustrated-bang", "Illustrated Bang", "Manga/AMV", [0xFFF8D5,0xFFD14C,0xFA792B], radial:true, letter:true, rim:[(0x6B2D24,3),(0x291824,7)], [echo(27,115,78,-6)]),
        look("stretch-sfx", "Stretch SFX", "Manga/AMV", [0xEBDDCC,0xBEB3A4], angle:0, rim:[(0x232027,6)], [ripple(8,80,23,76),repeatEdge(2,7,33,53)]),
        look("draft-border", "Dry Pen Caption", "Manga/AMV", [0xF7EED7], rim:[(0x232321,3),(0xCEBB95,5)], inner:(0x807670,1.6,4), [inkPass(0x272622,0xA3916F,0xFCF3D7,pitch:2.1,offset:-2.1,angle:68,amount:54)]),
        look("hard-shadow", "Hard Shadow SFX", "Manga/AMV", [0xDBF1DE,0xC2DBC2], angle:128, rim:[(0x191B1F,6.4)], cast:(0x11161B,14,0.7,163), [repeatEdge(3,5,73,44)]),
        look("slash-tone", "Slash Tone", "Manga/AMV", [0xFFE4E7,0xE57395,0x542B6A], angle:21, rim:[(0x1B1A38,5)], [photoNegative(0xF8D8EA,0x331C54,25,angle:-42,amount:66)]),
        look("frame-jolt", "Frame Jolt Lettering", "Manga/AMV", [0xF4E5AF,0xE98E67], angle:162, rim:[(0x3C252F,4),(0xF2BA8A,7.2)], [seam(41,59,17,-21,78)]),
        look("rain-cut", "Rain Cut Manga", "Manga/AMV", [0xD6E4EF,0x7D9CB0,0x34458F], angle:64, rim:[(0x233340,4.8)], [ripple(6,27,81,143),split(3,96)])
    ]

    static let print: [TextLookPreset] = [
        look("letterpress", "Letterpress Relief", "Print", [0xB28565,0xD3AD87,0xF2D8A1], angle:33, inner:(0x4A2E24,4,3.5), [inkPass(0x452C27,0x91674D,0xF4D6AA,pitch:5,offset:1.3,amount:73)]),
        look("riso-tomato", "Tomato Riso", "Print", [0xF79C63,0xCF302F], angle:126, rim:[(0x7B3029,2.3)], [inkPass(0x541D34,0xE44639,0xFFC191,pitch:6.2,offset:4,angle:23,amount:84)]),
        look("blue-paper", "Blueprint Riso", "Print", [0xC5D5EC,0x7E91B8,0x3B5578], angle:27, rim:[(0x2B3853,1.4)], [inkPass(0x1D2C59,0x4C79BD,0xDDE6E5,pitch:4.5,offset:-3.8,angle:73,amount:90)]),
        look("carbon-copy", "Carbon Copy", "Print", [0x97969B,0x292E41], angle:13, cast:(0x1A1730,3,0.8,230), [inkPass(0x211625,0x743A54,0xD6BD9A,pitch:2.3,offset:7.2,angle:48,amount:79)]),
        look("stencil-plate", "Safety Stencil", "Print", [0xD6AC69,0xEEE37C,0xF9E9A8], angle:-24, rim:[(0x4E3B2B,3)], [("ae.posterize",["levels":n(5)]),photoNegative(0x513525,0xEDCB69,29,angle:42,amount:55)]),
        look("poster-lime", "Lime Screenprint", "Print", [0xE3E186,0x97AC4F,0x476C48], angle:102, rim:[(0x2F4432,3.1)], [inkPass(0x263A47,0x649144,0xEBE884,pitch:8.5,offset:-6,angle:18,amount:64)]),
        look("halftone-mauve", "Mauve Halftone", "Print", [0xEDBFBB,0xA45E86,0x3A3B76], angle:79, cast:(0x222039,4,0.9,160), [inkPass(0x3B2451,0xBA6194,0xFBD0C7,pitch:9.6,offset:5.4,angle:54,amount:83)]),
        look("old-ticket", "Old Ticket", "Print", [0xE4C6AD,0xA27B6E], angle:95, rim:[(0x5A3E40,1.4),(0xC6A18B,4)], [seam(32,61,10,-5,60),("ae.posterize",["levels":n(9)])]),
        look("weathered-bill", "Weathered Bill", "Print", [0xD2D3B4,0x5D6C62,0x9B9F78], radial:true, letter:true, inner:(0x423D3D,3,3.7), [inkPass(0x383842,0x6D8069,0xCFCDB2,pitch:11,offset:1.8,angle:9,amount:54)]),
        look("spot-printer", "Spot Color Proof", "Print", [0xF4D6C1,0xC5584D,0x823B57], angle:18, rim:[(0x3A202D,3)], [inkPass(0x3E2634,0xCE6A57,0xFFE0C1,pitch:3.7,offset:-8.5,amount:66),split(3,130)]),
        look("offset-wood", "Offset Wood Type", "Print", [0xD8B083,0x7F4B39], angle:50, cast:(0x4A2B26,8,0,108), [inkPass(0x3C2222,0x97624D,0xE3BF91,pitch:5.6,offset:8.9,angle:10,amount:82),exposure(-0.09)])
    ]

    static let ink: [TextLookPreset] = [
        look("sumi", "Sumi Rim", "Ink", [0x262A2D,0x494344,0x181820], angle:134, rim:[(0xF1DFB5,1.8)], [inkPass(0x252326,0x6B4D44,0xEFDDAC,pitch:2.5,offset:-1,amount:60)]),
        look("cold-brush", "Cold Brush", "Ink", [0x94ACB3,0x486979,0x233A4E], angle:109, rim:[(0x212B37,2.8)], [ripple(5,62,127,83),exposure(-0.11)]),
        look("bent-nib", "Bent Nib", "Ink", [0xD4A985,0x523937], angle:49, rim:[(0x2B2025,3.7)], [seam(39,62,17,-12,45)]),
        look("salt-ink", "Salt on Ink", "Ink", [0xE9E5D2,0x9EAC99,0x536864], radial:true, letter:true, inner:(0x253636,2,4), [inkPass(0x223536,0x718671,0xE7E0C5,pitch:4.9,offset:3,angle:78,amount:58)]),
        look("iron-gall", "Iron Gall", "Ink", [0xA5A191,0x525761,0x293544], angle:84, inner:(0x20282F,1.8,1.3), [echo(15,104,88,4),exposure(0.09,gamma:0.92)]),
        look("ragged-ink", "Ragged Edge Typeset", "Ink", [0xE9DBC2], rim:[(0x252122,3.8)], [ripple(3.6,22,59,17),inkPass(0x231719,0x786656,0xEBDBB5,pitch:2,offset:2,amount:37)]),
        look("charcoal-pass", "Charcoal Pass", "Ink", [0x8C837B,0x393440], angle:47, cast:(0x161822,4,4,118), [("ae.posterize",["levels":n(4)]),exposure(0.20,gamma:0.78)]),
        look("water-stamp", "Water Stain", "Ink", [0xEFEBCF,0x8CA9AD,0x43516E], radial:true, inner:(0x4D5269,3.7,6.3), [ripple(8,110,30,146),bloom(0x7FA5C7,radius:16,strength:17,threshold:40)]),
        look("wax-marker", "Wax Marker", "Ink", [0xF3C485,0xD58169], angle:145, rim:[(0x682F34,3.5)], [inkPass(0x622637,0xCA686C,0xFBD191,pitch:8,offset:4.3,angle:37,amount:80)]),
        look("plum-stroke", "Plum Pen Stroke", "Ink", [0xD2B0C7,0x784A6C,0x3D294E], angle:62, rim:[(0x2B1D36,2.1)], [split(2.5,17),shine(0xF3DAEA,39,16,Vec2(0.79,0.34),39)]),
        look("eraser-block", "Eraser Block", "Ink", [0xC5C3BC,0x87847C], angle:21, rim:[(0x32312E,1.9)], cast:(0x38352C,4,3,192), [photoNegative(0xF1E5CA,0x5F594F,53,angle:-9,amount:42)])
    ]
}
